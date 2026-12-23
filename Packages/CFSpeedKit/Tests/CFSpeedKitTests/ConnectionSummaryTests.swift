import Foundation
import Testing
@testable import CFSpeedKit

@Suite("Plain-language connection summary")
struct ConnectionSummaryTests {
    @Test("Classifies streaming capacity from Netflix published bitrates", arguments: [
        (2.9, ConnectionSummary.StreamingCapability.belowHD),
        (3.0, ConnectionSummary.StreamingCapability.hd720p),
        (4.9, ConnectionSummary.StreamingCapability.hd720p),
        (5.0, ConnectionSummary.StreamingCapability.fullHD1080p),
        (14.9, ConnectionSummary.StreamingCapability.fullHD1080p),
        (15.0, ConnectionSummary.StreamingCapability.ultraHD4K(streams: 1)),
        (30.0, ConnectionSummary.StreamingCapability.ultraHD4K(streams: 2)),
        (75.0, ConnectionSummary.StreamingCapability.ultraHD4K(streams: 5)),
    ])
    func classifiesStreaming(downloadMbps: Double, expected: ConnectionSummary.StreamingCapability) {
        let summary = ConnectionSummary(downloadMbps: downloadMbps, uploadMbps: 10, loadedLatencyIncreaseMs: 10)
        #expect(summary.streaming == expected)
    }

    @Test func classifiesVideoCallsWithZoomAndWaveformThresholds() {
        #expect(ConnectionSummary(downloadMbps: 100, uploadMbps: 20, loadedLatencyIncreaseMs: 10).videoCalls == .smoothHD1080p)
        #expect(ConnectionSummary(downloadMbps: 2.5, uploadMbps: 3.0, loadedLatencyIncreaseMs: 10).videoCalls == .smoothHD720p)
        #expect(ConnectionSummary(downloadMbps: 1.7, uploadMbps: 10, loadedLatencyIncreaseMs: 10).videoCalls == .limitedBandwidth)
        #expect(ConnectionSummary(downloadMbps: 10, uploadMbps: 2.5, loadedLatencyIncreaseMs: 10).videoCalls == .limitedBandwidth)
        #expect(ConnectionSummary(downloadMbps: 1, uploadMbps: 1, loadedLatencyIncreaseMs: 100).videoCalls == .limitedBandwidth)
        #expect(ConnectionSummary(downloadMbps: 100, uploadMbps: 50, loadedLatencyIncreaseMs: 60).videoCalls == .mayStutterUnderLoad)
        #expect(ConnectionSummary(downloadMbps: 100, uploadMbps: 50, loadedLatencyIncreaseMs: 59.9).videoCalls == .smoothHD1080p)
    }

    @Test func hidesSummaryWhenLoadedLatencyOrQualityMissing() {
        let result = TestResult(
            meta: NetworkMeta(),
            idleLatency: LatencySummary(samples: [10, 11])!,
            download: ThroughputSummary(bytes: 1_000_000, durationSeconds: 1, meanMbps: 50, medianMbps: 50, p25Mbps: 50, p75Mbps: 50, p90Mbps: 50),
            downloadLoadedLatency: nil,
            upload: ThroughputSummary(bytes: 500_000, durationSeconds: 1, meanMbps: 20, medianMbps: 20, p25Mbps: 20, p75Mbps: 20, p90Mbps: 20),
            uploadLoadedLatency: nil
        )
        #expect(ConnectionSummary(result: result) == nil)
    }

    @Test func producesSummaryWhenMeasured() {
        let result = TestResult(
            meta: NetworkMeta(),
            idleLatency: LatencySummary(samples: [10, 12])!,
            download: ThroughputSummary(bytes: 1_000_000, durationSeconds: 1, meanMbps: 45, medianMbps: 45, p25Mbps: 45, p75Mbps: 45, p90Mbps: 45),
            downloadLoadedLatency: LatencySummary(samples: [18, 22]),
            upload: ThroughputSummary(bytes: 500_000, durationSeconds: 1, meanMbps: 10, medianMbps: 10, p25Mbps: 10, p75Mbps: 10, p90Mbps: 10),
            uploadLoadedLatency: LatencySummary(samples: [20, 24])
        )
        let summary = ConnectionSummary(result: result)
        #expect(summary?.streaming == .ultraHD4K(streams: 3))
        #expect(summary?.videoCalls == .smoothHD1080p)
    }
}
