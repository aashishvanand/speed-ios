import Foundation
import os
@testable import CFSpeedKit

/// How the stub answers one request.
enum StubReply: Sendable {
    case respond(status: Int, body: Data = Data(), delay: TimeInterval = 0)
    /// Never answers, until the request is cancelled.
    case stall
    /// The connection drops before any response, as when the link dies.
    case drop
}

/// A fake speed.cloudflare.com, one per test, addressed by a unique host so
/// tests can run in parallel without sharing state.
struct StubServer: Sendable {
    var probe: StubReply = .respond(status: 200, delay: 0.005)
    var download: StubReply = .respond(status: 200, body: Data(count: 64 * 1024), delay: 0.02)
    var upload: StubReply = .respond(status: 200, delay: 0.02)
    var meta: StubReply = .respond(status: 200, body: Data(#"{"asn":13335,"asOrganization":"Stub ISP","country":"US","colo":{"iata":"SFO","lat":37.6,"lon":-122.4,"city":"San Francisco"}}"#.utf8))
    var trace: StubReply = .respond(status: 200, body: Data("ip=192.0.2.1\ncolo=SFO\nloc=US\n".utf8))
    var locations: StubReply = .respond(status: 404)
    /// Drops this many of the next downloads, then serves `download` again.
    var dropNextDownloads = 0
    /// Downloads (not latency probes) served so far.
    var downloadCount = 0
    /// Body bytes asked for by downloads so far.
    var requestedDownloadBytes = 0
    /// Transfers (not probes) open right now, and the most open at once.
    var openDownloads = 0
    var openUploads = 0
    var mostOpenTransfers = 0
    /// Whether a download and an upload were ever open at the same time.
    var hadBothDirectionsOpen = false
    /// Answers each download with as many bytes as it asked for.
    var servesRequestedSize = false

    func reply(to request: URLRequest) -> StubReply {
        guard let url = request.url else { return .respond(status: 400) }
        switch url.path {
        case "/__down":
            return isProbe(url) ? probe : download
        case "/__up": return upload
        case "/meta": return meta
        case "/cdn-cgi/trace": return trace
        case "/locations": return locations
        default: return .respond(status: 404)
        }
    }

    /// Registers this server under a fresh host and returns its base URL.
    func install() -> URL {
        let host = "\(UUID().uuidString.lowercased()).stub.test"
        StubProtocol.servers.withLock { $0[host] = self }
        return URL(string: "https://\(host)")!
    }

    /// Changes a running server, e.g. to cut the link partway through a run.
    static func update(_ baseURL: URL, _ change: @Sendable (inout StubServer) -> Void) {
        guard let host = baseURL.host else { return }
        StubProtocol.servers.withLock { servers in
            guard var server = servers[host] else { return }
            change(&server)
            servers[host] = server
        }
    }

    static func current(_ baseURL: URL) -> StubServer? {
        guard let host = baseURL.host else { return nil }
        return StubProtocol.servers.withLock { $0[host] }
    }

    static func uninstall(_ baseURL: URL) {
        guard let host = baseURL.host else { return }
        StubProtocol.servers.withLock { _ = $0.removeValue(forKey: host) }
    }
}

/// A latency probe is a zero-byte download.
func isProbe(_ url: URL) -> Bool {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first(where: { $0.name == "bytes" })?.value == "0"
}

/// The body size a download asks for.
func requestedBytes(_ url: URL) -> Int {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first(where: { $0.name == "bytes" })?.value.flatMap(Int.init) ?? 0
}

final class StubProtocol: URLProtocol, @unchecked Sendable {
    static let servers = OSAllocatedUnfairLock<[String: StubServer]>(initialState: [:])

    private let stopped = OSAllocatedUnfairLock(initialState: false)
    private let closed = OneShot()

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return servers.withLock { $0[host] != nil }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host,
              let reply = Self.takeReply(host: host, request: request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        switch reply {
        case .stall:
            return
        case .drop:
            // A short pause, as a real connection takes a moment to fail.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { [self] in
                guard !stopped.withLock({ $0 }) else { return }
                closeTransfer()
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            }
        case let .respond(status, body, delay):
            let deliver: @Sendable () -> Void = { [self] in
                guard !stopped.withLock({ $0 }) else { return }
                closeTransfer()
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [
                    "Content-Length": String(body.count),
                    "cf-meta-colo": "SFO",
                ])!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
                client?.urlProtocolDidFinishLoading(self)
            }
            if delay > 0 {
                DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: deliver)
            } else {
                deliver()
            }
        }
    }

    /// The reply for one request, counting downloads and spending queued
    /// drops under the lock so concurrent workers don't race on them.
    private static func takeReply(host: String, request: URLRequest) -> StubReply? {
        servers.withLock { servers in
            guard var server = servers[host] else { return nil }
            var reply = server.reply(to: request)
            if let isUpload = isUpload(request) {
                if isUpload { server.openUploads += 1 } else { server.openDownloads += 1 }
                server.mostOpenTransfers = max(server.mostOpenTransfers, server.openDownloads + server.openUploads)
                if server.openDownloads > 0, server.openUploads > 0 { server.hadBothDirectionsOpen = true }
                servers[host] = server
            }
            if let url = request.url, url.path == "/__down", !isProbe(url) {
                server.downloadCount += 1
                let requested = requestedBytes(url)
                server.requestedDownloadBytes += requested
                if server.servesRequestedSize, case let .respond(status, _, delay) = reply {
                    reply = .respond(status: status, body: Data(count: requested), delay: delay)
                }
                if server.dropNextDownloads > 0 {
                    server.dropNextDownloads -= 1
                    reply = .drop
                }
                servers[host] = server
            }
            return reply
        }
    }

    /// True for an upload, false for a download, nil for anything else.
    private static func isUpload(_ request: URLRequest) -> Bool? {
        guard let url = request.url else { return nil }
        if url.path == "/__up" { return true }
        return url.path == "/__down" && !isProbe(url) ? false : nil
    }

    /// Counts this transfer as over, once. Before its reply is delivered, or
    /// the same worker's next request could be counted alongside it.
    private func closeTransfer() {
        guard let isUpload = Self.isUpload(request), let host = request.url?.host, closed.claim() else { return }
        Self.servers.withLock {
            if isUpload { $0[host]?.openUploads -= 1 } else { $0[host]?.openDownloads -= 1 }
        }
    }

    override func stopLoading() {
        stopped.withLock { $0 = true }
        closeTransfer()
    }
}

extension SpeedTestConfig {
    /// Short phases and small bodies, pointed at a stub server.
    static func stub(_ baseURL: URL) -> SpeedTestConfig {
        SpeedTestConfig(
            baseURL: baseURL,
            concurrency: 2,
            downloadDuration: 1,
            uploadDuration: 1,
            downloadBytesPerRequest: 64 * 1024,
            uploadBytesPerRequest: 64 * 1024,
            idleLatencyProbeCount: 3,
            sampleInterval: 0.1,
            bothDirectionsDuration: 1
        )
    }
}

extension SpeedTestRunner.Timing {
    static let stub = SpeedTestRunner.Timing(idleLatencyBudget: .seconds(5), metadataGrace: .milliseconds(300), stallSeconds: 0.5)
}

/// Polls `condition` on the main actor until it holds or `timeout` passes.
/// The default is long because a CI simulator can take over 10 s to finish a
/// run that takes 3 s on a Mac. It only costs time when a test fails.
@MainActor
func waitUntil(timeout: TimeInterval = 30, _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(timeout)
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}
