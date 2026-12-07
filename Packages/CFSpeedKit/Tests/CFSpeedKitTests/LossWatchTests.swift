import Foundation
import Testing
@testable import CFSpeedKit

@Suite("Loss detection mid-phase")
struct LossWatchTests {
    private func watch(_ status: NetworkStatus? = nil) -> LossWatch {
        LossWatch(networkStatus: { status }, stallSeconds: 3)
    }

    /// Lets the clock move so two recorded events get distinct instants.
    private func tick() async throws {
        try await Task.sleep(for: .milliseconds(2))
    }

    @Test("A transport error and no progress for the stall window is a loss")
    func transportErrorStalls() {
        let counter = ByteCounter()
        let start = ContinuousClock.now
        counter.recordTransportError(URLError(.networkConnectionLost))
        let failure = watch().failure(counter: counter, movedBytes: false, lastProgress: start, now: start + .seconds(4))
        #expect(failure == .interrupted)
    }

    @Test("An HTTP answer after a transport error clears it, so a refusal reads as a refusal")
    func rejectionSupersedesTransportError() async throws {
        let counter = ByteCounter()
        let start = ContinuousClock.now
        counter.recordTransportError(URLError(.networkConnectionLost))
        try await tick()
        counter.recordRejection(status: 429)
        let failure = watch().failure(counter: counter, movedBytes: false, lastProgress: start, now: start + .seconds(4))
        #expect(failure == nil)

        // The phase then ends on its deadline with nothing accepted.
        let outcome = PhaseOutcome(summary: .zero, lastRejectedStatus: 429)
        #expect(outcome.measurementFailure == .rejected(statusCode: 429))
    }

    @Test("A new transport error after an HTTP answer is live again")
    func laterTransportErrorStillCounts() async throws {
        let counter = ByteCounter()
        let start = ContinuousClock.now
        counter.recordRejection(status: 429)
        try await tick()
        counter.recordTransportError(URLError(.networkConnectionLost))
        let failure = watch().failure(counter: counter, movedBytes: false, lastProgress: start, now: start + .seconds(4))
        #expect(failure == .interrupted)
    }

    @Test("A data-not-allowed error the link recovered from doesn't name a later loss")
    func staleDataNotAllowedIsIgnored() async throws {
        let counter = ByteCounter()
        counter.recordTransportError(URLError(.dataNotAllowed))
        try await tick()
        let progress = ContinuousClock.now
        let failure = watch(NetworkStatus(isConnected: false))
            .failure(counter: counter, movedBytes: false, lastProgress: progress, now: progress + .seconds(1))
        #expect(failure == .interrupted)
    }

    @Test("A live data-not-allowed error, or a blocked path, reports data not allowed")
    func liveDataNotAllowed() {
        let counter = ByteCounter()
        let start = ContinuousClock.now
        counter.recordTransportError(URLError(.dataNotAllowed))
        #expect(watch().failure(counter: counter, movedBytes: false, lastProgress: start, now: start + .seconds(4)) == .dataNotAllowed)

        let quiet = ByteCounter()
        let blocked = watch(NetworkStatus(isConnected: false, isBlocked: true))
        #expect(blocked.failure(counter: quiet, movedBytes: false, lastProgress: start, now: start) == .dataNotAllowed)
    }
}
