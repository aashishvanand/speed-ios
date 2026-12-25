import Foundation

/// What a throughput phase produced, plus why it may have produced nothing.
struct PhaseOutcome: Sendable {
    var summary: ThroughputSummary
    /// The last non-2xx status the server answered with, if any. When a phase
    /// moved no bytes, this is the reason to report.
    var lastRejectedStatus: Int?
    /// Set when the link died partway through (see `LossWatch`). The phase
    /// stopped early and its summary is not a measurement.
    var failure: TestFailure? = nil
    /// Requests the server answered with a 2xx.
    var acceptedRequests: Int = 0
    /// The phase ended before its duration because its byte budget was spent.
    var reachedByteLimit = false
    /// Requests were failing when the phase ended, with none accepted since.
    var endedInFailure = false

    /// Why this phase can't stand as a measurement, or nil if it can.
    ///
    /// A phase the server refused fails as `.rejected` even when its byte
    /// total isn't quite 0: a refused upload still in flight when the phase
    /// deadline cancels it never gets its status, so its sent bytes can't be
    /// taken back out. With no accepted request at all, those leftovers are
    /// not throughput.
    var measurementFailure: TestFailure? {
        if let failure { return failure }
        if acceptedRequests == 0, let status = lastRejectedStatus {
            return .rejected(statusCode: status)
        }
        guard summary.bytes == 0 else {
            // Bytes in the ramp-up but none after it would read as 0 Mbps.
            return summary.meanMbps > 0 ? nil : .tooLittleData
        }
        if let status = lastRejectedStatus { return .rejected(statusCode: status) }
        return .interrupted
    }
}

/// What the OS says about the network right now.
struct NetworkStatus: Sendable, Equatable {
    /// There is a usable path (`NWPath.Status.satisfied`).
    var isConnected: Bool
    /// The path is unusable because policy denies this app (cellular or
    /// Wi-Fi data turned off for it in Settings).
    var isBlocked = false
}

/// How a throughput phase notices the connection dying partway through.
///
/// Like speed.cloudflare.com and Speedtest by Ookla, a phase whose link dies
/// fails instead of reporting a result built from the seconds before the
/// cut. It fails when either:
/// - the OS reports no path and the last tick moved no bytes (or a request
///   failed since the last progress), or
/// - a request failed on the wire and no byte has moved for `stallSeconds`.
///
/// A quiet stretch alone isn't enough: upload progress arrives in chunks
/// and a slow uplink can go seconds between callbacks. It takes a transport
/// error as well, so one dropped request on a working link doesn't end the
/// test either: the next request moves bytes and clears it.
struct LossWatch: Sendable {
    var networkStatus: @Sendable () -> NetworkStatus? = { nil }
    var stallSeconds: TimeInterval = 3

    static let `default` = LossWatch()

    /// Why the phase should stop now, or nil to keep going.
    func failure(counter: ByteCounter, movedBytes: Bool, lastProgress: ContinuousClock.Instant, now: ContinuousClock.Instant) -> TestFailure? {
        // A transport error counts only while nothing has superseded it: no
        // byte has moved since, and the server hasn't answered a request
        // since (a 429 after a dropped request proves the link is up).
        let lastResponse = counter.lastResponseAt
        let liveError = counter.lastTransportError.flatMap { error in
            let afterProgress = error.at >= lastProgress
            let afterResponse = lastResponse.map { error.at > $0 } ?? true
            return afterProgress && afterResponse ? error : nil
        }
        let errorSinceProgress = liveError != nil
        let status = networkStatus()
        let lost = status.map { !$0.isConnected && (!movedBytes || errorSinceProgress) } ?? false
        let stalled = errorSinceProgress && (now - lastProgress).timeInterval >= stallSeconds
        guard lost || stalled else { return nil }
        // Only a live error names the cause; one the link recovered from
        // says nothing about a later loss.
        if status?.isBlocked == true || liveError?.failure == .dataNotAllowed { return .dataNotAllowed }
        return .interrupted
    }
}

/// One throughput sample: Mbps over the interval `start..<end`, both measured
/// in seconds since the phase began.
struct ThroughputSample: Sendable, Equatable {
    var start: TimeInterval
    var end: TimeInterval
    var mbps: Double
}

/// Runs `concurrency` parallel download workers against /__down for `duration`,
/// sampling cumulative bytes every `sampleInterval` and emitting instantaneous
/// Mbps via `onTick`. Mirrors cloudflare-speed-cli's approach: fixed-duration
/// (not fixed-bytes) phases, ramp-up discarded from the final summary.
func runDownloadPhase(
    client: CloudflareClient,
    config: SpeedTestConfig,
    onMeta: @escaping @Sendable (NetworkMeta) -> Void,
    lossWatch: LossWatch = .default,
    onTransfersFinished: @escaping @Sendable () -> Void = {},
    onTick: @escaping @Sendable (Double, UInt64) -> Void
) async -> PhaseOutcome {
    let metaCaptured = OneShot()
    let budget = config.maxBytesPerPhase.map { ByteBudget(limit: $0, workers: config.concurrency) }
    return await measureThroughput(
        concurrency: config.concurrency,
        duration: config.downloadDuration,
        sampleInterval: config.sampleInterval,
        endsWithWorkers: budget != nil,
        onWorkersFinished: onTransfersFinished,
        lossWatch: lossWatch,
        onTick: onTick
    ) { counter in
        var requestBytes = config.downloadBytesPerRequest
        while !Task.isCancelled {
            if let budget {
                requestBytes = budget.take(requestBytes)
                if requestBytes == 0 { return }
            }
            let granted = requestBytes
            let request = URLRequest(url: client.downURL(bytes: requestBytes))
            let started = ContinuousClock.now
            let delegate = TransferDelegate(direction: .download, counter: counter) { response in
                // Only a real answer's headers describe the edge we're testing.
                guard (response as? HTTPURLResponse)?.isSuccess == true, metaCaptured.claim() else { return }
                onMeta(client.meta(from: response))
            }
            do {
                let outcome = try await client.perform(delegate) { $0.dataTask(with: request) }
                budget?.giveBack(granted: granted, moved: outcome.bytesReceived)
                if let status = outcome.rejectedStatus {
                    counter.recordRejection(status: status)
                    try? await Task.sleep(for: .milliseconds(100))
                } else if outcome.response == nil {
                    counter.recordError()
                    try? await Task.sleep(for: .milliseconds(100))
                } else if outcome.bytesReceived == 0 {
                    // A 2xx with no body (a proxy answering for the edge)
                    // returns at once; without a pause six workers would
                    // spin on it for the whole phase.
                    counter.recordError()
                    try? await Task.sleep(for: .milliseconds(100))
                } else {
                    requestBytes = nextDownloadRequestSize(
                        requested: requestBytes,
                        received: outcome.bytesReceived,
                        elapsed: (ContinuousClock.now - started).timeInterval,
                        floor: config.downloadBytesPerRequest
                    )
                }
            } catch {
                if Task.isCancelled { break }
                counter.recordTransportError(error)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}

/// How long a download request should ideally last. Long enough that
/// starting the next request is a small share of a worker's time, short
/// enough that one request is a small share of the phase.
let targetDownloadRequestSeconds: TimeInterval = 1

/// Size of a worker's next download request. On a fast link a fixed size
/// finishes in a fraction of a second (25 MB takes 0.02 s at 10 Gbps), so
/// per-request setup eats into the measurement; the size grows to what the
/// last request's rate would move in `targetDownloadRequestSeconds`.
///
/// Grows only from a request that delivered its whole body: a short body
/// says nothing about the link's rate. Never drops below `floor` (the
/// configured size) or rises past `SpeedTestConfig.maxDownloadBytesPerRequest`.
func nextDownloadRequestSize(requested: Int, received: UInt64, elapsed: TimeInterval, floor: Int) -> Int {
    nextRequestSize(requested: requested, transferred: received, elapsed: elapsed, floor: floor, ceiling: SpeedTestConfig.maxDownloadBytesPerRequest)
}

/// Size of a worker's next upload body, by the same rule as downloads: about
/// `targetDownloadRequestSeconds` at the last request's rate. On a fast
/// uplink a small fixed body takes a few milliseconds, so the request's round
/// trip and setup become a large share of each one and understate the
/// result; on a slow one a large body never finishes within the phase, and
/// its bytes are counted when they are buffered rather than when they leave. Never below `floor` (the configured size) or past `ceiling`, the
/// shared buffer every worker slices its body from.
func nextUploadRequestSize(requested: Int, sent: UInt64, elapsed: TimeInterval, floor: Int, ceiling: Int) -> Int {
    nextRequestSize(requested: requested, transferred: sent, elapsed: elapsed, floor: floor, ceiling: ceiling)
}

private func nextRequestSize(requested: Int, transferred: UInt64, elapsed: TimeInterval, floor: Int, ceiling: Int) -> Int {
    guard transferred >= UInt64(requested), elapsed > 0, elapsed.isFinite else { return requested }
    let bytesPerSecond = Double(transferred) / elapsed
    let target = bytesPerSecond * targetDownloadRequestSeconds
    let floor = min(floor, ceiling)
    guard target.isFinite else { return ceiling }
    return min(max(Int(min(target, Double(ceiling))), floor), ceiling)
}

/// Runs `concurrency` parallel upload workers against /__up for `duration`.
func runUploadPhase(
    client: CloudflareClient,
    config: SpeedTestConfig,
    lossWatch: LossWatch = .default,
    onTransfersFinished: @escaping @Sendable () -> Void = {},
    onTick: @escaping @Sendable (Double, UInt64) -> Void
) async -> PhaseOutcome {
    // One zero-filled buffer shared by every request; each body is a
    // prefix of it, which shares the storage rather than copying. It's
    // allocated at the ceiling, but calloc'd pages that are only read stay
    // the shared zero page, so a slow link never pays for the full size.
    let floor = config.uploadBytesPerRequest
    let ceiling = max(floor, SpeedTestConfig.maxUploadBytesPerRequest)
    let buffer = Data(count: ceiling)
    let budget = config.maxBytesPerPhase.map { ByteBudget(limit: $0, workers: config.concurrency) }
    return await measureThroughput(
        concurrency: config.concurrency,
        duration: config.uploadDuration,
        sampleInterval: config.sampleInterval,
        endsWithWorkers: budget != nil,
        onWorkersFinished: onTransfersFinished,
        lossWatch: lossWatch,
        onTick: onTick
    ) { counter in
        var requestBytes = floor
        while !Task.isCancelled {
            if let budget {
                requestBytes = budget.take(requestBytes)
                if requestBytes == 0 { return }
            }
            var upload = URLRequest(url: client.upURL())
            upload.httpMethod = "POST"
            upload.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            let request = upload
            let body = buffer.prefix(requestBytes)
            let started = ContinuousClock.now
            let delegate = TransferDelegate(direction: .upload(bodyLength: UInt64(body.count)), counter: counter)
            do {
                let outcome = try await client.perform(delegate) { $0.uploadTask(with: request, from: body) }
                if outcome.response?.isSuccess == true {
                    requestBytes = nextUploadRequestSize(
                        requested: requestBytes,
                        sent: outcome.bytesSent,
                        elapsed: (ContinuousClock.now - started).timeInterval,
                        floor: floor,
                        ceiling: ceiling
                    )
                }
                if let status = outcome.rejectedStatus {
                    // The server refused the body, so what we sent wasn't
                    // throughput. Take it back out of the total.
                    counter.subtract(outcome.bytesSentByTick)
                    counter.recordRejection(status: status)
                    try? await Task.sleep(for: .milliseconds(100))
                } else if outcome.response == nil {
                    counter.recordError()
                    try? await Task.sleep(for: .milliseconds(100))
                }
            } catch {
                // Cut short by the phase deadline: those bytes really went out
                // over the link, so they stay counted.
                if Task.isCancelled { break }
                counter.recordTransportError(error)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}

/// The next sampling tick, as seconds since the phase began.
///
/// Normally one `interval` after `previous`. After a late wakeup (the
/// process was descheduled, the pool was saturated) it skips straight to the
/// first tick still in the future: firing every overdue tick back-to-back
/// would produce samples over a near-zero Δt that read as absurdly high or
/// as 0. Never past `end`.
func nextTickOffset(after previous: TimeInterval, now: TimeInterval, interval: TimeInterval, end: TimeInterval) -> TimeInterval {
    var next = previous + interval
    if next <= now {
        let skipped = ((now - previous) / interval).rounded(.down)
        next = previous + (skipped + 1) * interval
    }
    return min(next, end)
}

/// Shared phase driver: starts `concurrency` copies of `worker`, samples the
/// shared byte counter on a fixed schedule for `duration`, then cancels every
/// worker — tearing in-flight transfers down mid-stream so the phase ends when
/// its duration does, not when the slowest request finishes. With
/// `endsWithWorkers`, it ends sooner if every worker returns by itself, which
/// they do once their byte budget is spent; `onWorkersFinished` is called at
/// that moment, ahead of the tick that ends the phase.
///
/// Ticks are scheduled against absolute deadlines on a monotonic clock
/// (`sleep(until:)`), so scheduling jitter never accumulates into drift, and
/// each tick's Mbps is computed from the *measured* time since the previous
/// snapshot rather than the nominal interval.
func measureThroughput(
    concurrency: Int,
    duration: TimeInterval,
    sampleInterval: TimeInterval,
    endsWithWorkers: Bool = false,
    onWorkersFinished: @escaping @Sendable () -> Void = {},
    lossWatch: LossWatch,
    onTick: @escaping @Sendable (Double, UInt64) -> Void,
    worker: @escaping @Sendable (ByteCounter) async -> Void
) async -> PhaseOutcome {
    let counter = ByteCounter()
    let clock = ContinuousClock()
    var samples: [ThroughputSample] = []
    var measuredSeconds: TimeInterval = 0
    var failure: TestFailure?
    var reachedByteLimit = false
    counter.expectWorkers(concurrency)

    await withTaskGroup(of: Void.self) { group in
        // Before the workers, so none can finish ahead of it.
        let start = clock.now
        for _ in 0..<concurrency {
            group.addTask {
                await worker(counter)
                if counter.workerFinished(), endsWithWorkers { onWorkersFinished() }
            }
        }

        var tick: TimeInterval = 0
        var lastOffset: TimeInterval = 0
        var lastBytes: UInt64 = 0
        var lastProgress = start

        while lastOffset < duration {
            tick = nextTickOffset(after: tick, now: (clock.now - start).timeInterval, interval: sampleInterval, end: duration)
            do {
                try await clock.sleep(until: start + .seconds(tick), tolerance: .milliseconds(5))
            } catch {
                break // cancelled
            }
            var now = clock.now
            // End the last sample when the last transfer did: the rest of
            // the tick was idle and would drag the rate down.
            if endsWithWorkers, let finished = counter.workersFinishedAt, finished <= now, !Task.isCancelled {
                now = finished
                reachedByteLimit = true
            }
            let offset = (now - start).timeInterval
            let elapsed = offset - lastOffset
            guard elapsed > 0 else {
                if reachedByteLimit { break }
                continue
            }
            let bytes = counter.closeTick()
            let delta = bytes >= lastBytes ? bytes - lastBytes : 0
            let mbps = (Double(delta) * 8.0) / elapsed / 1_000_000.0
            samples.append(ThroughputSample(start: lastOffset, end: offset, mbps: mbps))
            lastBytes = bytes
            lastOffset = offset
            onTick(mbps, bytes)
            if reachedByteLimit {
                // Dropped requests use up the budget too. If the last thing
                // that happened was a drop, the link died; the test didn't
                // complete.
                if let error = counter.lastTransportError, error.at > counter.lastResponseAt ?? start {
                    failure = error.failure == .dataNotAllowed ? .dataNotAllowed : .interrupted
                }
                break
            }
            if delta > 0 { lastProgress = now }
            failure = lossWatch.failure(counter: counter, movedBytes: delta > 0, lastProgress: lastProgress, now: now)
            if failure != nil { break }
        }
        measuredSeconds = lastOffset
        group.cancelAll()
    }

    // The live samples can include bytes of uploads refused later. Rebuild
    // each from what its tick holds now that those have been taken back.
    for (i, bytes) in counter.closedTicks.enumerated() where samples.indices.contains(i) {
        samples[i].mbps = Double(bytes) * 8.0 / (samples[i].end - samples[i].start) / 1_000_000.0
    }

    let total = counter.snapshot().total
    if reachedByteLimit { samples = mergingShortLastSample(samples, interval: sampleInterval) }
    var summary = summarize(
        totalBytes: total,
        samples: samples,
        duration: measuredSeconds > 0 ? measuredSeconds : duration
    )
    if reachedByteLimit, measuredSeconds > 0 {
        // Every byte was delivered in `measuredSeconds`, so that average is
        // exact. The steady-state one isn't here: an upload's bytes count as
        // they are buffered, and in a phase this short most of them can fall
        // in the ramp-up window, leaving close to 0 after it.
        summary.meanMbps = Double(total) * 8.0 / measuredSeconds / 1_000_000.0
        // On a fast link the only sample past the ramp-up can be the tail,
        // with the last few requests trickling in. The headline download
        // speed can't be below what the whole phase averaged.
        summary.p90Mbps = max(summary.p90Mbps, summary.meanMbps)
    }

    summary.refusedBytes = counter.refusedBytes

    return PhaseOutcome(
        summary: summary,
        lastRejectedStatus: counter.lastRejectedStatus,
        failure: failure,
        acceptedRequests: counter.acceptedRequests,
        reachedByteLimit: reachedByteLimit,
        endedInFailure: counter.lastRequestFailed
    )
}

/// Folds a last sample shorter than half a tick into the one before it. A
/// phase that ends on its byte limit can stop a moment after a tick, and a
/// few bytes over almost no time read as an absurd rate.
func mergingShortLastSample(_ samples: [ThroughputSample], interval: TimeInterval) -> [ThroughputSample] {
    guard samples.count > 1, let last = samples.last, last.end - last.start < interval / 2 else { return samples }
    var merged = Array(samples.dropLast())
    let previous = merged.removeLast()
    let megabits = previous.mbps * (previous.end - previous.start) + last.mbps * (last.end - last.start)
    merged.append(ThroughputSample(start: previous.start, end: last.end, mbps: megabits / (last.end - previous.start)))
    return merged
}

/// Length of the ramp-up window dropped from the summary: the first 20% of
/// the phase, at least 1 s (TCP slow start doesn't care how long the phase
/// is), but never more than half, so a very short phase keeps some samples.
func rampUpSeconds(forDuration duration: TimeInterval) -> TimeInterval {
    min(max(0.2 * duration, 1), 0.5 * duration)
}

/// Mirrors cloudflare-speed-cli: drop the ramp-up samples before computing
/// percentiles, so TCP slow start doesn't drag the reported throughput down.
/// The window is measured in time from each sample's own timestamps, not in
/// sample counts, so it holds whatever the tick rate or late wakeups did.
func summarize(totalBytes: UInt64, samples allSamples: [ThroughputSample], duration: Double) -> ThroughputSummary {
    let fallbackMbps = duration > 0 ? (Double(totalBytes) * 8.0) / duration / 1_000_000.0 : 0

    // A millisecond of slack so a tick that lands a hair before the boundary
    // isn't thrown out as ramp-up.
    let rampEnd = rampUpSeconds(forDuration: duration) - 0.001
    let steady = allSamples.filter { $0.start >= rampEnd }
    let values = steady.isEmpty ? [fallbackMbps] : steady.map(\.mbps)

    let sorted = values.sorted()
    func percentile(_ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * p)))
        return sorted[idx]
    }
    // Weighted by each sample's length, so it equals steady bits ÷ steady
    // time even when a late wakeup made one sample longer than the rest.
    let steadySeconds = steady.reduce(0) { $0 + ($1.end - $1.start) }
    let mean = steadySeconds > 0
        ? steady.reduce(0) { $0 + $1.mbps * ($1.end - $1.start) } / steadySeconds
        : fallbackMbps

    return ThroughputSummary(
        bytes: totalBytes,
        durationSeconds: duration,
        meanMbps: mean,
        medianMbps: percentile(0.5),
        p25Mbps: percentile(0.25),
        p75Mbps: percentile(0.75),
        p90Mbps: percentile(0.90)
    )
}
