import Foundation
import SwiftData

/// The newest saved result, as shared with the widget.
///
/// A small file in the app group, not the history store itself: the widget
/// needs one row, and opening the store from a second process could migrate
/// it, or find it locked, while the app is using it.
public struct LatestResult: Codable, Equatable, Sendable {
    /// The app group the app and its widget share. Also in `project.yml`.
    public static let appGroup = "group.me.aashishvanand.speed"

    public var date: Date
    public var downloadMbps: Double
    public var uploadMbps: Double
    public var latencyMs: Double
    public var connectionType: ConnectionType
    public var testMode: TestMode

    public init(date: Date, downloadMbps: Double, uploadMbps: Double, latencyMs: Double, connectionType: ConnectionType, testMode: TestMode) {
        self.date = date
        self.downloadMbps = downloadMbps
        self.uploadMbps = uploadMbps
        self.latencyMs = latencyMs
        self.connectionType = connectionType
        self.testMode = testMode
    }

    init(_ entry: TestHistoryEntry) {
        self.init(
            date: entry.date,
            downloadMbps: entry.downloadMbps,
            uploadMbps: entry.uploadMbps,
            latencyMs: entry.pingMs,
            connectionType: entry.connectionType,
            testMode: entry.testMode
        )
    }

    /// Where the file is, or nil in a build without the app group.
    public static var sharedFile: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appending(path: "latest-result.json")
    }

    /// The shared result, or nil if there is none or it can't be read.
    public static func read(from file: URL) -> LatestResult? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(LatestResult.self, from: data)
    }

    /// Replaces the shared result, or removes it if `result` is nil. Returns
    /// whether that changed anything, so a widget is only reloaded when it has
    /// something new to show.
    public static func write(_ result: LatestResult?, to file: URL) throws -> Bool {
        guard let result else {
            guard FileManager.default.fileExists(atPath: file.path) else { return false }
            try FileManager.default.removeItem(at: file)
            return true
        }
        // Even if the result is the same, in case this failed last time.
        defer { excludeFromBackup(file) }
        guard read(from: file) != result else { return false }
        try JSONEncoder().encode(result).write(to: file, options: .atomic)
        return true
    }

    /// The app writes the file again on launch, so a backup needn't hold it.
    /// Needed after each write, because an atomic one makes a new file. If it
    /// fails, the widget still has its result, and the next save or launch
    /// tries again.
    private static func excludeFromBackup(_ file: URL) {
        var file = file
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
            try file.setResourceValues(values)
        } catch {
            HistoryStore.logger.error("Leaving the shared result out of backups failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

extension HistoryStore {
    /// Called with the newest result (nil when there are none) after every
    /// save to a store on disk. In-memory stores hold sample data or results
    /// that won't outlast the app, so they aren't shared.
    @MainActor public static var onSave: ((LatestResult?) -> Void)?

    /// Calls `onSave` now, for whatever changed before it was set, such as
    /// results brought back while opening the store.
    @MainActor
    public static func shareLatest(in context: ModelContext) {
        guard let onSave, context.container.configurations.allSatisfy({ !$0.isStoredInMemoryOnly }) else { return }
        var newest = FetchDescriptor<TestHistoryEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        newest.fetchLimit = 1
        do {
            onSave(try context.fetch(newest).first.map(LatestResult.init))
        } catch {
            logger.error("Reading the newest result failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
