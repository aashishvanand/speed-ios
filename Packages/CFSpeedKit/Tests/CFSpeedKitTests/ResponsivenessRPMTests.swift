import Foundation
import Testing
@testable import CFSpeedKit

@Suite("Responsiveness RPM estimate")
struct ResponsivenessRPMTests {
    @Test("Computes 60,000 divided by loaded latency rounded to nearest integer", arguments: [
        (60.0, 1000),
        (30.0, 2000),
        (20.0, 3000),
        (100.0, 600),
        (25.0, 2400),
        (45.0, 1333),
        (120_000.0, 1),
    ])
    func calculatesEstimatedRPM(latencyMs: Double, expectedRPM: Int) {
        #expect(SpeedFormat.responsivenessRPM(loadedLatencyMs: latencyMs) == expectedRPM)
    }

    @Test func returnsNilForMissingOrInvalidLatency() {
        #expect(SpeedFormat.responsivenessRPM(loadedLatencyMs: nil) == nil)
        #expect(SpeedFormat.responsivenessRPM(loadedLatencyMs: 0) == nil)
        #expect(SpeedFormat.responsivenessRPM(loadedLatencyMs: -10) == nil)
        #expect(SpeedFormat.responsivenessRPM(loadedLatencyMs: .nan) == nil)
        #expect(SpeedFormat.responsivenessRPM(loadedLatencyMs: .infinity) == nil)
        #expect(SpeedFormat.responsivenessRPM(loadedLatencyMs: -.infinity) == nil)
    }
}
