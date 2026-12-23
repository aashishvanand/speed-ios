import Foundation
import Testing
@testable import CFSpeedKit

@Suite("Bufferbloat grading")
struct BufferbloatGradeTests {
    @Test("Maps latency increases at every Waveform boundary", arguments: [
        (-5.0, BufferbloatGrade.aPlus),
        (0.0, BufferbloatGrade.aPlus),
        (4.999, BufferbloatGrade.aPlus),
        (5.0, BufferbloatGrade.a),
        (29.999, BufferbloatGrade.a),
        (30.0, BufferbloatGrade.b),
        (59.999, BufferbloatGrade.b),
        (60.0, BufferbloatGrade.c),
        (199.999, BufferbloatGrade.c),
        (200.0, BufferbloatGrade.d),
        (399.999, BufferbloatGrade.d),
        (400.0, BufferbloatGrade.f),
        (1200.0, BufferbloatGrade.f),
    ])
    func gradesAtBoundaries(increaseMs: Double, expected: BufferbloatGrade) {
        #expect(BufferbloatGrade(latencyIncreaseMs: increaseMs) == expected)
    }

    @Test func rejectsNonFiniteValues() {
        #expect(BufferbloatGrade(latencyIncreaseMs: .nan) == nil)
        #expect(BufferbloatGrade(latencyIncreaseMs: .infinity) == nil)
        #expect(BufferbloatGrade(latencyIncreaseMs: -.infinity) == nil)
    }

    @Test func showsRouterTipOnlyForWorseThanB() {
        #expect(!BufferbloatGrade.aPlus.needsRouterTip)
        #expect(!BufferbloatGrade.a.needsRouterTip)
        #expect(!BufferbloatGrade.b.needsRouterTip)
        #expect(BufferbloatGrade.c.needsRouterTip)
        #expect(BufferbloatGrade.d.needsRouterTip)
        #expect(BufferbloatGrade.f.needsRouterTip)
    }

    @Test func testResultHidesGradeWhenLoadedLatencyMissing() {
        let result = TestResult(
            meta: NetworkMeta(),
            idleLatency: LatencySummary(samples: [10, 12, 11])!,
            download: .zero,
            downloadLoadedLatency: nil,
            upload: .zero,
            uploadLoadedLatency: nil
        )
        #expect(result.loadedLatencyIncreaseMs == nil)
        #expect(result.bufferbloatGrade == nil)
    }

    @Test func nonFiniteLatencyHasNoIncrease() {
        #expect(TestResult.loadedLatencyIncreaseMs(idleMedianMs: .nan, downloadLoadedMedianMs: 20, uploadLoadedMedianMs: 30) == nil)
        #expect(TestResult.loadedLatencyIncreaseMs(idleMedianMs: 10, downloadLoadedMedianMs: .nan, uploadLoadedMedianMs: 30) == nil)
        #expect(TestResult.loadedLatencyIncreaseMs(idleMedianMs: 10, downloadLoadedMedianMs: nil, uploadLoadedMedianMs: .infinity) == nil)
    }

    @Test func testResultUsesWorstLoadedPhase() {
        let result = TestResult(
            meta: NetworkMeta(),
            idleLatency: LatencySummary(samples: [10, 10])!,
            download: .zero,
            downloadLoadedLatency: LatencySummary(samples: [25, 25]), // +15 ms (A)
            upload: .zero,
            uploadLoadedLatency: LatencySummary(samples: [80, 80]) // +70 ms (C)
        )
        #expect(result.loadedLatencyIncreaseMs == 70)
        #expect(result.bufferbloatGrade == .c)
    }
}
