import Foundation
import os
import Testing
@testable import CFSpeedKit

@Suite("Byte budget")
struct ByteBudgetTests {
    @Test func neverHandsOutMoreThanTheLimit() {
        let budget = ByteBudget(limit: 1_000_000, workers: 6)
        var total = 0
        while case let granted = budget.take(400_000), granted > 0 { total += granted }
        #expect(total == 1_000_000)
        #expect(budget.take(1) == 0)
    }

    @Test func splitsWhatIsLeftBetweenWorkers() {
        let budget = ByteBudget(limit: 6_000_000, workers: 6)
        #expect(budget.take(25_000_000) == 1_000_000)
        #expect(budget.take(16_000) == 16_000)
    }

    @Test func takesBackOnlyWhatDidNotMove() {
        let budget = ByteBudget(limit: 1_000, workers: 1)
        #expect(budget.take(1_000) == 1_000)
        budget.giveBack(granted: 1_000, moved: 1_000)
        #expect(budget.take(1_000) == 0)
        budget.giveBack(granted: 1_000, moved: 400)
        #expect(budget.take(1_000) == 600)
    }
}

@Suite("Short last sample")
struct ShortLastSampleTests {
    @Test func foldsIntoTheOneBefore() {
        let merged = mergingShortLastSample([
            ThroughputSample(start: 0, end: 0.2, mbps: 100),
            ThroughputSample(start: 0.2, end: 0.201, mbps: 9_000),
        ], interval: 0.2)
        #expect(merged.count == 1)
        #expect(merged[0].end == 0.201)
        // 20 + 9 megabits over 0.201 s.
        #expect(abs(merged[0].mbps - 29 / 0.201) < 0.001)
    }

    @Test func leavesALongerOneAlone() {
        let samples = [
            ThroughputSample(start: 0, end: 0.2, mbps: 100),
            ThroughputSample(start: 0.2, end: 0.35, mbps: 90),
        ]
        #expect(mergingShortLastSample(samples, interval: 0.2) == samples)
    }
}

@Suite("Phase that ends on its byte limit")
struct ByteLimitedPhaseTests {
    /// Seen live: 25 MB in 0.57 s read as 30 Mbps, the rate of the tail.
    @Test func aQuietTailIsNotTheHeadline() async {
        let outcome = await measureThroughput(
            concurrency: 1, duration: 5, sampleInterval: 0.1, endsWithWorkers: true,
            lossWatch: LossWatch(), onTick: { _, _ in }
        ) { counter in
            counter.recordAccepted()
            counter.add(10_000_000)
            try? await Task.sleep(for: .milliseconds(450))
            counter.add(1_000)
        }
        let summary = outcome.summary
        #expect(outcome.reachedByteLimit)
        #expect(outcome.measurementFailure == nil)
        #expect(summary.durationSeconds < 4)
        let average = 10_001_000 * 8 / summary.durationSeconds / 1_000_000
        #expect(abs(summary.meanMbps - average) < 0.001)
        #expect(summary.p90Mbps >= summary.meanMbps)
    }

    @Test func aBudgetSpentOnDropsIsALostConnection() async {
        let outcome = await measureThroughput(
            concurrency: 1, duration: 5, sampleInterval: 0.1, endsWithWorkers: true,
            lossWatch: LossWatch(), onTick: { _, _ in }
        ) { counter in
            counter.recordAccepted()
            counter.add(1_000_000)
            counter.recordTransportError(URLError(.networkConnectionLost))
        }
        #expect(outcome.measurementFailure == .interrupted)
    }

    @Test func aDropFollowedByAnAnswerStillCounts() async {
        let outcome = await measureThroughput(
            concurrency: 1, duration: 5, sampleInterval: 0.1, endsWithWorkers: true,
            lossWatch: LossWatch(), onTick: { _, _ in }
        ) { counter in
            counter.recordTransportError(URLError(.networkConnectionLost))
            counter.recordAccepted()
            counter.add(1_000_000)
        }
        #expect(outcome.measurementFailure == nil)
    }

    /// Loaded-latency probes stop on this, so it can't wait for the tick.
    @Test func saysWhenTransfersFinishBeforeTheNextTick() async {
        let finished = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
        _ = await measureThroughput(
            concurrency: 2, duration: 5, sampleInterval: 1.5, endsWithWorkers: true,
            onWorkersFinished: { finished.withLock { $0 = .now } },
            lossWatch: LossWatch(), onTick: { _, _ in }
        ) { $0.add(1_000) }
        let ended = ContinuousClock.now
        let at = finished.withLock { $0 }
        #expect(at.map { (ended - $0).timeInterval > 0.5 } == true)
    }

    @Test("Workers that finish at once still end the phase", .timeLimit(.minutes(1)))
    func instantWorkers() async {
        for _ in 0..<20 {
            let outcome = await measureThroughput(
                concurrency: 6, duration: 2, sampleInterval: 0.05, endsWithWorkers: true,
                lossWatch: LossWatch(), onTick: { _, _ in }
            ) { $0.add(1_000) }
            #expect(outcome.reachedByteLimit)
            #expect(outcome.summary.bytes == 6_000)
        }
    }
}

@MainActor
@Suite("Test modes")
struct TestModeTests {
    private func config(_ url: URL, cap: Int?) -> SpeedTestConfig {
        var config = SpeedTestConfig.stub(url)
        config.downloadDuration = 6
        config.uploadDuration = 6
        config.maxBytesPerPhase = cap
        return config
    }

    @Test("Modes change only what they say")
    func configs() {
        let base = SpeedTestConfig.default
        #expect(base.applying(.full).concurrency == base.concurrency)
        #expect(base.applying(.full).maxBytesPerPhase == nil)
        #expect(base.applying(.light).concurrency == base.concurrency)
        #expect(base.applying(.light).maxBytesPerPhase == 25_000_000)
        #expect(base.applying(.singleConnection).concurrency == 1)
        #expect(base.applying(.singleConnection).maxBytesPerPhase == nil)
    }

    @Test("A capped run stops at the cap, early, with a real result")
    func capIsNeverExceeded() async throws {
        let cap = 3_000_000
        var server = StubServer()
        server.servesRequestedSize = true
        let url = server.install()
        defer { StubServer.uninstall(url) }
        let runner = SpeedTestRunner(config: config(url, cap: cap), timing: .stub, protocolClasses: [StubProtocol.self])
        let started = ContinuousClock.now
        runner.start(mode: .light)
        #expect(await waitUntil(timeout: 20) { !runner.isRunning })
        #expect(runner.phase == .finished)
        let result = try #require(runner.result)
        #expect(result.mode == .light)
        #expect(result.download.bytes == UInt64(cap))
        #expect(result.upload.bytes == UInt64(cap))
        #expect(result.downloadMbps > 0)
        #expect(result.uploadMbps > 0)
        // Two 6 s phases would take 12 s.
        #expect((ContinuousClock.now - started).timeInterval < 9)
        // What went out agrees with what was counted.
        #expect(StubServer.current(url)?.requestedDownloadBytes == cap)
    }

    @Test("Dropped downloads don't push a capped run past its cap")
    func capHoldsThroughDrops() async throws {
        let cap = 2_000_000
        var server = StubServer()
        server.servesRequestedSize = true
        server.dropNextDownloads = 3
        let url = server.install()
        defer { StubServer.uninstall(url) }
        // Longer than the phase: a CI simulator can pause for seconds right
        // after a drop, which would read as a lost link. LossWatchTests cover
        // the real limit.
        var timing = SpeedTestRunner.Timing.stub
        timing.stallSeconds = 10
        let runner = SpeedTestRunner(config: config(url, cap: cap), timing: timing, protocolClasses: [StubProtocol.self])
        runner.start(mode: .light)
        #expect(await waitUntil(timeout: 20) { !runner.isRunning })
        #expect(runner.phase == .finished)
        // Dropped requests are charged in full, so less than the cap is counted.
        let bytes = try #require(runner.result).download.bytes
        #expect(bytes > 0 && bytes < UInt64(cap))
        // It ended because the budget was spent, not early and not past it.
        #expect(StubServer.current(url)?.requestedDownloadBytes == cap)
    }

    @Test("A refused capped run still reports the refusal")
    func refusalIsNotMistakenForTheCap() async {
        var server = StubServer()
        server.download = .respond(status: 429)
        let url = server.install()
        defer { StubServer.uninstall(url) }
        var config = config(url, cap: 1_000_000)
        config.downloadDuration = 1
        let runner = SpeedTestRunner(config: config, timing: .stub, protocolClasses: [StubProtocol.self])
        runner.start(mode: .light)
        #expect(await waitUntil { !runner.isRunning })
        #expect(runner.phase == .failed(.rejected(statusCode: 429)))
    }

    @Test("A single connection run never has two transfers at once, and still probes")
    func singleConnection() async throws {
        let url = StubServer().install()
        defer { StubServer.uninstall(url) }
        let runner = SpeedTestRunner(config: .stub(url), timing: .stub, protocolClasses: [StubProtocol.self])
        runner.start(mode: .singleConnection)
        #expect(await waitUntil { !runner.isRunning })
        let result = try #require(runner.result)
        #expect(result.mode == .singleConnection)
        #expect(result.downloadLoadedLatency != nil)
        #expect(result.uploadLoadedLatency != nil)
        // Each stub download takes at least 20 ms, so one worker fits at
        // most 50 in the 1 s phase.
        #expect((StubServer.current(url)?.downloadCount ?? .max) <= 51)
    }

    @Test("Cancelling brings back the earlier run's mode with its result")
    func cancelRestoresMode() async {
        let url = StubServer().install()
        defer { StubServer.uninstall(url) }
        let runner = SpeedTestRunner(config: .stub(url), timing: .stub, protocolClasses: [StubProtocol.self])
        runner.start(mode: .singleConnection)
        #expect(await waitUntil { runner.phase == .finished })
        runner.start(mode: .light)
        #expect(runner.mode == .light)
        runner.cancel()
        #expect(runner.mode == .singleConnection)
    }
}
