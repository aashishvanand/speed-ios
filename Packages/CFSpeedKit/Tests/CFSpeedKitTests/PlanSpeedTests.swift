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

    @Test("Typed speeds follow the region's separators", arguments: [
        ("500", "en_US", 500.0),
        ("1,000", "en_US", 1000.0),
        ("1,000.5", "en_US", 1000.5),
        ("2.5", "en_US", 2.5),
        ("1,5", "en_US", 1.5),
        ("1,00,000", "en_IN", 100_000.0),
        ("1.000", "de_DE", 1000.0),
        ("2,5", "de_DE", 2.5),
        ("2.5", "de_DE", 2.5),
        ("1 000", "fr_FR", 1000.0),
        (" 300 ", "en_US", 300.0),
        ("٥٠٠", "ar_EG", 500.0),
    ])
    func parsesTypedSpeeds(input: String, locale: String, expected: Double) {
        #expect(SpeedFormat.planMbps(fromInput: input, locale: Locale(identifier: locale)) == expected)
    }

    @Test("Anything that isn't a positive speed is refused", arguments: ["", " ", "0", "-5", "abc", "1e3", "inf", "nan", "1.2.3", "0x10"])
    func refusesOtherText(input: String) {
        #expect(SpeedFormat.planMbps(fromInput: input, locale: us) == nil)
    }

    @Test("Editing a saved speed gives the same speed back", arguments: ["en_US", "de_DE", "fr_FR", "en_IN", "ar_EG"])
    func inputRoundTrips(identifier: String) {
        let locale = Locale(identifier: identifier)
        for speed in [2.5, 300, 1000, 1234.56] {
            #expect(SpeedFormat.planMbps(fromInput: SpeedFormat.planInputText(speed, locale: locale), locale: locale) == speed)
        }
        #expect(SpeedFormat.planInputText(0, locale: locale) == "")
    }
}
