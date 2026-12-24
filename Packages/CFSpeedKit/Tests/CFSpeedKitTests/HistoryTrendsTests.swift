import Foundation
import Testing
@testable import CFSpeedKit

struct HistoryTrendsTests {
    private func entry(_ connection: ConnectionType = .wifi, isp: String? = "Fiber", mode: TestMode = .full, down: Double? = nil, up: Double? = nil) -> TestHistoryEntry {
        TestHistoryEntry(
            downloadMbps: 1, uploadMbps: 1, pingMs: 1, jitterMs: 1, ispName: isp, connectionType: connection,
            downloadLoadedLatencyMs: down, uploadLoadedLatencyMs: up, testMode: mode
        )
    }

    @Test func anEmptyFilterMatchesEverything() {
        #expect(!HistoryFilter().isActive)
        #expect(HistoryFilter().matches(entry()))
        #expect(HistoryFilter().matches(entry(.unknown, isp: nil, mode: .light)))
    }

    @Test func everyPartOfAFilterMustMatch() {
        let filter = HistoryFilter(connection: .wifi, isp: "Fiber", testMode: .full)
        #expect(filter.isActive)
        #expect(filter.matches(entry()))
        #expect(!filter.matches(entry(.cellular)))
        #expect(!filter.matches(entry(isp: "Mobile")))
        #expect(!filter.matches(entry(isp: nil)))
        #expect(!filter.matches(entry(mode: .light)))
    }

    @Test(arguments: [
        ([100, 100, 200, 200], HistoryTrend.rising),
        ([200, 200, 100, 100], .falling),
        ([100, 104, 98, 105], .steady),
        // Exactly 10% counts as a change, just under doesn't.
        ([20, 20, 22, 22], .rising),
        ([20, 20, 18, 18], .falling),
        ([20, 20, 21.9, 21.9], .steady),
        ([20, 20, 18.1, 18.1], .steady),
        // One outlier at the end doesn't make a trend.
        ([100, 100, 100, 100, 100, 900], .steady),
        ([0, 0, 0, 0], .steady),
        ([0, 0, 5, 5], .rising),
    ])
    func comparesOlderAndNewerHalves(values: [Double], expected: HistoryTrend) {
        #expect(HistoryTrend(values) == expected)
    }

    @Test func tooFewValuesHaveNoTrend() {
        #expect(HistoryTrend([]) == nil)
        #expect(HistoryTrend([1, 50, 100]) == nil)
    }

    @Test func loadedLatencyIsTheWorseDirection() {
        #expect(entry(down: 20, up: 30).worstLoadedLatencyMs == 30)
        #expect(entry(down: 20).worstLoadedLatencyMs == 20)
        #expect(entry().worstLoadedLatencyMs == nil)
    }
}
