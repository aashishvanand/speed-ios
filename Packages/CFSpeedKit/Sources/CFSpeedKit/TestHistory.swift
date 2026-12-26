import Foundation
import SwiftData
import Observation
import os

/// The network interface a completed test ran over, for display in history.
///
/// Raw values are stable storage codes, never shown to users — renaming a
/// label must not orphan rows already on disk. Use `displayName` for UI.
public enum ConnectionType: String, Codable, Sendable {
    case wifi
    case cellular
    case wiredEthernet = "ethernet"
    case other
    case unknown

    public var displayName: String {
        switch self {
        case .wifi: return String(localized: "Wi-Fi")
        case .cellular: return String(localized: "Cellular")
        case .wiredEthernet: return String(localized: "Ethernet")
        case .other: return String(localized: "Other")
        case .unknown: return String(localized: "Unknown")
        }
    }

    /// For the CSV export and Shortcuts, where files and shortcuts depend on
    /// the exact text. Always English, unlike `displayName`.
    public var exportName: String {
        switch self {
        case .wifi: return "Wi-Fi"
        case .cellular: return "Cellular"
        case .wiredEthernet: return "Ethernet"
        case .other: return "Other"
        case .unknown: return "Unknown"
        }
    }
}

/// A locally persisted record of one completed speed test. Always the
/// newest schema version's model.
public typealias TestHistoryEntry = HistorySchemaV6.TestHistoryEntry

/// The history model as first shipped. Frozen: never edit a shipped schema
/// version; add a new one and a migration stage instead.
public enum HistorySchemaV1: VersionedSchema {
    public static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    public static var models: [any PersistentModel.Type] { [TestHistoryEntry.self] }

    @Model
    public final class TestHistoryEntry {
        public var date: Date
        public var downloadMbps: Double
        public var uploadMbps: Double
        public var pingMs: Double
        public var jitterMs: Double
        public var ispName: String?
        public var connectionTypeRaw: String

        public init(date: Date, downloadMbps: Double, uploadMbps: Double, pingMs: Double, jitterMs: Double, ispName: String?, connectionTypeRaw: String) {
            self.date = date
            self.downloadMbps = downloadMbps
            self.uploadMbps = uploadMbps
            self.pingMs = pingMs
            self.jitterMs = jitterMs
            self.ispName = ispName
            self.connectionTypeRaw = connectionTypeRaw
        }
    }
}

/// V2: `jitterMs` is optional, because a run with a single idle-latency
/// sample has no jitter to record.
public enum HistorySchemaV2: VersionedSchema {
    public static var versionIdentifier: Schema.Version { Schema.Version(2, 0, 0) }
    public static var models: [any PersistentModel.Type] { [TestHistoryEntry.self] }

    @Model
    public final class TestHistoryEntry {
        public var date: Date
        public var downloadMbps: Double
        public var uploadMbps: Double
        public var pingMs: Double
        /// `nil` when the run had too few latency samples to measure it.
        public var jitterMs: Double?
        public var ispName: String?
        public var connectionTypeRaw: String

        public var connectionType: ConnectionType {
            ConnectionType(rawValue: connectionTypeRaw) ?? .unknown
        }

        public init(
            date: Date = .now,
            downloadMbps: Double,
            uploadMbps: Double,
            pingMs: Double,
            jitterMs: Double?,
            ispName: String?,
            connectionType: ConnectionType
        ) {
            self.date = date
            self.downloadMbps = downloadMbps
            self.uploadMbps = uploadMbps
            self.pingMs = pingMs
            self.jitterMs = jitterMs
            self.ispName = ispName
            self.connectionTypeRaw = connectionType.rawValue
        }
    }
}

/// V3: Keeps the full result — loaded latency medians (which, together with
/// download, idle latency and jitter, determine the three quality grades),
/// the serving data center code and city, and total bytes transferred.
/// Every new field is optional so migrated V1/V2 rows read them as unmeasured.
public enum HistorySchemaV3: VersionedSchema {
    public static var versionIdentifier: Schema.Version { Schema.Version(3, 0, 0) }
    public static var models: [any PersistentModel.Type] { [TestHistoryEntry.self] }

    @Model
    public final class TestHistoryEntry {
        public var date: Date
        public var downloadMbps: Double
        public var uploadMbps: Double
        public var pingMs: Double
        /// `nil` when the run had too few latency samples to measure it.
        public var jitterMs: Double?
        public var ispName: String?
        public var connectionTypeRaw: String
        /// Median loaded latency during download, in milliseconds.
        public var downloadLoadedLatencyMs: Double?
        /// Median loaded latency during upload, in milliseconds.
        public var uploadLoadedLatencyMs: Double?
        /// IATA-style code of the serving data center, e.g. "SJC".
        public var colo: String?
        /// City of the serving data center.
        public var city: String?
        /// Total bytes moved during download and upload phases (stored as signed
        /// `Int64` for SQLite compatibility).
        public var bytesTransferred: Int64?

        public var connectionType: ConnectionType {
            ConnectionType(rawValue: connectionTypeRaw) ?? .unknown
        }

        /// Quality grades recomputed from the stored inputs, or `nil` when
        /// jitter or loaded latency wasn't measured (including migrated rows).
        public var quality: NetworkQuality? {
            let loadedLatencyIncrease = TestResult.loadedLatencyIncreaseMs(
                idleMedianMs: pingMs,
                downloadLoadedMedianMs: downloadLoadedLatencyMs,
                uploadLoadedMedianMs: uploadLoadedLatencyMs
            )
            return NetworkQuality(
                download: downloadMbps,
                latencyMs: pingMs,
                jitterMs: jitterMs,
                loadedLatencyIncreaseMs: loadedLatencyIncrease
            )
        }

        public init(
            date: Date = .now,
            downloadMbps: Double,
            uploadMbps: Double,
            pingMs: Double,
            jitterMs: Double?,
            ispName: String?,
            connectionType: ConnectionType,
            downloadLoadedLatencyMs: Double? = nil,
            uploadLoadedLatencyMs: Double? = nil,
            colo: String? = nil,
            city: String? = nil,
            bytesTransferred: Int64? = nil
        ) {
            self.date = date
            self.downloadMbps = downloadMbps
            self.uploadMbps = uploadMbps
            self.pingMs = pingMs
            self.jitterMs = jitterMs
            self.ispName = ispName
            self.connectionTypeRaw = connectionType.rawValue
            self.downloadLoadedLatencyMs = downloadLoadedLatencyMs
            self.uploadLoadedLatencyMs = uploadLoadedLatencyMs
            self.colo = colo
            self.city = city
            self.bytesTransferred = bytesTransferred
        }
    }
}

/// V4: `testModeRaw` records how the run used the link. Optional, and `nil` in
/// migrated rows, which all come from before there was more than one mode.
public enum HistorySchemaV4: VersionedSchema {
    public static var versionIdentifier: Schema.Version { Schema.Version(4, 0, 0) }
    public static var models: [any PersistentModel.Type] { [TestHistoryEntry.self] }

    @Model
    public final class TestHistoryEntry {
        public var date: Date
        public var downloadMbps: Double
        public var uploadMbps: Double
        public var pingMs: Double
        /// `nil` when the run had too few latency samples to measure it.
        public var jitterMs: Double?
        public var ispName: String?
        public var connectionTypeRaw: String
        /// Median loaded latency during download, in milliseconds.
        public var downloadLoadedLatencyMs: Double?
        /// Median loaded latency during upload, in milliseconds.
        public var uploadLoadedLatencyMs: Double?
        /// IATA-style code of the serving data center, e.g. "SJC".
        public var colo: String?
        /// City of the serving data center.
        public var city: String?
        /// Total bytes moved during download and upload phases (stored as signed
        /// `Int64` for SQLite compatibility).
        public var bytesTransferred: Int64?
        /// `TestMode` raw value; `nil` in rows from before modes existed.
        public var testModeRaw: String?

        /// Every run was a full one before modes existed.
        public var testMode: TestMode {
            testModeRaw.flatMap(TestMode.init(rawValue:)) ?? .full
        }

        public var connectionType: ConnectionType {
            ConnectionType(rawValue: connectionTypeRaw) ?? .unknown
        }

        /// Quality grades recomputed from the stored inputs, or `nil` when
        /// jitter or loaded latency wasn't measured (including migrated rows).
        public var quality: NetworkQuality? {
            let loadedLatencyIncrease = TestResult.loadedLatencyIncreaseMs(
                idleMedianMs: pingMs,
                downloadLoadedMedianMs: downloadLoadedLatencyMs,
                uploadLoadedMedianMs: uploadLoadedLatencyMs
            )
            return NetworkQuality(
                download: downloadMbps,
                latencyMs: pingMs,
                jitterMs: jitterMs,
                loadedLatencyIncreaseMs: loadedLatencyIncrease
            )
        }

        public init(
            date: Date = .now,
            downloadMbps: Double,
            uploadMbps: Double,
            pingMs: Double,
            jitterMs: Double?,
            ispName: String?,
            connectionType: ConnectionType,
            downloadLoadedLatencyMs: Double? = nil,
            uploadLoadedLatencyMs: Double? = nil,
            colo: String? = nil,
            city: String? = nil,
            bytesTransferred: Int64? = nil,
            testMode: TestMode = .full
        ) {
            self.date = date
            self.downloadMbps = downloadMbps
            self.uploadMbps = uploadMbps
            self.pingMs = pingMs
            self.jitterMs = jitterMs
            self.ispName = ispName
            self.connectionTypeRaw = connectionType.rawValue
            self.downloadLoadedLatencyMs = downloadLoadedLatencyMs
            self.uploadLoadedLatencyMs = uploadLoadedLatencyMs
            self.colo = colo
            self.city = city
            self.bytesTransferred = bytesTransferred
            self.testModeRaw = testMode.rawValue
        }
    }
}

/// V5: `placeName` is an optional name the user gives a result.
public enum HistorySchemaV5: VersionedSchema {
    public static var versionIdentifier: Schema.Version { Schema.Version(5, 0, 0) }
    public static var models: [any PersistentModel.Type] { [TestHistoryEntry.self] }

    @Model
    public final class TestHistoryEntry {
        public var date: Date
        public var downloadMbps: Double
        public var uploadMbps: Double
        public var pingMs: Double
        /// `nil` when the run had too few latency samples to measure it.
        public var jitterMs: Double?
        public var ispName: String?
        public var connectionTypeRaw: String
        /// Median loaded latency during download, in milliseconds.
        public var downloadLoadedLatencyMs: Double?
        /// Median loaded latency during upload, in milliseconds.
        public var uploadLoadedLatencyMs: Double?
        /// IATA-style code of the serving data center, e.g. "SJC".
        public var colo: String?
        /// City of the serving data center.
        public var city: String?
        /// Total bytes moved during download and upload phases (stored as signed
        /// `Int64` for SQLite compatibility).
        public var bytesTransferred: Int64?
        /// `TestMode` raw value; `nil` in rows from before modes existed.
        public var testModeRaw: String?
        /// What the user called this result, such as "Living room". Never filled
        /// in from the Wi-Fi name, which needs location permission.
        public var placeName: String?

        /// Every run was a full one before modes existed.
        public var testMode: TestMode {
            testModeRaw.flatMap(TestMode.init(rawValue:)) ?? .full
        }

        public var connectionType: ConnectionType {
            ConnectionType(rawValue: connectionTypeRaw) ?? .unknown
        }

        /// Quality grades recomputed from the stored inputs, or `nil` when
        /// jitter or loaded latency wasn't measured (including migrated rows).
        public var quality: NetworkQuality? {
            let loadedLatencyIncrease = TestResult.loadedLatencyIncreaseMs(
                idleMedianMs: pingMs,
                downloadLoadedMedianMs: downloadLoadedLatencyMs,
                uploadLoadedMedianMs: uploadLoadedLatencyMs
            )
            return NetworkQuality(
                download: downloadMbps,
                latencyMs: pingMs,
                jitterMs: jitterMs,
                loadedLatencyIncreaseMs: loadedLatencyIncrease
            )
        }

        public init(
            date: Date = .now,
            downloadMbps: Double,
            uploadMbps: Double,
            pingMs: Double,
            jitterMs: Double?,
            ispName: String?,
            connectionType: ConnectionType,
            downloadLoadedLatencyMs: Double? = nil,
            uploadLoadedLatencyMs: Double? = nil,
            colo: String? = nil,
            city: String? = nil,
            bytesTransferred: Int64? = nil,
            testMode: TestMode = .full,
            placeName: String? = nil
        ) {
            self.date = date
            self.downloadMbps = downloadMbps
            self.uploadMbps = uploadMbps
            self.pingMs = pingMs
            self.jitterMs = jitterMs
            self.ispName = ispName
            self.connectionTypeRaw = connectionType.rawValue
            self.downloadLoadedLatencyMs = downloadLoadedLatencyMs
            self.uploadLoadedLatencyMs = uploadLoadedLatencyMs
            self.colo = colo
            self.city = city
            self.bytesTransferred = bytesTransferred
            self.testModeRaw = testMode.rawValue
            self.placeName = placeName
        }
    }
}

/// V6: `testedBothDirections` and `bothDirectionsLoadedLatencyMs` record the
/// optional phase that downloads and uploads at once.
public enum HistorySchemaV6: VersionedSchema {
    public static var versionIdentifier: Schema.Version { Schema.Version(6, 0, 0) }
    public static var models: [any PersistentModel.Type] { [TestHistoryEntry.self] }

    @Model
    public final class TestHistoryEntry {
        public var date: Date
        public var downloadMbps: Double
        public var uploadMbps: Double
        public var pingMs: Double
        /// `nil` when the run had too few latency samples to measure it.
        public var jitterMs: Double?
        public var ispName: String?
        public var connectionTypeRaw: String
        /// Median loaded latency during download, in milliseconds.
        public var downloadLoadedLatencyMs: Double?
        /// Median loaded latency during upload, in milliseconds.
        public var uploadLoadedLatencyMs: Double?
        /// IATA-style code of the serving data center, e.g. "SJC".
        public var colo: String?
        /// City of the serving data center.
        public var city: String?
        /// Total bytes moved during the transfer phases (stored as signed
        /// `Int64` for SQLite compatibility).
        public var bytesTransferred: Int64?
        /// `TestMode` raw value; `nil` in rows from before modes existed.
        public var testModeRaw: String?
        /// What the user called this result, such as "Living room". Never filled
        /// in from the Wi-Fi name, which needs location permission.
        public var placeName: String?
        /// Whether the run had the phase that tests both directions at once, to
        /// tell one that couldn't measure it from one that didn't try.
        public var testedBothDirections: Bool = false
        /// Median loaded latency with downloads and uploads running at once, in
        /// milliseconds. Not part of `quality`: see `TestResult.quality`.
        public var bothDirectionsLoadedLatencyMs: Double?

        /// Every run was a full one before modes existed.
        public var testMode: TestMode {
            testModeRaw.flatMap(TestMode.init(rawValue:)) ?? .full
        }

        public var connectionType: ConnectionType {
            ConnectionType(rawValue: connectionTypeRaw) ?? .unknown
        }

        /// Quality grades recomputed from the stored inputs, or `nil` when
        /// jitter or loaded latency wasn't measured (including migrated rows).
        public var quality: NetworkQuality? {
            let loadedLatencyIncrease = TestResult.loadedLatencyIncreaseMs(
                idleMedianMs: pingMs,
                downloadLoadedMedianMs: downloadLoadedLatencyMs,
                uploadLoadedMedianMs: uploadLoadedLatencyMs
            )
            return NetworkQuality(
                download: downloadMbps,
                latencyMs: pingMs,
                jitterMs: jitterMs,
                loadedLatencyIncreaseMs: loadedLatencyIncrease
            )
        }

        public init(
            date: Date = .now,
            downloadMbps: Double,
            uploadMbps: Double,
            pingMs: Double,
            jitterMs: Double?,
            ispName: String?,
            connectionType: ConnectionType,
            downloadLoadedLatencyMs: Double? = nil,
            uploadLoadedLatencyMs: Double? = nil,
            colo: String? = nil,
            city: String? = nil,
            bytesTransferred: Int64? = nil,
            testMode: TestMode = .full,
            placeName: String? = nil,
            testedBothDirections: Bool = false,
            bothDirectionsLoadedLatencyMs: Double? = nil
        ) {
            self.date = date
            self.downloadMbps = downloadMbps
            self.uploadMbps = uploadMbps
            self.pingMs = pingMs
            self.jitterMs = jitterMs
            self.ispName = ispName
            self.connectionTypeRaw = connectionType.rawValue
            self.downloadLoadedLatencyMs = downloadLoadedLatencyMs
            self.uploadLoadedLatencyMs = uploadLoadedLatencyMs
            self.colo = colo
            self.city = city
            self.bytesTransferred = bytesTransferred
            self.testModeRaw = testMode.rawValue
            self.placeName = placeName
            self.testedBothDirections = testedBothDirections
            self.bothDirectionsLoadedLatencyMs = bothDirectionsLoadedLatencyMs
        }
    }
}

extension HistorySchemaV6.TestHistoryEntry {
    /// The record of a finished run. The one place a result maps to stored
    /// fields, so every caller saves all of them.
    public convenience init(result: TestResult, connectionType: ConnectionType) {
        self.init(
            date: result.date,
            downloadMbps: result.downloadMbps,
            uploadMbps: result.uploadMbps,
            pingMs: result.idleLatency.medianMs,
            jitterMs: result.idleLatency.jitterMs,
            ispName: result.meta.ispName,
            connectionType: connectionType,
            downloadLoadedLatencyMs: result.downloadLoadedLatency?.medianMs,
            uploadLoadedLatencyMs: result.uploadLoadedLatency?.medianMs,
            colo: result.meta.colo,
            city: result.meta.city,
            bytesTransferred: Int64(clamping: result.bytesTransferred),
            testMode: result.mode,
            testedBothDirections: result.bothDirections != nil,
            bothDirectionsLoadedLatencyMs: result.bothDirections?.loadedLatency?.medianMs
        )
    }

    /// An unsaved entry with the same values, to put back if a delete is
    /// undone. A deleted model's own properties can't be relied on.
    public func copy() -> TestHistoryEntry {
        TestHistoryEntry(
            date: date,
            downloadMbps: downloadMbps,
            uploadMbps: uploadMbps,
            pingMs: pingMs,
            jitterMs: jitterMs,
            ispName: ispName,
            connectionType: connectionType,
            downloadLoadedLatencyMs: downloadLoadedLatencyMs,
            uploadLoadedLatencyMs: uploadLoadedLatencyMs,
            colo: colo,
            city: city,
            bytesTransferred: bytesTransferred,
            testMode: testMode,
            placeName: placeName,
            testedBothDirections: testedBothDirections,
            bothDirectionsLoadedLatencyMs: bothDirectionsLoadedLatencyMs
        )
    }
}

/// Every history schema version, oldest first, and how to get between them.
public enum HistoryMigrationPlan: SchemaMigrationPlan {
    public static var schemas: [any VersionedSchema.Type] { [HistorySchemaV1.self, HistorySchemaV2.self, HistorySchemaV3.self, HistorySchemaV4.self, HistorySchemaV5.self, HistorySchemaV6.self] }
    public static var stages: [MigrationStage] {
        // Making a property optional and adding optional properties need no custom code.
        [
            .lightweight(fromVersion: HistorySchemaV1.self, toVersion: HistorySchemaV2.self),
            .lightweight(fromVersion: HistorySchemaV2.self, toVersion: HistorySchemaV3.self),
            .lightweight(fromVersion: HistorySchemaV3.self, toVersion: HistorySchemaV4.self),
            .lightweight(fromVersion: HistorySchemaV4.self, toVersion: HistorySchemaV5.self),
            .lightweight(fromVersion: HistorySchemaV5.self, toVersion: HistorySchemaV6.self),
        ]
    }
}

/// Whether history is actually being persisted, for the UI to surface.
/// Failures are logged too, but a log line is invisible to the person whose
/// results are silently not being kept.
@MainActor
@Observable
public final class HistoryHealth {
    public static let shared = HistoryHealth()

    /// The on-disk store couldn't be opened, so results last only until the
    /// app quits.
    public internal(set) var isUsingTemporaryStore = false
    /// The on-disk store couldn't be opened, so it was moved aside and a
    /// fresh, empty one created in its place.
    public internal(set) var didResetUnreadableStore = false
    /// The most recent failed save/prune/delete, cleared by the next success.
    public internal(set) var lastError: String?

    init() {}
}

/// Owns history persistence: a local store with no sync of its own (CloudKit
/// is explicitly disabled, so it stays that way even if an iCloud entitlement
/// is added later — though like any app data in Application Support it is
/// included in the user's device and iCloud backups), a retention cap, and
/// failures that are logged and surfaced through `HistoryHealth` rather than
/// swallowed.
public enum HistoryStore {
    /// Newest entries kept; older ones are pruned on each insert.
    public static let retentionLimit = 200

    static let logger = Logger(subsystem: "me.aashishvanand.speed", category: "history")

    /// The schema every container opens with: always the newest version.
    static var schema: Schema { Schema(versionedSchema: HistorySchemaV6.self) }

    /// The app's shared container.
    ///
    /// If the on-disk store can't be opened, its files are moved aside (not
    /// deleted) and a fresh store is created, so one bad file doesn't cost
    /// history on every launch until the app is reinstalled. Only if that
    /// fails too does it fall back to an in-memory store, so a broken store
    /// costs history rather than crashing the app.
    @MainActor
    public static let container: ModelContainer = {
        if let container = openRecovering(at: storeURL) { return container }
        HistoryHealth.shared.isUsingTemporaryStore = true
        return previewContainer()
    }()

    /// In the app's own container. By default SwiftData uses the app group's
    /// as soon as the app has one, which would leave history behind.
    static var storeURL: URL {
        ModelConfiguration(groupContainer: .none, cloudKitDatabase: .none).url
    }

    /// Opens (migrating if needed) the store at `url`.
    static func open(at url: URL) throws -> ModelContainer {
        try ModelContainer(
            for: schema,
            migrationPlan: HistoryMigrationPlan.self,
            configurations: ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        )
    }

    /// Opens the store at `url`. If that fails, moves its files aside and
    /// tries once more with an empty store. Nil if both attempts fail.
    ///
    /// Either way, results moved aside earlier are added back if this build can
    /// read them. An older build can't open a newer build's store and moves it
    /// aside, so without this, going back to an older build and then updating
    /// again would lose the results.
    @MainActor
    static func openRecovering(at url: URL) -> ModelContainer? {
        do {
            let container = try open(at: url)
            bringBackCopies(of: url, into: container.mainContext)
            return container
        } catch {
            logger.error("Opening history store failed, moving it aside: \(error.localizedDescription, privacy: .public)")
        }
        let copy = moveAside(storeAt: url)
        do {
            let container = try open(at: url)
            bringBackCopies(of: url, into: container.mainContext)
            // Gone if it could be read after all, so nothing was lost.
            HistoryHealth.shared.didResetUnreadableStore = FileManager.default.fileExists(atPath: copy.path)
            return container
        } catch {
            logger.error("Recreating history store failed, using in-memory store: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: Copies moved aside

    /// What a copy's file names end in. Shipped builds use the first, so it
    /// can't change. The second is for a store that fails while there is still
    /// a copy under the first, which may hold results a newer build can read.
    private static let copySuffixes = [".unreadable", ".unreadable2"]
    /// The store's own file comes last, so that being interrupted while
    /// deleting a copy can't leave a sidecar file without its store.
    private static let fileSuffixes = ["-shm", "-wal", ""]

    /// Renames the store and its SQLite sidecar files, so a later look at the
    /// data is possible, and returns the store's new location. Keeps an earlier
    /// copy too, but no more than two in all.
    @discardableResult
    static func moveAside(storeAt url: URL) -> URL {
        let fileManager = FileManager.default
        let free = copySuffixes.first { !fileManager.fileExists(atPath: url.path + $0) }
        let copySuffix = free ?? copySuffixes[copySuffixes.count - 1]
        // Even if it's free: one stray sidecar file would corrupt the copy.
        removeCopy(of: url, copySuffix)
        for suffix in fileSuffixes {
            let file = URL(fileURLWithPath: url.path + suffix)
            guard fileManager.fileExists(atPath: file.path) else { continue }
            do {
                try fileManager.moveItem(at: file, to: URL(fileURLWithPath: file.path + copySuffix))
            } catch {
                logger.error("Moving \(file.lastPathComponent, privacy: .public) aside failed: \(error.localizedDescription, privacy: .public)")
                try? fileManager.removeItem(at: file)
            }
        }
        return URL(fileURLWithPath: url.path + copySuffix)
    }

    private static func removeCopy(of url: URL, _ copySuffix: String) {
        for suffix in fileSuffixes {
            try? FileManager.default.removeItem(atPath: url.path + suffix + copySuffix)
        }
    }

    /// Adds the results in each copy of the store at `url` to history, then
    /// deletes that copy. One that can't be read or saved stays for a later
    /// launch, or a later build.
    @MainActor
    static func bringBackCopies(of url: URL, into context: ModelContext) {
        for copySuffix in copySuffixes {
            guard FileManager.default.fileExists(atPath: url.path + copySuffix),
                  let entries = entries(inCopyOf: url, copySuffix), add(entries, to: context) else { continue }
            removeCopy(of: url, copySuffix)
        }
    }

    /// The results in a copy of the store at `url`, or nil if this build can't
    /// read it.
    @MainActor
    private static func entries(inCopyOf url: URL, _ copySuffix: String) -> [TestHistoryEntry]? {
        let fileManager = FileManager.default
        // Opened as a duplicate, because opening can change the files, and
        // because SQLite only finds the newest rows if the "-wal" file is
        // named after the store. It rebuilds the "-shm" file itself.
        let directory = fileManager.temporaryDirectory.appending(path: "HistoryRecovery-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: directory) }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let duplicate = directory.appending(path: "history.store")
            for suffix in ["", "-wal"] where fileManager.fileExists(atPath: url.path + suffix + copySuffix) {
                try fileManager.copyItem(atPath: url.path + suffix + copySuffix, toPath: duplicate.path + suffix)
            }
            // Closes the duplicate before its files are deleted.
            return try autoreleasepool {
                let context = ModelContext(try open(at: duplicate))
                return try context.fetch(FetchDescriptor<TestHistoryEntry>()).map { $0.copy() }
            }
        } catch {
            logger.error("Reading the history moved aside failed, leaving it there: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Adds the `entries` that history doesn't have yet, keeping the newest
    /// `retentionLimit` overall, and reports whether that was saved. It's one
    /// save, so if it fails history is as it was.
    @MainActor
    private static func add(_ entries: [TestHistoryEntry], to context: ModelContext) -> Bool {
        do {
            let saved = try context.fetch(FetchDescriptor<TestHistoryEntry>())
            // Only one run can finish at a given instant.
            var dates = Set(saved.map(\.date))
            let missing = entries.filter { dates.insert($0.date).inserted }
            let kept = Set(dates.sorted(by: >).prefix(retentionLimit))
            for entry in missing where kept.contains(entry.date) { context.insert(entry) }
            for entry in saved where !kept.contains(entry.date) { context.delete(entry) }
        } catch {
            logger.error("Adding back history failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        if save(context) { return true }
        context.rollback()
        return false
    }

    /// Throwaway in-memory container for previews and the fallback path.
    @MainActor
    public static func previewContainer() -> ModelContainer {
        // An in-memory store with no CloudKit can't fail to open.
        try! ModelContainer(
            for: schema,
            configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
    }

    /// Inserts `entry`, prunes everything beyond `retentionLimit`, and saves.
    @MainActor
    public static func record(_ entry: TestHistoryEntry, in context: ModelContext) {
        context.insert(entry)
        // Save the insert before pruning. A fetch with `fetchOffset` applies
        // the offset in the store only, then appends unsaved inserts that
        // match. So the brand-new entry always lands in "overflow" and gets
        // deleted. Fetching saved rows only avoids that.
        save(context)
        var overflow = FetchDescriptor<TestHistoryEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        overflow.fetchOffset = retentionLimit
        overflow.includePendingChanges = false
        do {
            for stale in try context.fetch(overflow) {
                context.delete(stale)
            }
        } catch {
            logger.error("Pruning history failed: \(error.localizedDescription, privacy: .public)")
            HistoryHealth.shared.lastError = error.localizedDescription
        }
        save(context)
    }

    /// Deletes `entries` and reports whether that was saved. If it wasn't, the
    /// entries stay, rather than vanishing now and returning on relaunch.
    @MainActor
    @discardableResult
    public static func delete(_ entries: [TestHistoryEntry], in context: ModelContext) -> Bool {
        saveOrRollBack(context) {
            for entry in entries { context.delete(entry) }
        }
    }

    /// Puts back copies of deleted entries and reports whether that was
    /// saved. If it wasn't, nothing is added and the caller can try again.
    ///
    /// Doesn't prune: if a test finished since the delete, history is full
    /// again, and an old row would be removed the moment it was put back. The
    /// next `record` trims the extra.
    @MainActor
    public static func restore(_ entries: [TestHistoryEntry], in context: ModelContext) -> Bool {
        let restored = entries.map { $0.copy() }
        for entry in restored { context.insert(entry) }
        if save(context) { return true }
        for entry in restored { context.delete(entry) }
        return false
    }

    /// Longest place name kept; the rest is cut off.
    static let placeNameLimit = 60

    /// What typing `text` as a name stores: trimmed, cut at the limit, and
    /// `nil` if that leaves nothing.
    public static func placeName(from text: String) -> String? {
        let name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(placeNameLimit))
        return name.isEmpty ? nil : name
    }

    /// Names `entry`, or removes its name if `name` is blank, and reports
    /// whether that was saved. If it wasn't, the entry keeps its old name.
    ///
    /// Doesn't roll back like a delete does: that would discard an entry which
    /// is itself still waiting to be saved, while it is on screen.
    @MainActor
    @discardableResult
    public static func rename(_ entry: TestHistoryEntry, to name: String, in context: ModelContext) -> Bool {
        // A finished test can prune the row while its detail screen is open.
        guard entry.modelContext != nil, !entry.isDeleted else { return false }
        let old = entry.placeName
        let new = placeName(from: name)
        guard new != old else { return true }
        entry.placeName = new
        if save(context) { return true }
        entry.placeName = old
        return false
    }

    /// Deletes every entry and reports whether that was saved. If it wasn't,
    /// the entries stay.
    ///
    /// Also deletes copies moved aside, or their results could come back.
    @MainActor
    @discardableResult
    public static func deleteAll(in context: ModelContext) -> Bool {
        let isSaved = saveOrRollBack(context) {
            try context.delete(model: TestHistoryEntry.self)
        }
        guard isSaved else { return false }
        for store in context.container.configurations where !store.isStoredInMemoryOnly {
            for copySuffix in copySuffixes { removeCopy(of: store.url, copySuffix) }
        }
        return true
    }

    /// Makes `change` and saves it, or puts the context back as it was.
    @MainActor
    private static func saveOrRollBack(_ context: ModelContext, _ change: () throws -> Void) -> Bool {
        // Rolling back also drops results an earlier save couldn't write; keep
        // those for the next save that works. Copied before the change, since
        // deleting an unsaved entry discards it.
        let unsaved = context.insertedModelsArray.compactMap { ($0 as? TestHistoryEntry)?.copy() }
        do {
            try change()
            if save(context) { return true }
        } catch {
            logger.error("Changing history failed: \(error.localizedDescription, privacy: .public)")
            HistoryHealth.shared.lastError = error.localizedDescription
        }
        context.rollback()
        for entry in unsaved { context.insert(entry) }
        return false
    }

    @MainActor
    @discardableResult
    static func save(_ context: ModelContext) -> Bool {
        do {
            try context.save()
            HistoryHealth.shared.lastError = nil
            shareLatest(in: context)
            return true
        } catch {
            logger.error("Saving history failed: \(error.localizedDescription, privacy: .public)")
            HistoryHealth.shared.lastError = error.localizedDescription
            // On OS 26, each failed save leaves a stale copy of every unsaved
            // entry, which the next fetch returns as an extra row; fetches
            // after that are right. Use up that one here, so the list never
            // shows a result twice. OS 27 doesn't need this.
            _ = try? context.fetch(FetchDescriptor<TestHistoryEntry>())
            return false
        }
    }
}
