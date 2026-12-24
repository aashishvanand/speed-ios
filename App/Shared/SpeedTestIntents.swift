#if !os(tvOS)
import Foundation
import AppIntents
import SwiftData
import CFSpeedKit

/// Value returned to Shortcuts and Siri by `RunSpeedTestIntent` and
/// `GetLastResultIntent`.
struct SpeedTestMeasurement: AppEntity, Sendable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Speed Test Result")
    static let defaultQuery = SpeedTestMeasurementQuery()

    var id: String

    @Property(title: "Download (Mbps)")
    var downloadMbps: Double

    @Property(title: "Upload (Mbps)")
    var uploadMbps: Double

    @Property(title: "Latency (ms)")
    var latencyMs: Double

    @Property(title: "Jitter (ms)")
    var jitterMs: Double?

    @Property(title: "Connection")
    var connection: String

    @Property(title: "Test Type")
    var testType: String

    @Property(title: "Date")
    var date: Date

    var displayRepresentation: DisplayRepresentation {
        let summary = "↓ \(SpeedFormat.text(downloadMbps)) · ↑ \(SpeedFormat.text(uploadMbps)) · \(SpeedFormat.milliseconds(latencyMs))"
        return DisplayRepresentation(title: "\(summary)")
    }

    init(
        id: String,
        downloadMbps: Double,
        uploadMbps: Double,
        latencyMs: Double,
        jitterMs: Double?,
        connection: String,
        testType: String,
        date: Date
    ) {
        self.id = id
        self.downloadMbps = downloadMbps
        self.uploadMbps = uploadMbps
        self.latencyMs = latencyMs
        self.jitterMs = jitterMs
        self.connection = connection
        self.testType = testType
        self.date = date
    }

    init(result: TestResult, connectionType: ConnectionType) {
        self.init(
            id: String(result.date.timeIntervalSince1970),
            downloadMbps: result.downloadMbps,
            uploadMbps: result.uploadMbps,
            latencyMs: result.idleLatency.medianMs,
            jitterMs: result.idleLatency.jitterMs,
            connection: connectionType.displayName,
            testType: result.mode.displayName,
            date: result.date
        )
    }

    init(entry: TestHistoryEntry) {
        self.init(
            id: String(entry.date.timeIntervalSince1970),
            downloadMbps: entry.downloadMbps,
            uploadMbps: entry.uploadMbps,
            latencyMs: entry.pingMs,
            jitterMs: entry.jitterMs,
            connection: entry.connectionType.displayName,
            testType: entry.testMode.displayName,
            date: entry.date
        )
    }
}

struct SpeedTestMeasurementQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [SpeedTestMeasurement] {
        // Every kept entry, not just the suggested ones: a shortcut can hold
        // on to an older result. History is capped, so this stays small.
        let entries = try HistoryStore.container.mainContext.fetch(FetchDescriptor<TestHistoryEntry>())
        let wanted = Set(identifiers)
        return entries.map(SpeedTestMeasurement.init(entry:)).filter { wanted.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [SpeedTestMeasurement] {
        var descriptor = FetchDescriptor<TestHistoryEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        descriptor.fetchLimit = 10
        let entries = (try? HistoryStore.container.mainContext.fetch(descriptor)) ?? []
        return entries.map(SpeedTestMeasurement.init(entry:))
    }
}

/// Named errors surfaced to Shortcuts and Siri using the same failure titles
/// and messages shown inside the app.
enum SpeedTestIntentError: Error, CustomLocalizedStringResourceConvertible {
    case failure(TestFailure)
    case privacyNoticeUnread
    case meteredNetwork
    case noHistory
    case cancelled

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .failure(let failure):
            return "\(failure.title). \(failure.message)"
        case .privacyNoticeUnread:
            return "Open Edge Speed and run a test once first. A test shares your IP address with Cloudflare, and the app explains that before the first one."
        case .meteredNetwork:
            return "Metered network. Turn on Allow on Cellular to run a speed test on this connection."
        case .noHistory:
            return "No saved speed test results yet."
        case .cancelled:
            return "Speed test cancelled."
        }
    }
}

/// Runs a speed test, saves the result to History, and returns the key metrics
/// for Shortcuts and Siri.
struct RunSpeedTestIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Speed Test"
    static let description = IntentDescription("Runs an Edge Speed test and saves the result to History.")

    @Parameter(title: "Allow on Cellular", description: "Allow running on cellular, hotspot, or Low Data Mode connections.", default: false)
    var allowOnCellular: Bool

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<SpeedTestMeasurement> & ProvidesDialog {
        // The privacy notice comes before the first test however it starts.
        // Same key as `SpeedTestView.acknowledgedPrivacy`.
        guard UserDefaults.standard.bool(forKey: "acknowledgedSpeedTestPrivacy") else {
            throw SpeedTestIntentError.privacyNoticeUnread
        }

        let connectivity = ConnectivityMonitor()
        // Wait briefly for NWPathMonitor's initial update so the metered/offline
        // flags are real instead of placeholders.
        var waited = 0
        while !connectivity.hasResolvedPath && waited < 20 {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(50))
            waited += 1
        }

        if connectivity.hasResolvedPath && !connectivity.isOnline {
            throw SpeedTestIntentError.failure(.offline)
        }
        // Also refuses while the path is still unknown: better no test than
        // a surprise gigabyte on cellular.
        if !allowOnCellular && !connectivity.allowsAutomaticTest {
            throw SpeedTestIntentError.meteredNetwork
        }

        let runner = SpeedTestRunner()
        runner.start()

        do {
            try await withTaskCancellationHandler {
                while runner.isRunning {
                    try Task.checkCancellation()
                    try await Task.sleep(for: .milliseconds(100))
                }
            } onCancel: {
                Task { @MainActor in
                    runner.cancel()
                }
            }
        } catch is CancellationError {
            runner.cancel()
            throw SpeedTestIntentError.cancelled
        }

        switch runner.phase {
        case .finished:
            guard let result = runner.result else {
                throw SpeedTestIntentError.failure(.interrupted)
            }
            let entry = TestHistoryEntry(result: result, connectionType: connectivity.connectionType)
            HistoryStore.record(entry, in: HistoryStore.container.mainContext)
            let measurement = SpeedTestMeasurement(result: result, connectionType: connectivity.connectionType)
            let dialog = IntentDialog("Download \(SpeedFormat.text(measurement.downloadMbps)), upload \(SpeedFormat.text(measurement.uploadMbps)), latency \(SpeedFormat.milliseconds(measurement.latencyMs)).")
            return .result(value: measurement, dialog: dialog)
        case .failed(let failure):
            throw SpeedTestIntentError.failure(failure)
        default:
            throw SpeedTestIntentError.cancelled
        }
    }
}

/// Returns the newest saved history entry without running a test.
struct GetLastResultIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Last Result"
    static let description = IntentDescription("Returns the most recent saved speed test result without running a test.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<SpeedTestMeasurement> & ProvidesDialog {
        var descriptor = FetchDescriptor<TestHistoryEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        descriptor.fetchLimit = 1
        guard let latest = try? HistoryStore.container.mainContext.fetch(descriptor).first else {
            throw SpeedTestIntentError.noHistory
        }
        let measurement = SpeedTestMeasurement(entry: latest)
        let dialog = IntentDialog("Last result: download \(SpeedFormat.text(measurement.downloadMbps)), upload \(SpeedFormat.text(measurement.uploadMbps)), latency \(SpeedFormat.milliseconds(measurement.latencyMs)).")
        return .result(value: measurement, dialog: dialog)
    }
}

struct SpeedTestShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RunSpeedTestIntent(),
            phrases: [
                "Run a speed test in \(.applicationName)",
                "Test my internet speed with \(.applicationName)",
            ],
            shortTitle: "Run Speed Test",
            systemImageName: "gauge.with.needle"
        )
        AppShortcut(
            intent: GetLastResultIntent(),
            phrases: [
                "Get last speed test result in \(.applicationName)",
                "What was my last speed test in \(.applicationName)",
            ],
            shortTitle: "Get Last Result",
            systemImageName: "clock.arrow.circlepath"
        )
    }
}
#endif
