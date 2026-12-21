import Foundation
import Testing
@testable import CFSpeedKit

@Suite("Plan speed comparison")
struct PlanSpeedTests {
    private let us = Locale(identifier: "en_US")

    @Test func formatsPercentageAndUnitsForMbpsAndGbps() {
        #expect(SpeedFormat.planComparisonText(measuredMbps: 410, planMbps: 500, locale: us) == "82% of your 500 Mbps plan")
        #expect(SpeedFormat.planComparisonText(measuredMbps: 1050, planMbps: 1000, locale: us) == "105% of your 1.00 Gbps plan")
        #expect(SpeedFormat.planComparisonText(measuredMbps: 999.7, planMbps: 999.7, locale: us) == "100% of your 1.00 Gbps plan")
        #expect(SpeedFormat.planComparisonText(measuredMbps: -5, planMbps: 100, locale: us) == "0% of your 100 Mbps plan")
    }

    @Test func returnsNilWhenNoValidPlanIsSet() {
        #expect(SpeedFormat.planComparisonText(measuredMbps: 100, planMbps: 0, locale: us) == nil)
        #expect(SpeedFormat.planComparisonText(measuredMbps: 100, planMbps: -50, locale: us) == nil)
        #expect(SpeedFormat.planComparisonText(measuredMbps: 100, planMbps: .nan, locale: us) == nil)
        #expect(SpeedFormat.planComparisonText(measuredMbps: 100, planMbps: .infinity, locale: us) == nil)
        #expect(SpeedFormat.planComparisonText(measuredMbps: .nan, planMbps: 500, locale: us) == nil)
    }
}
