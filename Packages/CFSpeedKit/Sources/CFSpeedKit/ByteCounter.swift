import Foundation
import os

/// Thread-safe cumulative byte counter shared by concurrent download/upload
/// workers.
///
/// Lock-backed rather than an actor on purpose: it's incremented from
/// URLSession delegate callbacks for every received chunk / upload progress
/// event. An actor would need a `Task { await counter.add(n) }` per callback —
/// thousands of task allocations and executor hops per second per worker,
/// competing with the sampling clock on the cooperative pool, and leaving
/// each snapshot lagging the wire by however many hops were still queued.
/// An uncontended unfair lock is a few nanoseconds and is exact.
final class ByteCounter: Sendable {
    private struct State {
        var total: UInt64 = 0
        /// Bytes per sampling tick; the last entry is the tick still open.
        var ticks: [UInt64] = [0]
        var errors: UInt64 = 0
        var lastRejectedStatus: Int?
        var accepted = 0
        var lastTransportErrorAt: ContinuousClock.Instant?
        var lastTransportFailure: TestFailure?
        var lastResponseAt: ContinuousClock.Instant?
        var runningWorkers = 0
        var workersFinishedAt: ContinuousClock.Instant?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Returns the index of the tick the bytes were counted in, so a caller
    /// that may have to take them back can say where they went.
    @discardableResult
    func add(_ n: UInt64) -> Int {
        state.withLock {
            $0.total &+= n
            $0.ticks[$0.ticks.count - 1] &+= n
            return $0.ticks.count - 1
        }
    }

    /// Takes back bytes already counted for a request the server rejected,
    /// from the ticks they were counted in as well as from the total.
    /// Otherwise the refused bytes would stay in those ticks' samples and
    /// raise the average.
    func subtract(_ bytesByTick: [Int: UInt64]) {
        state.withLock { state in
            for (tick, n) in bytesByTick where state.ticks.indices.contains(tick) {
                state.total -= min(n, state.total)
                state.ticks[tick] -= min(n, state.ticks[tick])
            }
        }
    }

    /// Ends the current sampling tick, starts the next, and returns the total.
    func closeTick() -> UInt64 {
        state.withLock {
            $0.ticks.append(0)
            return $0.total
        }
    }

    /// Bytes in each closed tick, without any since taken back.
    var closedTicks: [UInt64] {
        state.withLock { Array($0.ticks.dropLast()) }
    }

    func recordError() {
        state.withLock { $0.errors += 1 }
    }

    /// A request that failed on the wire (dropped connection, timeout, no
    /// route), as opposed to one the server answered. `LossWatch` uses when
    /// the last one happened to tell a dead link from a slow one.
    func recordTransportError(_ error: Error) {
        let failure = TestFailure(probeError: error)
        state.withLock {
            $0.errors += 1
            $0.lastTransportErrorAt = .now
            $0.lastTransportFailure = failure
        }
    }

    var lastTransportError: (at: ContinuousClock.Instant, failure: TestFailure)? {
        state.withLock { state in
            guard let at = state.lastTransportErrorAt, let failure = state.lastTransportFailure else { return nil }
            return (at, failure)
        }
    }

    /// A request the server answered with a 2xx, counted when its headers
    /// arrive (a long download may still be streaming at the deadline).
    func recordAccepted() {
        state.withLock {
            $0.accepted += 1
            $0.lastResponseAt = .now
        }
    }

    var acceptedRequests: Int {
        state.withLock { $0.accepted }
    }

    /// A request the server answered with a non-2xx status.
    func recordRejection(status: Int) {
        state.withLock {
            $0.errors += 1
            $0.lastRejectedStatus = status
            $0.lastResponseAt = .now
        }
    }

    /// When the server last answered a request, 2xx or not. A transport
    /// error older than this no longer means the link is down: the server
    /// has been reached since.
    ///
    /// Every timestamp here is read inside the lock, so stores follow lock
    /// order: a worker preempted between reading the clock and locking
    /// can't write an instant older than one already stored, which would
    /// make a superseded transport error look live again.
    var lastResponseAt: ContinuousClock.Instant? {
        state.withLock { $0.lastResponseAt }
    }

    /// Set before the phase's workers start.
    func expectWorkers(_ count: Int) {
        state.withLock { $0.runningWorkers = count }
    }

    /// Returns true for the last worker.
    func workerFinished() -> Bool {
        state.withLock {
            $0.runningWorkers -= 1
            guard $0.runningWorkers == 0 else { return false }
            $0.workersFinishedAt = .now
            return true
        }
    }

    /// When the last worker returned. Before the phase deadline that means
    /// the byte budget is spent and every transfer has finished.
    var workersFinishedAt: ContinuousClock.Instant? {
        state.withLock { $0.workersFinishedAt }
    }

    func snapshot() -> (total: UInt64, errors: UInt64) {
        state.withLock { ($0.total, $0.errors) }
    }

    var lastRejectedStatus: Int? {
        state.withLock { $0.lastRejectedStatus }
    }
}

/// The bytes a phase may still move, shared by its workers.
///
/// Workers take their share before a request goes out, so the requests in
/// flight can never add up to more than the limit. A download that ends with
/// a response gives back what it didn't move. Uploads and dropped requests
/// give nothing back: when a connection drops, the server can have received
/// up to about 2 MB that `didSendBodyData` never reported.
final class ByteBudget: Sendable {
    /// Smallest share handed out while more than this is left, so the end of
    /// the budget doesn't turn into a long tail of tiny requests.
    static let minimumShare = 64 * 1024

    private let remaining: OSAllocatedUnfairLock<Int>
    private let workers: Int

    init(limit: Int, workers: Int) {
        remaining = OSAllocatedUnfairLock(initialState: limit)
        self.workers = max(workers, 1)
    }

    /// Takes up to `wanted` bytes, or returns 0 when none are left. Never
    /// more than an even split of the rest, so the workers run out together
    /// instead of one carrying a large request alone at the end.
    func take(_ wanted: Int) -> Int {
        remaining.withLock { remaining in
            let share = max(remaining / workers, Self.minimumShare)
            let granted = min(wanted, share, remaining)
            remaining -= granted
            return granted
        }
    }

    /// Returns what a request of `granted` bytes didn't move.
    func giveBack(granted: Int, moved: UInt64) {
        let unused = granted - Int(clamping: moved)
        guard unused > 0 else { return }
        remaining.withLock { $0 += unused }
    }
}

/// One-shot flag: exactly one of several racing callers wins `claim()`.
final class OneShot: Sendable {
    private let claimed = OSAllocatedUnfairLock(initialState: false)

    func claim() -> Bool {
        claimed.withLock { claimed in
            guard !claimed else { return false }
            claimed = true
            return true
        }
    }
}

/// A non-2xx HTTP status. Thrown by latency probes, and reported (not thrown)
/// by transfers so the worker can count the rejection.
struct HTTPStatusError: Error, Equatable {
    let statusCode: Int
}

extension HTTPURLResponse {
    var isSuccess: Bool { (200..<300).contains(statusCode) }
}

/// How one transfer ended.
struct TransferOutcome: Sendable {
    /// The response, if headers arrived.
    var response: HTTPURLResponse?
    /// Upload body bytes this request added to the counter.
    var bytesSent: UInt64
    /// `bytesSent` by the sampling tick each byte was counted in.
    var bytesSentByTick: [Int: UInt64] = [:]
    /// Download body bytes this request added to the counter.
    var bytesReceived: UInt64 = 0

    var rejectedStatus: Int? {
        guard let response, !response.isSuccess else { return nil }
        return response.statusCode
    }
}

/// Per-task delegate for both directions of a throughput transfer.
///
/// - Download: body bytes stream into the counter and are discarded at once,
///   never buffered.
/// - Upload: send progress streams into the counter; the (tiny) response body
///   is discarded, with a size cap so a misbehaving server can't make us
///   buffer or read without bound.
///
/// Either way the status code is checked as soon as headers arrive: a non-2xx
/// response is cancelled before any of its body is counted, so error pages
/// never inflate a measurement.
///
/// Downloads use a raw data task rather than `URLSession.bytes(for:)` because
/// `AsyncBytes` vends a single *byte* per `await`: at line rate that is millions
/// of async resumptions per second, per worker. With several workers running
/// concurrently that pins every thread in the cooperative pool, so the sampling
/// tick that drives the live graph never gets scheduled and the phase overruns
/// its duration by an order of magnitude.
final class TransferDelegate: NSObject, URLSessionDataDelegate, Sendable {
    enum Direction: Sendable {
        case download
        /// `bodyLength` is the full upload size, used to credit bytes a 2xx
        /// response proves were delivered but that progress didn't report.
        case upload(bodyLength: UInt64)
    }

    /// Cap on a response body we read only to throw away (upload replies).
    static let maxDiscardedResponseBytes = 64 * 1024

    private struct State {
        var continuation: CheckedContinuation<TransferOutcome, Error>?
        var response: HTTPURLResponse?
        var lastReportedSent: Int64 = 0
        var bytesSent: UInt64 = 0
        var bytesSentByTick: [Int: UInt64] = [:]
        var bytesReceived: UInt64 = 0
        var discarded = 0
        var rejected = false
        var finished = false
    }

    private let direction: Direction
    private let counter: ByteCounter
    private let onResponse: @Sendable (URLResponse) -> Void
    private let state = OSAllocatedUnfairLock<State>(uncheckedState: State())

    init(direction: Direction, counter: ByteCounter, onResponse: @escaping @Sendable (URLResponse) -> Void = { _ in }) {
        self.direction = direction
        self.counter = counter
        self.onResponse = onResponse
    }

    /// Hands the delegate the continuation to resume once the task completes.
    /// Called before `resume()`, so it always runs ahead of any callback.
    func attach(_ continuation: CheckedContinuation<TransferOutcome, Error>) {
        state.withLockUnchecked { $0.continuation = continuation }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        let ok = http?.isSuccess ?? false
        state.withLockUnchecked {
            $0.response = http
            $0.rejected = !ok
        }
        if ok { counter.recordAccepted() }
        onResponse(response)
        // Don't read an error page's body at all.
        completionHandler(ok ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }
        switch direction {
        case .download:
            counter.add(UInt64(data.count))
            state.withLockUnchecked { $0.bytesReceived += UInt64(data.count) }
        case .upload:
            let overLimit = state.withLockUnchecked { state -> Bool in
                state.discarded += data.count
                return state.discarded > Self.maxDiscardedResponseBytes
            }
            if overLimit { dataTask.cancel() }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        state.withLockUnchecked { state in
            let delta = totalBytesSent - state.lastReportedSent
            guard delta > 0 else { return }
            state.lastReportedSent = totalBytesSent
            state.bytesSent += UInt64(delta)
            state.bytesSentByTick[counter.add(UInt64(delta)), default: 0] += UInt64(delta)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (continuation, outcome, rejected) = state.withLockUnchecked { state -> (CheckedContinuation<TransferOutcome, Error>?, TransferOutcome, Bool) in
            guard !state.finished else { return (nil, TransferOutcome(bytesSent: 0), false) }
            state.finished = true
            // A 2xx reply to a POST means the server took the whole body;
            // credit whatever progress callbacks didn't report.
            if error == nil, case .upload(let bodyLength) = direction, state.response?.isSuccess == true, state.bytesSent < bodyLength {
                let missing = bodyLength - state.bytesSent
                state.bytesSent = bodyLength
                state.bytesSentByTick[counter.add(missing), default: 0] += missing
            }
            defer { state.continuation = nil }
            return (state.continuation, TransferOutcome(response: state.response, bytesSent: state.bytesSent, bytesSentByTick: state.bytesSentByTick, bytesReceived: state.bytesReceived), state.rejected)
        }
        // Our own `.cancel` of a rejected response surfaces as a cancellation
        // error; report the status instead so the worker can count it.
        if let error, !rejected {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume(returning: outcome)
        }
    }
}

/// Runs a single transfer task to completion through a `TransferDelegate`.
/// Honours task cancellation by cancelling the underlying transfer
/// mid-stream, so a phase ends on its clock even when one body would take far
/// longer than the phase.
func runTransfer(_ task: URLSessionTask, delegate: TransferDelegate) async throws -> TransferOutcome {
    task.delegate = delegate
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            delegate.attach(continuation)
            task.resume()
        }
    } onCancel: {
        task.cancel()
    }
}
