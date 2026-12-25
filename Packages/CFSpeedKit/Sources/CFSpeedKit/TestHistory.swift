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
public typealias TestHistoryEntry = HistorySchemaV5.TestHistoryEntry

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

extension HistorySchemaV5.TestHistoryEntry {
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
            testMode: result.mode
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
            placeName: placeName
        )
    }
}

/// Every history schema version, oldest first, and how to get between them.
public enum HistoryMigrationPlan: SchemaMigrationPlan {
    public static var schemas: [any VersionedSchema.Type] { [HistorySchemaV1.self, HistorySchemaV2.self, HistorySchemaV3.self, HistorySchemaV4.self, HistorySchemaV5.self] }
    public static var stages: [MigrationStage] {
        // Making a property optional and adding optional properties need no custom code.
        [
            .lightweight(fromVersion: HistorySchemaV1.self, toVersion: HistorySchemaV2.self),
            .lightweight(fromVersion: HistorySchemaV2.self, toVersion: HistorySchemaV3.self),
            .lightweight(fromVersion: HistorySchemaV3.self, toVersion: HistorySchemaV4.self),
            .lightweight(fromVersion: HistorySchemaV4.self, toVersion: HistorySchemaV5.self),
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
    static var schema: Schema { Schema(versionedSchema: HistorySchemaV5.self) }

    /// The app's shared container.
    ///
    /// If the on-disk store can't be opened, its files are moved aside (not
    /// deleted) and a fresh store is created, so one bad file doesn't cost
    /// history on every launch until the app is reinstalled. Only if that
    /// fails too does it fall back to an in-memory store, so a broken store
    /// costs history rather than crashing the app.
    @MainActor
    public static let container: ModelContainer = {
        let url = ModelConfiguration(cloudKitDatabase: .none).url
        if let container = openRecovering(at: url) { return container }
        HistoryHealth.shared.isUsingTemporaryStore = true
        return previewContainer()
    }()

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
    /// Either way, results in a copy moved aside earlier are added back if
    /// this build can read them. An older build can't open a newer build's
    /// store and moves it aside, so without this, going back to an older build
    /// and then updating again would lose the results.
    @MainActor
    static func openRecovering(at url: URL) -> ModelContainer? {
        do {
            let container = try open(at: url)
            if let entries = entriesMovedAside(from: url), add(entries, to: container.mainContext) {
                removeMovedAside(from: url)
            }
            return container
        } catch {
            logger.error("Opening history store failed, moving it aside: \(error.localizedDescription, privacy: .public)")
        }
        // Read first, because moving this store aside replaces that copy.
        let entries = entriesMovedAside(from: url) ?? []
        moveAside(storeAt: url)
        do {
            let container = try open(at: url)
            HistoryHealth.shared.didResetUnreadableStore = true
            add(entries, to: container.mainContext)
            return container
        } catch {
            logger.error("Recreating history store failed, using in-memory store: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Renames the store and its SQLite sidecar files to `<name>.unreadable`,
    /// replacing any earlier copy, so a later look at the data is possible
    /// without it piling up.
    static func moveAside(storeAt url: URL) {
        let fileManager = FileManager.default
        // All of the earlier copy goes first: one of its sidecar files left
        // beside this store's copy would corrupt it.
        removeMovedAside(from: url)
        for suffix in sidecarSuffixes + [""] {
            let file = URL(fileURLWithPath: url.path + suffix)
            guard fileManager.fileExists(atPath: file.path) else { continue }
            let backup = movedAside(url, suffix)
            do {
                try fileManager.moveItem(at: file, to: backup)
            } catch {
                logger.error("Moving \(file.lastPathComponent, privacy: .public) aside failed: \(error.localizedDescription, privacy: .public)")
                try? fileManager.removeItem(at: file)
            }
        }
    }

    private static let sidecarSuffixes = ["-shm", "-wal"]

    /// Where `moveAside` puts the store at `url`, or its sidecar file with
    /// `suffix`. Shipped builds use these names, so they can't change.
    private static func movedAside(_ url: URL, _ suffix: String = "") -> URL {
        URL(fileURLWithPath: url.path + suffix + ".unreadable")
    }

    /// Deletes the copy `moveAside` made. The store itself goes last, so being
    /// interrupted can't leave a sidecar file without its store.
    private static func removeMovedAside(from url: URL) {
        for suffix in sidecarSuffixes + [""] {
            try? FileManager.default.removeItem(at: movedAside(url, suffix))
        }
    }

    /// The results in the copy `moveAside` made of the store at `url`. Nil if
    /// there is no copy, or this build can't read it.
    @MainActor
    private static func entriesMovedAside(from url: URL) -> [TestHistoryEntry]? {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: movedAside(url).path) else { return nil }
        // Opened as a duplicate, because opening can change the files, and
        // because SQLite only finds the newest rows if the "-wal" file is
        // named after the store. It rebuilds the "-shm" file itself.
        let directory = fileManager.temporaryDirectory.appending(path: "HistoryRecovery-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: directory) }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let duplicate = directory.appending(path: "history.store")
            try fileManager.copyItem(at: movedAside(url), to: duplicate)
            let log = movedAside(url, "-wal")
            if fileManager.fileExists(atPath: log.path) {
                try fileManager.copyItem(at: log, to: URL(fileURLWithPath: duplicate.path + "-wal"))
            }
            let context = ModelContext(try open(at: duplicate))
            return try context.fetch(FetchDescriptor<TestHistoryEntry>()).map { $0.copy() }
        } catch {
            logger.error("Reading the history moved aside failed, leaving it there: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Adds the `entries` that history doesn't have yet, keeps the newest
    /// `retentionLimit`, and reports whether that was saved.
    @MainActor
    @discardableResult
    private static func add(_ entries: [TestHistoryEntry], to context: ModelContext) -> Bool {
        do {
            // Only one run can finish at a given instant.
            var dates = Set(try context.fetch(FetchDescriptor<TestHistoryEntry>()).map(\.date))
            for entry in entries where dates.insert(entry.date).inserted {
                context.insert(entry)
            }
        } catch {
            logger.error("Adding back history failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        guard save(context) else { return false }
        prune(context)
        return save(context)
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
        prune(context)
        save(context)
    }

    /// Deletes saved entries beyond the newest `retentionLimit`, without saving.
    @MainActor
    private static func prune(_ context: ModelContext) {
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
    @MainActor
    @discardableResult
    public static func deleteAll(in context: ModelContext) -> Bool {
        saveOrRollBack(context) {
            try context.delete(model: TestHistoryEntry.self)
        }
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
