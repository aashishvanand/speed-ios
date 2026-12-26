import Foundation
import Network
import Testing
@testable import CFSpeedKit

@Suite("IPv4 and IPv6")
struct IPVersionTests {
    /// A plain HTTP server on this machine. It answers every request with
    /// `reply`, or never if that is nil.
    private final class LocalServer: Sendable {
        let listener: NWListener

        /// - Parameter host: Loopback address to listen on; nil means all, so
        ///   both versions.
        init(host: NWEndpoint.Host?, reply: String?) throws {
            let parameters = NWParameters.tcp
            if let host { parameters.requiredLocalEndpoint = .hostPort(host: host, port: .any) }
            listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { connection in
                connection.start(queue: .global())
                Self.serve(connection, reply)
            }
        }

        private static func serve(_ connection: NWConnection, _ reply: String?) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, done, error in
                guard data != nil, !done, error == nil else { return connection.cancel() }
                if let reply { connection.send(content: Data(reply.utf8), completion: .idempotent) }
                serve(connection, reply)
            }
        }

        func start() async -> URL {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let once = OneShot()
                listener.stateUpdateHandler = { if case .ready = $0, once.claim() { continuation.resume() } }
                listener.start(queue: .global())
            }
            return URL(string: "http://localhost:\(listener.port!.rawValue)")!
        }
    }

    /// Whether this machine can connect to itself over IPv6 by name. A
    /// simulator on a host without IPv6, such as GitHub's, can't. Asked without
    /// the code under test, which has to agree.
    private static func hasIPv6() async throws -> Bool {
        let server = try LocalServer(host: nil, reply: nil)
        defer { server.listener.cancel() }
        let port = try #require(await server.start().port)
        let parameters = NWParameters.tcp
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v6
        let connection = NWConnection(host: "localhost", port: NWEndpoint.Port(rawValue: UInt16(port))!, using: parameters)
        defer { connection.cancel() }
        let connects = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let once = OneShot()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.claim() { continuation.resume(returning: true) }
                case .waiting, .failed, .cancelled: if once.claim() { continuation.resume(returning: false) }
                default: break
                }
            }
            connection.start(queue: .global())
        }
        #if os(macOS)
        // Works even on those hosts, so the IPv6 half is always tested here.
        #expect(connects)
        #endif
        return connects
    }

    private static let ok = "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nServer-Timing: cfSpeedWorker;dur=0\r\n\r\n"

    private func measure(host: NWEndpoint.Host?, reply: String?, budget: Duration = .seconds(4)) async throws -> IPVersionComparison {
        let server = try LocalServer(host: host, reply: reply)
        defer { server.listener.cancel() }
        return await IPVersionComparison.measure(baseURL: await server.start(), budget: budget)
    }

    @Test func measuresBoth() async throws {
        let result = try await measure(host: nil, reply: Self.ok)
        #expect(result.ipv4Ms != nil)
        #expect(try await (result.ipv6Ms != nil) == Self.hasIPv6())
    }

    @Test("A version the server can't be reached over is unavailable, and quickly")
    func onlyOne() async throws {
        let started = ContinuousClock.now
        let only4 = try await measure(host: "127.0.0.1", reply: Self.ok, budget: .seconds(20))
        #expect(only4.ipv4Ms != nil)
        #expect(only4.ipv6Ms == nil)
        let only6 = try await measure(host: "::1", reply: Self.ok, budget: .seconds(20))
        #expect(only6.ipv4Ms == nil)
        #expect(try await (only6.ipv6Ms != nil) == Self.hasIPv6())
        #expect((ContinuousClock.now - started).timeInterval < 8)
    }

    @Test("Subtracts the server's own time, never below zero")
    func serverTime() async throws {
        let result = try await measure(host: nil, reply: "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nServer-Timing: cfSpeedWorker;dur=60000\r\n\r\n")
        #expect(try await result == IPVersionComparison(ipv4Ms: 0, ipv6Ms: Self.hasIPv6() ? 0 : nil))
    }

    @Test("A refusal isn't a measurement")
    func refused() async throws {
        let result = try await measure(host: nil, reply: "HTTP/1.1 429 Too Many Requests\r\nContent-Length: 0\r\n\r\n")
        #expect(result == IPVersionComparison(ipv4Ms: nil, ipv6Ms: nil))
    }

    @Test("A server that never answers can't hold the run past the budget")
    func silent() async throws {
        let started = ContinuousClock.now
        let result = try await measure(host: nil, reply: nil, budget: .seconds(1))
        #expect(result == IPVersionComparison(ipv4Ms: nil, ipv6Ms: nil))
        #expect((ContinuousClock.now - started).timeInterval < 5)
    }

    @Test("Cancelling returns at once")
    func cancelled() async throws {
        let server = try LocalServer(host: nil, reply: nil)
        defer { server.listener.cancel() }
        let url = await server.start()
        let task = Task { await IPVersionComparison.measure(baseURL: url, budget: .seconds(60)) }
        try await Task.sleep(for: .milliseconds(300))
        let cancelledAt = ContinuousClock.now
        task.cancel()
        _ = await task.value
        #expect((ContinuousClock.now - cancelledAt).timeInterval < 5)
    }

    @Test func parsesReplies() throws {
        func parse(_ text: String) throws -> ProbeReply? { try ProbeReply.parse(Data(text.utf8)) }
        #expect(try parse("HTTP/1.1 200 OK\r\nContent-Le") == nil)
        #expect(try parse("HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\na") == nil)
        #expect(try parse("HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\nab") == ProbeReply(serverTiming: nil))
        #expect(try parse("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n") == nil)
        #expect(try parse("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nserver-timing: a;dur=1\r\nServer-Timing: b;dur=2\r\n\r\n0\r\n\r\n") == ProbeReply(serverTiming: "a;dur=1, b;dur=2"))
        #expect(throws: HTTPStatusError(statusCode: 403)) { try parse("HTTP/1.1 403 Forbidden\r\n\r\n") }
        // No way to tell where it ends.
        #expect(throws: URLError.self) { try parse("HTTP/1.1 200 OK\r\n\r\n") }
        #expect(throws: URLError.self) { try parse("SSH-2.0\r\n\r\n") }
    }

    @Test func readsTheVersionFromTheAddress() {
        #expect(NetworkMeta(clientIP: "192.0.2.1").ipVersion == .v4)
        #expect(NetworkMeta(clientIP: "2001:db8::1").ipVersion == .v6)
        #expect(NetworkMeta(clientIP: "unknown").ipVersion == nil)
        #expect(NetworkMeta().ipVersion == nil)
    }

    @MainActor
    @Test("A run compares them only when asked, and finishes either way")
    func runner() async throws {
        let url = StubServer().install()
        defer { StubServer.uninstall(url) }
        let runner = SpeedTestRunner(config: .stub(url), timing: .stub, protocolClasses: [StubProtocol.self], measureIPVersions: { _ in
            IPVersionComparison(ipv4Ms: 12, ipv6Ms: nil)
        })
        runner.start(mode: .light, comparingIPVersions: true)
        #expect(runner.comparesIPVersions)
        #expect(await waitUntil { !runner.isRunning })
        #expect(runner.phase == .finished)
        #expect(runner.result?.ipVersions == IPVersionComparison(ipv4Ms: 12, ipv6Ms: nil))
        #expect(runner.meta.ipVersion == .v4)

        runner.start()
        #expect(!runner.comparesIPVersions)
        runner.cancel()
        #expect(runner.comparesIPVersions)
        runner.start()
        #expect(await waitUntil { !runner.isRunning })
        #expect(runner.result != nil)
        #expect(runner.result?.ipVersions == nil)
    }
}
