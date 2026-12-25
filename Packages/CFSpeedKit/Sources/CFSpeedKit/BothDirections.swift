import Foundation

/// What the optional last phase measured, with downloads and uploads running
/// at the same time: how a home link behaves when, say, a backup uploads
/// during a video call.
public struct BothDirectionsResult: Sendable, Equatable {
    /// Every byte the phase moved, both ways, ramp-up and refused uploads
    /// included.
    public var bytes: UInt64
    /// `nil` when no probe came back, or when either direction didn't carry
    /// traffic, so the link was never busy both ways.
    public var loadedLatency: LatencySummary?

    public init(bytes: UInt64, loadedLatency: LatencySummary?) {
        self.bytes = bytes
        self.loadedLatency = loadedLatency
    }
}

extension SpeedTestConfig {
    /// This config for one direction of the phase that runs both at once. The
    /// directions split the usual workers, so together they open no more
    /// connections than any other phase and probes don't queue behind them.
    /// A single-connection run gets one each way.
    var forEachOfBothDirections: SpeedTestConfig {
        var copy = self
        copy.concurrency = max(concurrency / 2, 1)
        copy.downloadDuration = bothDirectionsDuration
        copy.uploadDuration = bothDirectionsDuration
        return copy
    }
}

extension PhaseOutcome {
    /// Whether this direction kept the link busy to the end. One that was
    /// failing when the phase ended didn't: probes since it stopped saw only
    /// the other direction, or none. An error it recovered from is fine. Too little data to report a
    /// speed still counts: that is a slow uplink draining a full send buffer.
    var loadedTheLink: Bool {
        !endedInFailure && (measurementFailure == nil || measurementFailure == .tooLittleData)
    }
}

/// Runs downloads and uploads together, probing latency throughout.
///
/// Never fails the run: by now both speeds are measured, and losing them
/// because an extra phase was refused or cut off would be worse than leaving
/// its latency out.
func runBothDirectionsPhase(
    client: CloudflareClient,
    config: SpeedTestConfig,
    lossWatch: LossWatch,
    onLatency: @escaping @Sendable (Double) -> Void
) async -> BothDirectionsResult {
    let config = config.forEachOfBothDirections
    let probes = Task {
        await runLoadedLatencyProbes(client: client, duration: config.downloadDuration, onSample: onLatency)
    }
    defer { probes.cancel() }
    // Once either direction is done, the link is no longer busy both ways.
    async let downloadResult = runDownloadPhase(
        client: client,
        config: config,
        onMeta: { _ in },
        lossWatch: lossWatch,
        onTransfersFinished: { probes.cancel() }
    ) { _, _ in }
    async let uploadResult = runUploadPhase(
        client: client,
        config: config,
        lossWatch: lossWatch,
        onTransfersFinished: { probes.cancel() }
    ) { _, _ in }
    let (download, upload) = await (downloadResult, uploadResult)

    let bytes = download.summary.bytes &+ upload.summary.bytes &+ upload.summary.refusedBytes
    guard download.loadedTheLink, upload.loadedTheLink else {
        return BothDirectionsResult(bytes: bytes, loadedLatency: nil)
    }
    return BothDirectionsResult(bytes: bytes, loadedLatency: await summary(of: probes))
}

/// Waits for `probes`, cancelling them if the caller is cancelled meanwhile:
/// they're a separate task, so that doesn't happen by itself.
func summary(of probes: Task<LatencySummary?, Never>) async -> LatencySummary? {
    await withTaskCancellationHandler {
        await probes.value
    } onCancel: {
        probes.cancel()
    }
}
