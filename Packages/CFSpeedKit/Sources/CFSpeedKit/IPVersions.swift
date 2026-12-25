import Foundation
import Network
import os

public enum IPVersion: Sendable, Equatable {
    case v4, v6

    /// Not translated: it's a protocol's name.
    public var displayName: String {
        switch self {
        case .v4: return "IPv4"
        case .v6: return "IPv6"
        }
    }
}

extension NetworkMeta {
    /// The IP version the run reached Cloudflare over, from the address
    /// Cloudflare saw. `nil` until that is known.
    public var ipVersion: IPVersion? {
        guard let clientIP else { return nil }
        if IPv6Address(clientIP) != nil { return .v6 }
        return IPv4Address(clientIP) != nil ? .v4 : nil
    }
}

/// Median unloaded latency over each IP version, in milliseconds. `nil` for
/// one the network couldn't reach Cloudflare over.
public struct IPVersionComparison: Sendable, Equatable {
    public var ipv4Ms: Double?
    public var ipv6Ms: Double?

    public init(ipv4Ms: Double?, ipv6Ms: Double?) {
        self.ipv4Ms = ipv4Ms
        self.ipv6Ms = ipv6Ms
    }

    static let probesPerVersion = 6

    /// Measures both to `baseURL`'s host. URLSession picks the version by
    /// itself, so each gets a connection of its own that allows only one.
    ///
    /// Probes alternate, so a change in the network affects both alike. Ends
    /// by `budget`: a version that doesn't answer costs time, not the run.
    static func measure(baseURL: URL, budget: Duration = .seconds(4)) async -> IPVersionComparison {
        let deadline = ContinuousClock.now + budget
        // A version that can't connect mostly says so at once. One that is
        // silently dropped must leave time to measure the other.
        let connectDeadline = ContinuousClock.now + budget / 2
        async let connected4 = SingleVersionConnection.open(to: baseURL, over: .v4, by: connectDeadline)
        async let connected6 = SingleVersionConnection.open(to: baseURL, over: .v6, by: connectDeadline)
        let connections = await [connected4, connected6]
        defer { for connection in connections { connection?.close() } }

        var samples: [[Double]] = [[], []]
        var isUsable = connections.map { $0 != nil }
        for _ in 0..<probesPerVersion {
            for (index, connection) in connections.enumerated() where isUsable[index] {
                guard let connection, ContinuousClock.now < deadline, !Task.isCancelled else { continue }
                if let ms = try? await withDeadline(deadline, { try await connection.probeMs() }) {
                    samples[index].append(ms)
                } else {
                    // Its connection may be out of step with its replies.
                    isUsable[index] = false
                }
            }
        }
        return IPVersionComparison(
            ipv4Ms: LatencySummary(samples: samples[0])?.medianMs,
            ipv6Ms: LatencySummary(samples: samples[1])?.medianMs
        )
    }
}

/// One HTTP/1.1 connection over a given IP version, for latency probes.
final class SingleVersionConnection: Sendable {
    private let connection: NWConnection
    private let request: Data

    private init(connection: NWConnection, request: Data) {
        self.connection = connection
        self.request = request
    }

    func close() { connection.cancel() }

    /// Connects, or returns nil if that fails or `deadline` passes.
    static func open(to baseURL: URL, over version: IPVersion, by deadline: ContinuousClock.Instant) async -> SingleVersionConnection? {
        guard let name = baseURL.host() else { return nil }
        // Plain HTTP only reaches here from tests: a config's URL is HTTPS.
        let usesTLS = baseURL.scheme != "http"
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: baseURL.port ?? (usesTLS ? 443 : 80))) else { return nil }

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: usesTLS ? NWProtocolTLS.Options() : nil, tcp: tcp)
        parameters.preferNoProxies = true
        guard let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options else { return nil }
        ip.version = version == .v4 ? .v4 : .v6

        let connection = NWConnection(host: NWEndpoint.Host(name), port: port, using: parameters)
        let probe = SingleVersionConnection(connection: connection, request: Data("""
        GET /__down?bytes=0 HTTP/1.1\r
        Host: \(name)\r
        Referer: https://speed.cloudflare.com/\r
        Accept: */*\r
        \r\n
        """.utf8))
        guard (try? await withDeadline(deadline, { try await probe.connect() })) != nil else {
            connection.cancel()
            return nil
        }
        return probe
    }

    private func connect() async throws {
        try await waiting { (resume: @escaping @Sendable (Result<Void, Error>) -> Void) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: resume(.success(()))
                // Waiting for the network to change: there's no route, no
                // address of this version, or nothing listening.
                case .waiting(let error), .failed(let error): resume(.failure(error))
                case .cancelled: resume(.failure(CancellationError()))
                default: break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
        }
    }

    /// One round trip, timed as `CloudflareClient.probeLatencyMs` does: from
    /// sending the request to the first of the response, minus the server's
    /// own time.
    func probeMs() async throws -> Double {
        let start = ContinuousClock.now
        connection.send(content: request, completion: .idempotent)
        var reply = Data()
        var firstByte: ContinuousClock.Instant?
        while true {
            let (chunk, at) = try await receive()
            firstByte = firstByte ?? at
            reply.append(chunk)
            if let head = try ProbeReply.parse(reply) {
                let elapsed = ((firstByte ?? at) - start).timeInterval * 1000
                return max(elapsed - CloudflareClient.serverProcessingMs(serverTiming: head.serverTiming), 0)
            }
        }
    }

    private func receive() async throws -> (Data, ContinuousClock.Instant) {
        try await waiting { resume in
            connection.receive(minimumIncompleteLength: 1, maximumLength: CloudflareClient.maxProbeBodyBytes) { data, _, _, error in
                let now = ContinuousClock.now
                if let data, !data.isEmpty {
                    resume(.success((data, now)))
                } else {
                    resume(.failure(error ?? URLError(.networkConnectionLost)))
                }
            }
        }
    }

    /// Runs a callback-based operation. Cancelling the task closes the
    /// connection and returns at once, whether or not the callback comes.
    private func waiting<T: Sendable>(_ start: (@escaping @Sendable (Result<T, Error>) -> Void) -> Void) async throws -> T {
        let result = FirstResult<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                result.attach(continuation)
                start { result.set($0) }
            }
        } onCancel: {
            connection.cancel()
            result.set(.failure(CancellationError()))
        }
    }
}

/// A complete reply to a probe.
struct ProbeReply: Equatable {
    var serverTiming: String?

    /// The reply in `data`, or nil if there's more to come. Throws on an error
    /// status, or a reply this can't tell the end of, since the next reply on
    /// the connection couldn't be told from it.
    static func parse(_ data: Data) throws -> ProbeReply? {
        guard data.count <= CloudflareClient.maxProbeBodyBytes else { throw URLError(.dataLengthExceedsMaximum) }
        guard let end = data.firstRange(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let status = lines[0].split(separator: " ")
        guard status.count >= 2, status[0].hasPrefix("HTTP/1."), let code = Int(status[1]) else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(code) else { throw HTTPStatusError(statusCode: code) }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].lowercased(), value = parts[1].trimmingCharacters(in: .whitespaces)
            headers[name] = headers[name].map { "\($0), \(value)" } ?? value
        }
        let body = data[end.upperBound...]
        if headers["transfer-encoding"]?.lowercased() == "chunked" {
            guard body.starts(with: Data("0\r\n\r\n".utf8)) || body.suffix(7) == Data("\r\n0\r\n\r\n".utf8) else { return nil }
        } else if let length = headers["content-length"].flatMap(Int.init), length >= 0 {
            guard body.count >= length else { return nil }
        } else {
            throw URLError(.badServerResponse)
        }
        return ProbeReply(serverTiming: headers["server-timing"])
    }
}

/// Passes the first of several results to one waiting continuation, whichever
/// of the two comes first.
private final class FirstResult<T: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<T, Error>?
        var result: Result<T, Error>?
        var isDone = false
    }

    private let state = OSAllocatedUnfairLock<State>(uncheckedState: State())

    func attach(_ continuation: CheckedContinuation<T, Error>) {
        deliver { $0.continuation = continuation }
    }

    func set(_ result: Result<T, Error>) {
        deliver { $0.result = $0.result ?? result }
    }

    private func deliver(_ change: (inout State) -> Void) {
        let ready = state.withLockUnchecked { state -> (CheckedContinuation<T, Error>, Result<T, Error>)? in
            change(&state)
            guard !state.isDone, let continuation = state.continuation, let result = state.result else { return nil }
            state.isDone = true
            state.continuation = nil
            return (continuation, result)
        }
        if let (continuation, result) = ready { continuation.resume(with: result) }
    }
}
