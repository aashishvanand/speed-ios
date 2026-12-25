import Foundation
import SwiftData
import Testing
@testable import CFSpeedKit

@MainActor
@Suite("Latest result for the widget")
struct LatestResultTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "LatestResultTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func entry(_ seconds: TimeInterval) -> TestHistoryEntry {
        TestHistoryEntry(
            date: Date(timeIntervalSince1970: seconds), downloadMbps: seconds, uploadMbps: 50, pingMs: 12,
            jitterMs: 1, ispName: "Example Fiber", connectionType: .wiredEthernet, testMode: .light
        )
    }

    @Test func writesOnlyChanges() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "latest.json")
        let result = LatestResult(entry(1_000.123))
        #expect(LatestResult.read(from: file) == nil)
        #expect(try !LatestResult.write(nil, to: file))
        #expect(try LatestResult.write(result, to: file))
        #expect(LatestResult.read(from: file) == result)
        #expect(try !LatestResult.write(result, to: file))
        #expect(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try LatestResult.write(nil, to: file))
        #expect(LatestResult.read(from: file) == nil)
    }

    @Test func excludesAnUnchangedFileFromBackupToo() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "latest.json")
        let result = LatestResult(entry(1))
        // As if setting it had failed after the first write.
        try JSONEncoder().encode(result).write(to: file)
        #expect(try !LatestResult.write(result, to: file))
        // A new URL, because one caches the values it has read.
        let values = try URL(filePath: file.path).resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    @Test func anUnreadableFileIsReplaced() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "latest.json")
        try Data("{}".utf8).write(to: file)
        #expect(LatestResult.read(from: file) == nil)
        #expect(try LatestResult.write(LatestResult(entry(1)), to: file))
        #expect(LatestResult.read(from: file)?.testMode == .light)
    }

    /// No `await`, so no other test on the main actor can save in between.
    @Test func followsHistory() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var shared: [Double?] = []
        HistoryStore.onSave = { shared.append($0?.downloadMbps) }
        defer { HistoryStore.onSave = nil }
        let container = try HistoryStore.open(at: directory.appending(path: "history.store"))
        let context = container.mainContext

        let older = entry(100), newer = entry(200)
        HistoryStore.record(older, in: context)
        #expect(shared.last == 100)
        HistoryStore.record(newer, in: context)
        #expect(shared.last == 200)
        let copy = newer.copy()
        HistoryStore.delete([newer], in: context)
        #expect(shared.last == 100)
        #expect(HistoryStore.restore([copy], in: context))
        #expect(shared.last == 200)
        HistoryStore.deleteAll(in: context)
        #expect(shared.last == .some(nil))
    }

    @Test func sampleDataIsNotShared() {
        var calls = 0
        HistoryStore.onSave = { _ in calls += 1 }
        defer { HistoryStore.onSave = nil }
        let container = HistoryStore.previewContainer()
        HistoryStore.record(entry(1), in: container.mainContext)
        #expect(calls == 0)
    }
}
