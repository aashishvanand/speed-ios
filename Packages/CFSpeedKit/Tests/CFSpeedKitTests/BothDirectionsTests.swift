import Foundation
import Testing
@testable import CFSpeedKit

@MainActor
@Suite("Both directions at once")
struct BothDirectionsTests {
    private func makeRunner(_ url: URL, concurrency: Int = 4, stallSeconds: TimeInterval = 10) -> SpeedTestRunner {
        var config = SpeedTestConfig.stub(url)
        config.concurrency = concurrency
        var timing = SpeedTestRunner.Timing.stub
        timing.stallSeconds = stallSeconds
        return SpeedTestRunner(config: config, timing: timing, protocolClasses: [StubProtocol.self])
    }

    @Test("The phase loads both directions with no more workers than any other")
    func measuresLatency() async throws {
        let url = StubServer().install()
        defer { StubServer.uninstall(url) }
        let runner = makeRunner(url)
        runner.start(bothDirections: true)
        #expect(await waitUntil { runner.phase == .bothDirections })
        // Only this phase opens both, and nothing did before it.
        #expect(await waitUntil { !runner.isRunning })
        #expect(runner.phase == .finished)
        let result = try #require(runner.result)
        let both = try #require(result.bothDirections)
        #expect(both.loadedLatency != nil)
        #expect(both.bytes > 0)
        #expect(result.bytesTransferred == result.download.bytes + result.upload.bytes + both.bytes)
        let server = try #require(StubServer.current(url))
        #expect(server.hadBothDirectionsOpen)
        #expect(server.mostOpenTransfers <= 4)
        #expect(!runner.bothDirectionsLatencySamples.isEmpty)
        // The live numbers settle on the measured speeds.
        #expect(runner.downloadMbps == result.downloadMbps)
        #expect(runner.uploadMbps == result.uploadMbps)
    }

    @Test("Off unless asked for")
    func offByDefault() async throws {
        let url = StubServer().install()
        defer { StubServer.uninstall(url) }
        let runner = makeRunner(url)
        runner.start()
        #expect(await waitUntil { !runner.isRunning })
        #expect(try #require(runner.result).bothDirections == nil)
        #expect(StubServer.current(url)?.hadBothDirectionsOpen == false)
    }

    @Test("A light test never adds it, so it stays under its limit")
    func lightTestsLeaveItOut() async throws {
        let url = StubServer().install()
        defer { StubServer.uninstall(url) }
        let runner = makeRunner(url)
        runner.start(mode: .light, bothDirections: true)
        #expect(!runner.includesBothDirections)
        #expect(await waitUntil { !runner.isRunning })
        #expect(try #require(runner.result).bothDirections == nil)
    }

    @Test("A single connection run uses one each way")
    func singleConnection() async throws {
        let url = StubServer().install()
        defer { StubServer.uninstall(url) }
        let runner = makeRunner(url)
        runner.start(mode: .singleConnection, bothDirections: true)
        #expect(await waitUntil { !runner.isRunning })
        #expect(try #require(runner.result?.bothDirections).loadedLatency != nil)
        let server = try #require(StubServer.current(url))
        #expect(server.hadBothDirectionsOpen)
        #expect(server.mostOpenTransfers == 2)
    }

    @Test("Refused uploads leave the latency out but keep the speeds and the data used")
    func refusedDirection() async throws {
        let url = StubServer().install()
        defer { StubServer.uninstall(url) }
        let runner = makeRunner(url)
        runner.start(bothDirections: true)
        #expect(await waitUntil { runner.phase == .upload })
        // Applies from the middle of the upload phase, whose earlier uploads
        // were accepted, so only the next phase is refused altogether.
        try await Task.sleep(for: .milliseconds(600))
        StubServer.update(url) { $0.upload = .respond(status: 429) }
        #expect(await waitUntil { !runner.isRunning })
        #expect(runner.phase == .finished)
        let result = try #require(runner.result)
        let both = try #require(result.bothDirections)
        #expect(both.loadedLatency == nil)
        #expect(both.bytes > 0)
        #expect(result.downloadMbps > 0)
        #expect(result.bufferbloatGrade != nil)
    }

    @Test("A connection lost in this phase keeps what was measured before it")
    func lostConnection() async throws {
        let url = StubServer().install()
        defer { StubServer.uninstall(url) }
        let runner = makeRunner(url, stallSeconds: 0.3)
        runner.start(bothDirections: true)
        #expect(await waitUntil { runner.phase == .bothDirections })
        StubServer.update(url) {
            $0.download = .drop
            $0.upload = .drop
            $0.probe = .drop
        }
        #expect(await waitUntil { !runner.isRunning })
        #expect(runner.phase == .finished)
        let result = try #require(runner.result)
        #expect(result.downloadMbps > 0)
        #expect(result.uploadMbps > 0)
        #expect(try #require(result.bothDirections).loadedLatency == nil)
    }

    @Test("A direction that stops working partway leaves the latency out", arguments: [StubReply.respond(status: 429), .drop])
    func directionStopsPartway(reply: StubReply) async throws {
        let url = StubServer().install()
        defer { StubServer.uninstall(url) }
        // Too long to stall: the phase runs to its end either way.
        let runner = makeRunner(url, stallSeconds: 10)
        runner.start(bothDirections: true)
        #expect(await waitUntil { runner.bothDirectionsLatencySamples.count >= 2 })
        StubServer.update(url) { $0.upload = reply }
        #expect(await waitUntil { !runner.isRunning })
        #expect(runner.phase == .finished)
        let result = try #require(runner.result)
        #expect(result.uploadMbps > 0)
        #expect(try #require(result.bothDirections).loadedLatency == nil)
    }

    @Test("Only a failure nothing has recovered from counts against a direction")
    func recovery() {
        let counter = ByteCounter()
        #expect(!counter.lastRequestFailed)
        counter.recordRejection(status: 429)
        #expect(counter.lastRequestFailed)
        counter.recordAccepted()
        #expect(!counter.lastRequestFailed)
        counter.recordTransportError(URLError(.networkConnectionLost))
        #expect(counter.lastRequestFailed)
        counter.recordAccepted()
        #expect(!counter.lastRequestFailed)
    }

    @Test("Refused uploads count as data used but not as speed")
    func refusedBytesUseData() async {
        let outcome = await measureThroughput(
            concurrency: 1, duration: 1, sampleInterval: 0.1, endsWithWorkers: true,
            lossWatch: LossWatch(), onTick: { _, _ in }
        ) { counter in
            counter.recordAccepted()
            counter.add(1_000)
            let tick = counter.add(500)
            counter.subtract([tick: 500])
        }
        #expect(outcome.summary.bytes == 1_000)
        #expect(outcome.summary.refusedBytes == 500)
        var result = result(both: 15)
        result.upload = outcome.summary
        // One byte each from the download and both-directions phases.
        #expect(result.bytesTransferred == 1_502)
    }

    @Test("Cancelling brings back whether the earlier run had it")
    func cancelRestores() async {
        let url = StubServer().install()
        defer { StubServer.uninstall(url) }
        let runner = makeRunner(url)
        runner.start()
        #expect(await waitUntil { runner.phase == .finished })
        runner.start(bothDirections: true)
        #expect(runner.includesBothDirections)
        #expect(await waitUntil { runner.phase == .bothDirections })
        runner.cancel()
        #expect(runner.phase == .finished)
        #expect(!runner.includesBothDirections)
        #expect(runner.result?.bothDirections == nil)
    }

    private func result(both: Double?) -> TestResult {
        TestResult(
            meta: NetworkMeta(),
            idleLatency: LatencySummary(samples: [10, 10])!,
            download: ThroughputSummary(bytes: 1, durationSeconds: 1, meanMbps: 100, medianMbps: 100, p25Mbps: 100, p75Mbps: 100, p90Mbps: 100),
            downloadLoadedLatency: LatencySummary(samples: [25]),
            upload: ThroughputSummary(bytes: 1, durationSeconds: 1, meanMbps: 100, medianMbps: 100, p25Mbps: 100, p75Mbps: 100, p90Mbps: 100),
            uploadLoadedLatency: LatencySummary(samples: [30]),
            bothDirections: both.map { BothDirectionsResult(bytes: 1, loadedLatency: LatencySummary(samples: [$0])) }
        )
    }

    @Test("Counts towards bufferbloat only when it's worse")
    func grades() {
        #expect(result(both: nil).loadedLatencyIncreaseMs == 20)
        #expect(result(both: 15).loadedLatencyIncreaseMs == 20)
        let worse = result(both: 90)
        #expect(worse.loadedLatencyIncreaseMs == 80)
        #expect(worse.bufferbloatGrade == .c)
        #expect(ConnectionSummary(result: worse)?.videoCalls == .mayStutterUnderLoad)
        // Cloudflare's grades keep Cloudflare's inputs.
        #expect(worse.quality == result(both: nil).quality)
    }

    @Test("Splits the usual workers between the directions", arguments: [(1, 1), (2, 1), (3, 1), (6, 3), (8, 4)])
    func workers(total: Int, each: Int) {
        var config = SpeedTestConfig.default
        config.concurrency = total
        #expect(config.forEachOfBothDirections.concurrency == each)
        #expect(CloudflareClient.maxConnections(forConcurrency: total) >= each * 2 + 4)
    }
}
