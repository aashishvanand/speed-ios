import Foundation
import Observation

/// Orchestrates a full Cloudflare speed test run: idle latency, download
/// (with loaded latency), upload (with loaded latency), and optionally both at
/// once (loaded latency only).
///
/// `@Observable` rather than `ObservableObject`: live ticks land at 5 Hz, and
/// Observation invalidates only the views that actually read the property that
/// changed, instead of the whole screen on every `@Published` write.
@MainActor
@Observable
public final class SpeedTestRunner {
    public private(set) var phase: TestPhase = .idle
    public private(set) var meta = NetworkMeta()
    public private(set) var downloadMbps: Double = 0
    public private(set) var uploadMbps: Double = 0
    public private(set) var latencyMs: Double = 0
    public private(set) var result: TestResult?
    /// How the current run, or the one whose result is showing, uses the link.
    public private(set) var mode: TestMode = .full
    /// Whether the current run, or the one whose result is showing, has the
    /// phase that tests both directions at once.
    public private(set) var includesBothDirections = false
    /// Whether that run also compares IPv4 and IPv6.
    public private(set) var comparesIPVersions = false
    /// True when `.finished` was reached by cancelling a newer run, so
    /// `result` is the earlier one shown again rather than a new measurement
    /// to save or announce.
    public private(set) var isShowingPreviousResult = false

    /// Instantaneous Mbps samples (one per `sampleInterval` tick) for the
    /// currently running or most recently completed phase — used to draw the
    /// live throughput graph behind the hero number. Bounded by
    /// duration / sampleInterval (40 at the defaults).
    public private(set) var downloadSamples: [Double] = []
    public private(set) var uploadSamples: [Double] = []
    /// Loaded-latency probes (ms) recorded during each transfer phase, for
    /// overlaying on the live throughput graph. Bounded at `maxLatencySamples`.
    public private(set) var downloadLatencySamples: [Double] = []
    public private(set) var uploadLatencySamples: [Double] = []
    public private(set) var bothDirectionsLatencySamples: [Double] = []
    private static let maxLatencySamples = 120

    public var isRunning: Bool {
        switch phase {
        case .idle, .finished, .failed: return false
        default: return true
        }
    }

    private let config: SpeedTestConfig
    private let timing: Timing
    private let makeClient: @MainActor (SpeedTestConfig) -> CloudflareClient
    /// Where phases read the OS's network status. `nil` watches the real
    /// path for the length of each run; tests pass their own.
    private let networkStatus: (@Sendable () -> NetworkStatus?)?
    /// Tests pass their own, because it doesn't go through a stubbed session.
    private let measureIPVersions: @Sendable (URL) async -> IPVersionComparison

    /// Engine timings that tests shrink. Production always uses `.default`.
    struct Timing: Sendable {
        /// Hard ceiling on the idle-latency batch, whatever the mix of
        /// successes and failures.
        var idleLatencyBudget: Duration = .seconds(15)
        /// How long a finished run waits for metadata still in flight before
        /// publishing without it. Metadata has had the whole test to arrive,
        /// so this only matters when something is stalled.
        var metadataGrace: Duration = .seconds(2)
        /// How long a phase waits without a byte, after a failed request,
        /// before calling the connection lost (see `LossWatch`).
        var stallSeconds: TimeInterval = LossWatch.default.stallSeconds

        static let `default` = Timing()
    }

    // Everything belonging to the current run, cancelled together. Every run
    // gets an ID, and every state write checks it (and cancellation) first,
    // so a superseded or cancelled run can never write over a newer one or
    // drag the phase back to "running" after a cancel.
    @ObservationIgnored private var currentRunID = 0
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var metadataTask: Task<Void, Never>?
    @ObservationIgnored private var locationsTask: Task<Void, Never>?
    @ObservationIgnored private var eventTask: Task<Void, Never>?

    /// Metadata from /cdn-cgi/trace + /meta, and from the first download's
    /// response headers. Kept apart and recombined in a fixed precedence so
    /// the result doesn't depend on which request happened to land first.
    @ObservationIgnored private var fetchedMeta = NetworkMeta()
    @ObservationIgnored private var headerMeta = NetworkMeta()
    @ObservationIgnored private var locations: [ColoLocation] = []

    /// What the screen showed for the last finished run, to go back to if the
    /// run that replaced it is cancelled.
    private struct FinishedRun {
        var result: TestResult
        var downloadMbps: Double
        var uploadMbps: Double
        var latencyMs: Double
        var downloadSamples: [Double]
        var uploadSamples: [Double]
        var downloadLatencySamples: [Double]
        var uploadLatencySamples: [Double]
    }
    @ObservationIgnored private var lastFinishedRun: FinishedRun?

    /// /locations is a static list of every colo; fetch it once per process.
    private static var cachedLocations: [ColoLocation]?

    public convenience init(config: SpeedTestConfig = .default) {
        self.init(config: config, timing: .default, protocolClasses: nil, networkStatus: nil)
    }

    /// Test hook: shorter timings, a session routed through stub protocols,
    /// and a fake network status (none by default, so tests don't depend on
    /// the machine's real network).
    init(config: SpeedTestConfig, timing: Timing, protocolClasses: [AnyClass]?, networkStatus: (@Sendable () -> NetworkStatus?)? = { nil }, measureIPVersions: @escaping @Sendable (URL) async -> IPVersionComparison = { await IPVersionComparison.measure(baseURL: $0) }) {
        self.config = config.sanitized()
        self.timing = timing
        self.networkStatus = networkStatus
        self.measureIPVersions = measureIPVersions
        self.makeClient = { config in
            CloudflareClient(baseURL: config.baseURL, concurrency: config.concurrency, protocolClasses: protocolClasses)
        }
    }

    /// - Parameters:
    ///   - bothDirections: Adds a phase that downloads and uploads at once.
    ///     Ignored for modes that don't allow it.
    ///   - comparingIPVersions: Also measures unloaded latency over IPv4 and
    ///     over IPv6.
    public func start(mode: TestMode = .full, bothDirections: Bool = false, comparingIPVersions: Bool = false) {
        if phase == .finished, let result {
            lastFinishedRun = FinishedRun(
                result: result,
                downloadMbps: downloadMbps,
                uploadMbps: uploadMbps,
                latencyMs: latencyMs,
                downloadSamples: downloadSamples,
                uploadSamples: uploadSamples,
                downloadLatencySamples: downloadLatencySamples,
                uploadLatencySamples: uploadLatencySamples
            )
        }
        stopTasks()
        result = nil
        self.mode = mode
        includesBothDirections = bothDirections && mode.allowsBothDirections
        comparesIPVersions = comparingIPVersions
        isShowingPreviousResult = false
        meta = NetworkMeta()
        fetchedMeta = NetworkMeta()
        headerMeta = NetworkMeta()
        downloadMbps = 0
        uploadMbps = 0
        latencyMs = 0
        downloadSamples = []
        uploadSamples = []
        downloadLatencySamples = []
        uploadLatencySamples = []
        bothDirectionsLatencySamples = []
        // Flip to running synchronously, so the UI reflects the tap at once
        // and a second tap sees a run in progress.
        phase = .connecting
        let id = currentRunID
        let bothDirections = includesBothDirections
        runTask = Task { await run(id: id, mode: mode, bothDirections: bothDirections, comparingIPVersions: comparingIPVersions) }
    }

    /// Stops the current run immediately and shows the last finished run
    /// again, or returns to `.idle` if there isn't one.
    public func cancel() {
        stopTasks()
        guard isRunning else { return }
        guard let last = lastFinishedRun else {
            phase = .idle
            return
        }
        result = last.result
        mode = last.result.mode
        includesBothDirections = last.result.bothDirections != nil
        comparesIPVersions = last.result.ipVersions != nil
        meta = last.result.meta
        downloadMbps = last.downloadMbps
        uploadMbps = last.uploadMbps
        latencyMs = last.latencyMs
        downloadSamples = last.downloadSamples
        uploadSamples = last.uploadSamples
        downloadLatencySamples = last.downloadLatencySamples
        uploadLatencySamples = last.uploadLatencySamples
        isShowingPreviousResult = true
        phase = .finished
    }

    /// Ends the current run's work and makes its ID stale.
    private func stopTasks() {
        currentRunID += 1
        runTask?.cancel()
        metadataTask?.cancel()
        locationsTask?.cancel()
        eventTask?.cancel()
        runTask = nil
        metadataTask = nil
        locationsTask = nil
        eventTask = nil
    }

    #if DEBUG
    /// Screenshot hook: puts the runner into a given state without any
    /// network traffic, so App Store screenshots show representative numbers
    /// and no real IP address. Compiled out of release builds.
    public func showDemoState(phase: TestPhase, result: TestResult?, downloadSamples: [Double], uploadSamples: [Double], latencyMs: Double, downloadLatencySamples: [Double] = [], uploadLatencySamples: [Double] = [], bothDirectionsLatencySamples: [Double] = []) {
        stopTasks()
        self.result = result
        self.mode = result?.mode ?? .full
        self.includesBothDirections = phase == .bothDirections || result?.bothDirections != nil
        self.comparesIPVersions = result?.ipVersions != nil
        self.isShowingPreviousResult = false
        self.meta = result?.meta ?? NetworkMeta()
        self.downloadSamples = downloadSamples
        self.uploadSamples = uploadSamples
        self.downloadLatencySamples = downloadLatencySamples
        self.uploadLatencySamples = uploadLatencySamples
        self.bothDirectionsLatencySamples = bothDirectionsLatencySamples
        self.downloadMbps = downloadSamples.last ?? 0
        self.uploadMbps = uploadSamples.last ?? 0
        self.latencyMs = latencyMs
        self.phase = phase
    }
    #endif

    /// True while `id` is still the run the UI is showing.
    private func isCurrent(_ id: Int) -> Bool {
        id == currentRunID && !Task.isCancelled
    }

    // MARK: - Run

    private enum Event: Sendable {
        case latency(Double)
        case downloadLatency(Double)
        case uploadLatency(Double)
        case bothDirectionsLatency(Double)
        /// Both phases' final speeds, to show in place of their last ticks.
        case measuredSpeeds(download: Double, upload: Double)
        case download(Double)
        case upload(Double)
        case headerMeta(NetworkMeta)
    }

    private func run(id: Int, mode: TestMode, bothDirections: Bool, comparingIPVersions: Bool) async {
        // Cancelled before it even started: touch nothing.
        guard isCurrent(id) else { return }
        let config = config.applying(mode)
        let client = makeClient(config)
        defer { client.invalidate() }
        let lossWatch: LossWatch
        if let networkStatus {
            lossWatch = LossWatch(networkStatus: networkStatus, stallSeconds: timing.stallSeconds)
        } else {
            let path = PathSnapshot()
            lossWatch = LossWatch(networkStatus: { path.status }, stallSeconds: timing.stallSeconds)
        }

        // Engine callbacks fire off the main actor. Funnel them through one
        // FIFO stream drained by one main-actor task, so ticks apply in the
        // order they were produced (a Task per tick can reorder under load).
        let (events, sink) = AsyncStream.makeStream(of: Event.self, bufferingPolicy: .unbounded)
        eventTask = Task { [weak self] in
            for await event in events {
                guard let self, self.isCurrent(id) else { return }
                self.apply(event)
            }
        }
        defer { sink.finish() }

        // Metadata is decoration — colo name, ISP, map pin. Load it alongside
        // the test instead of in front of it, and never fail a run over it.
        let metadataTask = Task { [weak self] () -> Void in await self?.loadMetadata(client, runID: id) }
        self.metadataTask = metadataTask
        defer { metadataTask.cancel() }

        phase = .latency
        let idleProbe = await runLatencyProbes(client: client, count: config.idleLatencyProbeCount, budget: timing.idleLatencyBudget) { ms in
            sink.yield(.latency(ms))
        }
        guard isCurrent(id) else { return }

        // Not one probe returned, so there is nothing to measure. The probe's
        // own error says why — offline, blocked, rejected, or timing out —
        // which is both more specific and more current than any pre-flight
        // check.
        guard let idleLatency = idleProbe.summary else {
            phase = .failed(idleProbe.failure ?? .unreachable)
            return
        }

        // While the link is still idle. Never fails the run: a network with
        // only one version is a normal one.
        var ipVersions: IPVersionComparison?
        if comparingIPVersions {
            ipVersions = await measureIPVersions(config.baseURL)
            guard isCurrent(id) else { return }
        }

        // The colo list is the largest metadata body (tens of KB), so it
        // waits until the idle probes are done rather than sharing the link
        // with them. It only feeds the map, which appears with the result.
        let locationsTask = Task { [weak self] () -> Void in await self?.loadLocations(client, runID: id) }
        self.locationsTask = locationsTask
        defer { locationsTask.cancel() }

        phase = .download
        let downloadProbes = Task {
            await runLoadedLatencyProbes(client: client, duration: config.downloadDuration) { ms in
                sink.yield(.downloadLatency(ms))
            }
        }
        defer { downloadProbes.cancel() }
        async let downloadResult = runDownloadPhase(
            client: client,
            config: config,
            onMeta: { meta in sink.yield(.headerMeta(meta)) },
            lossWatch: lossWatch,
            // The link is idle from here, so later probes wouldn't be loaded ones.
            onTransfersFinished: { downloadProbes.cancel() }
        ) { mbps, _ in
            sink.yield(.download(mbps))
        }
        // Checked before waiting for the loaded probes: a phase that lost
        // its connection stops early, and the probes would otherwise run on
        // to the end of the phase. (The `defer` cancels them.)
        let download = await downloadResult
        guard isCurrent(id) else { return }

        // Latency worked a moment ago, so a phase that moved no bytes at all
        // means the link died in between — or every request was refused.
        // Reporting 0 Mbps as a measurement would look like a real (terrible)
        // result rather than a failure.
        if let failure = Self.failure(for: download) {
            phase = .failed(failure)
            return
        }
        let dlLatency = await summary(of: downloadProbes)
        guard isCurrent(id) else { return }

        phase = .upload
        let uploadProbes = Task {
            await runLoadedLatencyProbes(client: client, duration: config.uploadDuration) { ms in
                sink.yield(.uploadLatency(ms))
            }
        }
        defer { uploadProbes.cancel() }
        async let uploadResult = runUploadPhase(
            client: client,
            config: config,
            lossWatch: lossWatch,
            onTransfersFinished: { uploadProbes.cancel() }
        ) { mbps, _ in
            sink.yield(.upload(mbps))
        }
        let upload = await uploadResult
        guard isCurrent(id) else { return }

        if let failure = Self.failure(for: upload) {
            phase = .failed(failure)
            return
        }
        let ulLatency = await summary(of: uploadProbes)
        guard isCurrent(id) else { return }

        var bothDirectionsResult: BothDirectionsResult?
        if bothDirections {
            // Through the stream, so it lands after any tick still queued.
            sink.yield(.measuredSpeeds(download: download.summary.p90Mbps, upload: upload.summary.meanMbps))
            phase = .bothDirections
            bothDirectionsResult = await runBothDirectionsPhase(client: client, config: config, lossWatch: lossWatch) { ms in
                sink.yield(.bothDirectionsLatency(ms))
            }
            guard isCurrent(id) else { return }
        }

        // Publish with whatever metadata has landed. Anything still in flight
        // gets a short, real grace period, then is cancelled. (Awaiting a
        // task's value isn't itself cancellable, so the deadline cancels the
        // metadata task rather than the wait.)
        let grace = timing.metadataGrace
        let graceTimer = Task {
            try? await Task.sleep(for: grace)
            metadataTask.cancel()
            locationsTask.cancel()
        }
        await metadataTask.value
        await locationsTask.value
        graceTimer.cancel()
        // Drain any ticks still queued so none lands after the final values.
        sink.finish()
        await eventTask?.value
        guard isCurrent(id) else { return }

        result = TestResult(
            mode: mode,
            meta: meta,
            idleLatency: idleLatency,
            download: download.summary,
            downloadLoadedLatency: dlLatency,
            upload: upload.summary,
            uploadLoadedLatency: ulLatency,
            bothDirections: bothDirectionsResult,
            ipVersions: ipVersions
        )
        latencyMs = idleLatency.avgMs
        phase = .finished
    }

    /// Why a throughput phase can't stand as a measurement, or nil if it can.
    private static func failure(for outcome: PhaseOutcome) -> TestFailure? {
        outcome.measurementFailure
    }

    private func apply(_ event: Event) {
        switch event {
        case .latency(let ms):
            latencyMs = ms
        case .downloadLatency(let ms):
            latencyMs = ms
            if downloadLatencySamples.count >= Self.maxLatencySamples { downloadLatencySamples.removeFirst() }
            downloadLatencySamples.append(ms)
        case .uploadLatency(let ms):
            latencyMs = ms
            if uploadLatencySamples.count >= Self.maxLatencySamples { uploadLatencySamples.removeFirst() }
            uploadLatencySamples.append(ms)
        case .bothDirectionsLatency(let ms):
            latencyMs = ms
            if bothDirectionsLatencySamples.count >= Self.maxLatencySamples { bothDirectionsLatencySamples.removeFirst() }
            bothDirectionsLatencySamples.append(ms)
        case .measuredSpeeds(let download, let upload):
            downloadMbps = download
            uploadMbps = upload
        case .download(let mbps):
            downloadMbps = mbps
            downloadSamples.append(mbps)
        case .upload(let mbps):
            uploadMbps = mbps
            uploadSamples.append(mbps)
        case .headerMeta(let header):
            headerMeta = header
            recomputeMeta()
        }
    }

    // MARK: - Metadata

    private func loadMetadata(_ client: CloudflareClient, runID: Int) async {
        async let trace = client.fetchTrace()
        async let info = client.fetchMetaInfo()
        var fetched = await trace
        fetched.merge(await info)

        guard isCurrent(runID) else { return }
        self.fetchedMeta = fetched
        recomputeMeta()
    }

    private func loadLocations(_ client: CloudflareClient, runID: Int) async {
        #if os(tvOS)
        // tvOS shows no map, so the colo coordinate list is dead weight.
        return
        #else
        let locations = await Self.locations(using: client)
        guard isCurrent(runID) else { return }
        self.locations = locations
        recomputeMeta()
        #endif
    }

    private static func locations(using client: CloudflareClient) async -> [ColoLocation] {
        if let cachedLocations { return cachedLocations }
        let fetched = await client.fetchLocations()
        // Only cache a real answer; an empty list means the fetch failed.
        if !fetched.isEmpty { cachedLocations = fetched }
        return fetched
    }

    /// Fixed precedence: trace, then /meta, then response headers, then the
    /// /locations lookup to fill in coordinates and city for the colo.
    private func recomputeMeta() {
        var combined = fetchedMeta
        combined.merge(headerMeta)
        if let colo = combined.colo, let match = locations.first(where: { $0.iata == colo }) {
            combined.merge(NetworkMeta(city: match.city, country: match.cca2, latitude: match.lat, longitude: match.lon))
        }
        meta = combined
    }
}
