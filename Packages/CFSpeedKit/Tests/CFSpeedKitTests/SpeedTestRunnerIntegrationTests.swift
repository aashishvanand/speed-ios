import XCTest
@testable import CFSpeedKit

/// Hits the real speed.cloudflare.com endpoints. Not run in CI by default —
/// used to manually sanity-check the engine end-to-end.
final class SpeedTestRunnerIntegrationTests: XCTestCase {
    @MainActor
    func testRunnerCompletesAgainstRealEndpoint() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CF_SPEEDTEST_LIVE"] == "1", "set CF_SPEEDTEST_LIVE=1 to run live network test")

        let config = SpeedTestConfig(
            baseURL: URL(string: "https://speed.cloudflare.com")!,
            concurrency: 4,
            downloadDuration: 3,
            uploadDuration: 3,
            downloadBytesPerRequest: 10_000_000,
            uploadBytesPerRequest: 2_000_000,
            idleLatencyProbeCount: 5,
            sampleInterval: 0.2,
            bothDirectionsDuration: 3
        )
        let runner = SpeedTestRunner(config: config)
        let started = ContinuousClock.now
        runner.start(bothDirections: true)

        let deadline = Date().addingTimeInterval(30)
        while runner.result == nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 200_000_000)
        }

        let result = try XCTUnwrap(runner.result)
        // Phases must end on their clock, not when the slowest request does:
        // three 3 s phases of transfer plus latency probes and setup.
        let total = (ContinuousClock.now - started).timeInterval
        XCTAssertLessThan(total, 18, "run took \(total)s — a phase overran its duration")
        XCTAssertNotNil(result.meta.colo)
        XCTAssertGreaterThan(result.download.meanMbps, 0)
        XCTAssertGreaterThan(result.upload.meanMbps, 0)
        XCTAssertGreaterThan(result.idleLatency.avgMs, 0)
        let both = try XCTUnwrap(result.bothDirections)
        XCTAssertGreaterThan(both.bytes, 0)
        XCTAssertNotNil(both.loadedLatency)
        print("Loaded latency: \(result.downloadLoadedLatency?.medianMs ?? -1) ms down, \(result.uploadLoadedLatency?.medianMs ?? -1) ms up, \(both.loadedLatency?.medianMs ?? -1) ms both (\(both.loadedLatency?.samples.count ?? 0) probes, \(both.bytes) bytes)")
        print("Download: \(result.download.meanMbps) Mbps, Upload: \(result.upload.meanMbps) Mbps, Latency: \(result.idleLatency.avgMs) ms, Colo: \(result.meta.colo ?? "?")")
    }

    /// A few KB. Which versions answer depends on the network.
    func testComparesIPVersionsAgainstRealEndpoint() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CF_SPEEDTEST_LIVE"] == "1", "set CF_SPEEDTEST_LIVE=1 to run live network test")
        let started = ContinuousClock.now
        let result = await IPVersionComparison.measure(baseURL: SpeedTestConfig.default.baseURL)
        print("IPv4: \(result.ipv4Ms ?? -1) ms, IPv6: \(result.ipv6Ms ?? -1) ms in \((ContinuousClock.now - started).timeInterval) s")
        XCTAssertTrue(result.ipv4Ms != nil || result.ipv6Ms != nil)
    }
}
