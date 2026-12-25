import Foundation
import SwiftData
import Testing
@testable import CFSpeedKit

@MainActor
struct HistoryStoreTests {
    private func entry(_ offset: TimeInterval) -> TestHistoryEntry {
        TestHistoryEntry(
            date: Date(timeIntervalSince1970: 1_000_000 + offset),
            downloadMbps: 100, uploadMbps: 50, pingMs: 10, jitterMs: 1,
            ispName: "Test ISP", connectionType: .wifi
        )
    }

    private func count(_ context: ModelContext) throws -> Int {
        try context.fetchCount(FetchDescriptor<TestHistoryEntry>())
    }

    @Test func recordKeepsTheFirstEntry() throws {
        let container = HistoryStore.previewContainer()
        let context = container.mainContext
        HistoryStore.record(entry(0), in: context)
        #expect(try count(context) == 1)
        // A fresh context sees only what was actually saved.
        #expect(try count(ModelContext(container)) == 1)
    }

    @Test func recordKeepsEveryEntryBelowTheLimit() throws {
        let container = HistoryStore.previewContainer()
        let context = container.mainContext
        for i in 0..<5 { HistoryStore.record(entry(Double(i)), in: context) }
        #expect(try count(ModelContext(container)) == 5)
    }

    @Test func recordPrunesOldestBeyondTheLimit() throws {
        let container = HistoryStore.previewContainer()
        let context = container.mainContext
        let total = HistoryStore.retentionLimit + 3
        for i in 0..<total { HistoryStore.record(entry(Double(i)), in: context) }
        let fresh = ModelContext(container)
        #expect(try count(fresh) == HistoryStore.retentionLimit)
        var oldest = FetchDescriptor<TestHistoryEntry>(sortBy: [SortDescriptor(\.date)])
        oldest.fetchLimit = 1
        let first = try #require(try fresh.fetch(oldest).first)
        #expect(first.date == Date(timeIntervalSince1970: 1_000_000 + 3))
    }

    @Test func aDeletedEntryCanBePutBack() throws {
        let container = HistoryStore.previewContainer()
        let context = container.mainContext
        let original = TestHistoryEntry(
            date: Date(timeIntervalSince1970: 1_000_000),
            downloadMbps: 100, uploadMbps: 50, pingMs: 10, jitterMs: 1,
            ispName: "Test ISP", connectionType: .wiredEthernet,
            downloadLoadedLatencyMs: 20, uploadLoadedLatencyMs: 30,
            colo: "SJC", city: "San Jose", bytesTransferred: 123, placeName: "Attic"
        )
        HistoryStore.record(original, in: context)
        let csv = HistoryCSV.csv([original])
        let copy = original.copy()
        #expect(HistoryStore.delete([original], in: context))
        #expect(try count(ModelContext(container)) == 0)

        #expect(HistoryStore.restore([copy], in: context))
        let restored = try ModelContext(container).fetch(FetchDescriptor<TestHistoryEntry>())
        #expect(restored.count == 1)
        #expect(HistoryCSV.csv(restored) == csv)
        #expect(restored.first?.connectionType == .wiredEthernet)
        #expect(restored.first?.uploadLoadedLatencyMs == 30)
        #expect(restored.first?.city == "San Jose")
        #expect(restored.first?.bytesTransferred == 123)
        #expect(restored.first?.placeName == "Attic")
    }

    @Test func undoSurvivesAHistoryThatFilledUpAgain() throws {
        let container = HistoryStore.previewContainer()
        let context = container.mainContext
        let limit = HistoryStore.retentionLimit
        let oldest = entry(0)
        HistoryStore.record(oldest, in: context)
        for i in 1..<limit { HistoryStore.record(entry(Double(i)), in: context) }
        let copy = oldest.copy()
        HistoryStore.delete([oldest], in: context)
        // A test finishes before Undo is tapped.
        HistoryStore.record(entry(Double(limit)), in: context)

        #expect(HistoryStore.restore([copy], in: context))
        let date = copy.date
        let saved = try ModelContext(container).fetchCount(FetchDescriptor<TestHistoryEntry>(predicate: #Predicate { $0.date == date }))
        #expect(saved == 1)
        // The next result brings history back to its limit.
        HistoryStore.record(entry(Double(limit + 1)), in: context)
        #expect(try count(ModelContext(container)) == limit)
    }

    @Test func failedSavesKeepTheRowAndTheUndo() throws {
        let url = try temporaryStoreURL()
        defer {
            HistoryHealth.shared.lastError = nil
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        do {
            let container = try HistoryStore.open(at: url)
            HistoryStore.record(entry(0), in: container.mainContext)
        }
        // A store that opens but refuses every save.
        let container = try ModelContainer(
            for: HistoryStore.schema,
            configurations: ModelConfiguration(schema: HistoryStore.schema, url: url, allowsSave: false, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        let saved = try #require(try context.fetch(FetchDescriptor<TestHistoryEntry>()).first)
        HistoryStore.record(entry(1), in: context) // can't be written, stays pending

        // Rows as the list shows them, unsaved ones included.
        func dates() throws -> [Date] { try context.fetch(FetchDescriptor<TestHistoryEntry>()).map(\.date).sorted() }
        #expect(try dates() == [entry(0).date, entry(1).date])

        #expect(!HistoryStore.delete([saved], in: context))
        #expect(try dates() == [entry(0).date, entry(1).date])

        // The same for a row that was never saved.
        let pending = try #require(try context.fetch(FetchDescriptor<TestHistoryEntry>()).first { $0.date == entry(1).date })
        #expect(!HistoryStore.delete([saved, pending], in: context))
        #expect(try dates() == [entry(0).date, entry(1).date])

        #expect(!HistoryStore.deleteAll(in: context))
        #expect(try dates() == [entry(0).date, entry(1).date])

        for row in try context.fetch(FetchDescriptor<TestHistoryEntry>()) {
            #expect(!HistoryStore.rename(row, to: "Attic", in: context))
            #expect(row.placeName == nil)
        }
        #expect(try dates() == [entry(0).date, entry(1).date])

        #expect(!HistoryStore.restore([entry(2)], in: context))
        #expect(try dates() == [entry(0).date, entry(1).date])
        #expect(HistoryHealth.shared.lastError != nil)
    }

    @Test func deleteAllEmptiesTheStore() throws {
        let container = HistoryStore.previewContainer()
        for i in 0..<3 { HistoryStore.record(entry(Double(i)), in: container.mainContext) }
        #expect(HistoryStore.deleteAll(in: container.mainContext))
        #expect(try count(ModelContext(container)) == 0)
    }

    private func temporaryStoreURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "HistoryStoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appending(path: "history.store")
    }

    @Test func migratesAVersionOneStore() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        do {
            let v1 = Schema(versionedSchema: HistorySchemaV1.self)
            let container = try ModelContainer(for: v1, configurations: ModelConfiguration(schema: v1, url: url, cloudKitDatabase: .none))
            let context = ModelContext(container)
            context.insert(HistorySchemaV1.TestHistoryEntry(
                date: Date(timeIntervalSince1970: 1_000_000), downloadMbps: 100, uploadMbps: 50,
                pingMs: 10, jitterMs: 1.5, ispName: "Old ISP", connectionTypeRaw: "wifi"
            ))
            try context.save()
        }
        let container = try HistoryStore.open(at: url)
        let entries = try ModelContext(container).fetch(FetchDescriptor<TestHistoryEntry>())
        #expect(entries.count == 1)
        #expect(entries.first?.jitterMs == 1.5)
        #expect(entries.first?.connectionType == .wifi)
        #expect(entries.first?.downloadLoadedLatencyMs == nil)
        #expect(entries.first?.uploadLoadedLatencyMs == nil)
        #expect(entries.first?.colo == nil)
        #expect(entries.first?.city == nil)
        #expect(entries.first?.bytesTransferred == nil)
        #expect(entries.first?.quality == nil)
    }

    @Test func migratesAVersionTwoStore() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        do {
            let v2 = Schema(versionedSchema: HistorySchemaV2.self)
            let container = try ModelContainer(for: v2, configurations: ModelConfiguration(schema: v2, url: url, cloudKitDatabase: .none))
            let context = ModelContext(container)
            context.insert(HistorySchemaV2.TestHistoryEntry(
                date: Date(timeIntervalSince1970: 1_000_000), downloadMbps: 250, uploadMbps: 50,
                pingMs: 12, jitterMs: nil, ispName: "Legacy ISP", connectionType: .wiredEthernet
            ))
            try context.save()
        }
        let container = try HistoryStore.open(at: url)
        let entries = try ModelContext(container).fetch(FetchDescriptor<TestHistoryEntry>())
        #expect(entries.count == 1)
        #expect(entries.first?.downloadMbps == 250)
        #expect(entries.first?.jitterMs == nil)
        #expect(entries.first?.connectionType == .wiredEthernet)
        #expect(entries.first?.downloadLoadedLatencyMs == nil)
        #expect(entries.first?.uploadLoadedLatencyMs == nil)
        #expect(entries.first?.colo == nil)
        #expect(entries.first?.city == nil)
        #expect(entries.first?.bytesTransferred == nil)
        #expect(entries.first?.quality == nil)
    }

    /// The version in the builds before test modes: its results were all full.
    @Test func migratesAVersionThreeStore() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        do {
            let v3 = Schema(versionedSchema: HistorySchemaV3.self)
            let container = try ModelContainer(for: v3, configurations: ModelConfiguration(schema: v3, url: url, cloudKitDatabase: .none))
            let context = ModelContext(container)
            context.insert(HistorySchemaV3.TestHistoryEntry(
                date: Date(timeIntervalSince1970: 1_000_000), downloadMbps: 250, uploadMbps: 50,
                pingMs: 12, jitterMs: 2, ispName: "Legacy ISP", connectionType: .wifi,
                downloadLoadedLatencyMs: 20, uploadLoadedLatencyMs: 30, colo: "SJC", city: "San Jose", bytesTransferred: 300
            ))
            try context.save()
        }
        let container = try HistoryStore.open(at: url)
        let entries = try ModelContext(container).fetch(FetchDescriptor<TestHistoryEntry>())
        #expect(entries.count == 1)
        #expect(entries.first?.downloadMbps == 250)
        #expect(entries.first?.uploadLoadedLatencyMs == 30)
        #expect(entries.first?.bytesTransferred == 300)
        #expect(entries.first?.testMode == .full)
    }

    /// The version with test modes but no place names.
    @Test func migratesAVersionFourStore() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        do {
            let v4 = Schema(versionedSchema: HistorySchemaV4.self)
            let container = try ModelContainer(for: v4, configurations: ModelConfiguration(schema: v4, url: url, cloudKitDatabase: .none))
            let context = ModelContext(container)
            context.insert(HistorySchemaV4.TestHistoryEntry(
                date: Date(timeIntervalSince1970: 1_000_000), downloadMbps: 250, uploadMbps: 50,
                pingMs: 12, jitterMs: 2, ispName: "Legacy ISP", connectionType: .wifi, testMode: .light
            ))
            try context.save()
        }
        let container = try HistoryStore.open(at: url)
        let entries = try ModelContext(container).fetch(FetchDescriptor<TestHistoryEntry>())
        #expect(entries.count == 1)
        #expect(entries.first?.downloadMbps == 250)
        #expect(entries.first?.testMode == .light)
        #expect(entries.first?.placeName == nil)
    }

    /// The version with place names but no phase testing both directions.
    @Test func migratesAVersionFiveStore() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        do {
            let v5 = Schema(versionedSchema: HistorySchemaV5.self)
            let container = try ModelContainer(for: v5, configurations: ModelConfiguration(schema: v5, url: url, cloudKitDatabase: .none))
            let context = ModelContext(container)
            context.insert(HistorySchemaV5.TestHistoryEntry(
                date: Date(timeIntervalSince1970: 1_000_000), downloadMbps: 250, uploadMbps: 50,
                pingMs: 12, jitterMs: 2, ispName: "Legacy ISP", connectionType: .wifi,
                testMode: .singleConnection, placeName: "Attic"
            ))
            try context.save()
        }
        let container = try HistoryStore.open(at: url)
        let entries = try ModelContext(container).fetch(FetchDescriptor<TestHistoryEntry>())
        #expect(entries.count == 1)
        #expect(entries.first?.downloadMbps == 250)
        #expect(entries.first?.testMode == .singleConnection)
        #expect(entries.first?.placeName == "Attic")
        #expect(entries.first?.testedBothDirections == false)
        #expect(entries.first?.bothDirectionsLoadedLatencyMs == nil)
    }

    @Test func knowsAnUnmeasuredPhaseFromOneThatNeverRan() throws {
        func saved(_ both: BothDirectionsResult?) throws -> (tested: Bool, latencyMs: Double?) {
            let result = TestResult(
                meta: NetworkMeta(), idleLatency: LatencySummary(samples: [10, 10])!,
                download: .zero, downloadLoadedLatency: nil, upload: .zero, uploadLoadedLatency: nil,
                bothDirections: both
            )
            let container = HistoryStore.previewContainer()
            HistoryStore.record(TestHistoryEntry(result: result, connectionType: .wifi).copy(), in: container.mainContext)
            let row = try #require(try container.mainContext.fetch(FetchDescriptor<TestHistoryEntry>()).first)
            return (row.testedBothDirections, row.bothDirectionsLoadedLatencyMs)
        }
        let unmeasured = try saved(BothDirectionsResult(bytes: 1, loadedLatency: nil))
        #expect(unmeasured.tested)
        #expect(unmeasured.latencyMs == nil)
        #expect(try !saved(nil).tested)
    }

    @Test func keepsLatencyInBothDirections() throws {
        let result = TestResult(
            meta: NetworkMeta(),
            idleLatency: LatencySummary(samples: [10, 10])!,
            download: .zero, downloadLoadedLatency: LatencySummary(samples: [20]),
            upload: .zero, uploadLoadedLatency: LatencySummary(samples: [30]),
            bothDirections: BothDirectionsResult(bytes: 123, loadedLatency: LatencySummary(samples: [90]))
        )
        let container = HistoryStore.previewContainer()
        let added = TestHistoryEntry(result: result, connectionType: .wifi)
        #expect(added.copy().bothDirectionsLoadedLatencyMs == 90)
        // The chart compares runs, and most don't have this phase.
        #expect(added.worstLoadedLatencyMs == 30)
        HistoryStore.record(added, in: container.mainContext)
        let saved = try #require(try ModelContext(container).fetch(FetchDescriptor<TestHistoryEntry>()).first)
        #expect(saved.bothDirectionsLoadedLatencyMs == 90)
        #expect(saved.bytesTransferred == 123)
        #expect(saved.quality == result.quality)
        #expect(HistoryCSV.csv([saved]).hasSuffix(",full,,90.0"))
    }

    @Test func renameTrimsSavesAndClears() throws {
        let container = HistoryStore.previewContainer()
        let context = container.mainContext
        let row = entry(0)
        HistoryStore.record(row, in: context)
        func savedName() throws -> String? {
            try ModelContext(container).fetch(FetchDescriptor<TestHistoryEntry>()).first?.placeName
        }
        #expect(HistoryStore.rename(row, to: "  Living room\n", in: context))
        #expect(try savedName() == "Living room")
        #expect(HistoryStore.rename(row, to: String(repeating: "a", count: 500), in: context))
        #expect(try savedName()?.count == HistoryStore.placeNameLimit)
        #expect(HistoryStore.rename(row, to: "   ", in: context))
        #expect(try savedName() == nil)
    }

    @Test func aTypedNameIsTrimmedBeforeItIsCut() {
        let letters = String(repeating: "a", count: HistoryStore.placeNameLimit)
        #expect(HistoryStore.placeName(from: "   \(letters)bc ") == letters)
        #expect(HistoryStore.placeName(from: " \n") == nil)
    }

    @Test func aDeletedRowCannotBeRenamed() throws {
        let container = HistoryStore.previewContainer()
        let row = entry(0)
        HistoryStore.record(row, in: container.mainContext)
        #expect(HistoryStore.delete([row], in: container.mainContext))
        #expect(!HistoryStore.rename(row, to: "Attic", in: container.mainContext))
        #expect(try count(ModelContext(container)) == 0)
    }

    @Test(arguments: TestMode.allCases)
    func keepsTheTestMode(mode: TestMode) throws {
        let container = HistoryStore.previewContainer()
        let added = TestHistoryEntry(downloadMbps: 1, uploadMbps: 1, pingMs: 1, jitterMs: 1, ispName: nil, connectionType: .wifi, testMode: mode)
        #expect(added.copy().testMode == mode)
        HistoryStore.record(added, in: container.mainContext)
        let saved = try ModelContext(container).fetch(FetchDescriptor<TestHistoryEntry>())
        #expect(saved.first?.testMode == mode)
    }

    @Test func storesFullResultDetails() throws {
        let container = HistoryStore.previewContainer()
        let context = container.mainContext
        HistoryStore.record(TestHistoryEntry(
            downloadMbps: 487.3,
            uploadMbps: 92.4,
            pingMs: 11.2,
            jitterMs: 1.4,
            ispName: "Example Fiber",
            connectionType: .wifi,
            downloadLoadedLatencyMs: 21.5,
            uploadLoadedLatencyMs: 27.1,
            colo: "SJC",
            city: "San Jose",
            bytesTransferred: 538_000_000
        ), in: context)
        let saved = try #require(try ModelContext(container).fetch(FetchDescriptor<TestHistoryEntry>()).first)
        #expect(saved.downloadLoadedLatencyMs == 21.5)
        #expect(saved.uploadLoadedLatencyMs == 27.1)
        #expect(saved.colo == "SJC")
        #expect(saved.city == "San Jose")
        #expect(saved.bytesTransferred == 538_000_000)
        #expect(saved.quality != nil)
    }

    @Test func entryKeepsTheWholeResult() throws {
        let result = TestResult(
            date: Date(timeIntervalSince1970: 1_000_000),
            meta: NetworkMeta(colo: "SJC", city: "San Jose", ispName: "Example Fiber"),
            idleLatency: try #require(LatencySummary(samples: [10, 12, 11])),
            download: ThroughputSummary(bytes: 400, durationSeconds: 1, meanMbps: 90, medianMbps: 90, p25Mbps: 90, p75Mbps: 90, p90Mbps: 100),
            downloadLoadedLatency: LatencySummary(samples: [20, 22, 24]),
            upload: ThroughputSummary(bytes: 100, durationSeconds: 1, meanMbps: 40, medianMbps: 40, p25Mbps: 40, p75Mbps: 40, p90Mbps: 50),
            uploadLoadedLatency: LatencySummary(samples: [30, 32, 34])
        )
        let entry = TestHistoryEntry(result: result, connectionType: .wifi)
        #expect(entry.date == result.date)
        #expect(entry.downloadMbps == 100)
        #expect(entry.uploadMbps == 40)
        #expect(entry.pingMs == 11)
        #expect(entry.downloadLoadedLatencyMs == 22)
        #expect(entry.uploadLoadedLatencyMs == 32)
        #expect(entry.colo == "SJC")
        #expect(entry.city == "San Jose")
        #expect(entry.bytesTransferred == 500)
        // Same grades in History as on the result screen.
        #expect(result.quality != nil)
        #expect(entry.quality == result.quality)
    }

    @Test func storesMissingJitter() throws {
        let container = HistoryStore.previewContainer()
        let context = container.mainContext
        HistoryStore.record(TestHistoryEntry(downloadMbps: 1, uploadMbps: 1, pingMs: 1, jitterMs: nil, ispName: nil, connectionType: .wifi), in: context)
        let saved = try ModelContext(container).fetch(FetchDescriptor<TestHistoryEntry>())
        #expect(saved.first?.jitterMs == nil)
    }

    @Test func replacesAnUnreadableStore() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try Data("not a database".utf8).write(to: url)

        let container = try #require(HistoryStore.openRecovering(at: url))
        #expect(HistoryHealth.shared.didResetUnreadableStore)
        // The bad file is kept beside the new store, not deleted.
        #expect(FileManager.default.fileExists(atPath: url.path + ".unreadable"))
        // And the new store works.
        HistoryStore.record(entry(0), in: container.mainContext)
        #expect(try count(ModelContext(container)) == 1)
    }

    /// Writes `entries` to a store at `url` and moves it aside, as an older
    /// build does with a newer build's store.
    private func moveAsideStore(at url: URL, holding entries: [TestHistoryEntry]) throws {
        do {
            let context = ModelContext(try HistoryStore.open(at: url))
            for entry in entries { context.insert(entry) }
            try context.save()
        }
        HistoryStore.moveAside(storeAt: url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(hasCopy(of: url))
    }

    private func hasCopy(of url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path + ".unreadable")
    }

    private func dates(_ container: ModelContainer) throws -> [Double] {
        try ModelContext(container).fetch(FetchDescriptor<TestHistoryEntry>(sortBy: [SortDescriptor(\.date)]))
            .map { $0.date.timeIntervalSince1970 - 1_000_000 }
    }

    @Test func bringsBackHistoryAnOlderBuildMovedAside() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let named = entry(1)
        named.placeName = "Attic"
        try moveAsideStore(at: url, holding: [named, entry(2)])
        // What the older build, a version behind, recorded meanwhile.
        do {
            let v4 = Schema(versionedSchema: HistorySchemaV4.self)
            let context = ModelContext(try ModelContainer(for: v4, configurations: ModelConfiguration(schema: v4, url: url, cloudKitDatabase: .none)))
            context.insert(HistorySchemaV4.TestHistoryEntry(
                date: Date(timeIntervalSince1970: 1_000_003), downloadMbps: 1, uploadMbps: 1,
                pingMs: 1, jitterMs: 1, ispName: nil, connectionType: .wifi
            ))
            try context.save()
        }

        do {
            let container = try #require(HistoryStore.openRecovering(at: url))
            #expect(try dates(container) == [1, 2, 3])
            let names = try ModelContext(container).fetch(FetchDescriptor<TestHistoryEntry>()).compactMap(\.placeName)
            #expect(names == ["Attic"])
            #expect(!hasCopy(of: url))
            HistoryStore.deleteAll(in: container.mainContext)
        }
        // The copy is used once, so results deleted since don't return.
        let reopened = try #require(HistoryStore.openRecovering(at: url))
        #expect(try dates(reopened) == [])
    }

    /// The newest rows can still be in SQLite's "-wal" file.
    @Test func bringsBackRowsStillInTheWriteAheadLog() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let source = url.deletingLastPathComponent().appending(path: "source.store")
        // Copied while open, since closing the store empties the log.
        let open = try HistoryStore.open(at: source)
        HistoryStore.record(entry(1), in: open.mainContext)
        for suffix in ["", "-shm", "-wal"] {
            try FileManager.default.copyItem(atPath: source.path + suffix, toPath: url.path + suffix + ".unreadable")
        }
        let log = try FileManager.default.attributesOfItem(atPath: url.path + "-wal.unreadable")
        #expect(try #require(log[.size] as? Int) > 0)

        let container = try #require(HistoryStore.openRecovering(at: url))
        #expect(try dates(container) == [1])
        #expect(!FileManager.default.fileExists(atPath: url.path + "-wal.unreadable"))
        withExtendedLifetime(open) {}
    }

    /// As after being interrupted between saving and removing the copy.
    @Test func addsNoResultTwice() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try moveAsideStore(at: url, holding: [entry(1), entry(2)])
        do {
            let container = try HistoryStore.open(at: url)
            HistoryStore.record(entry(2), in: container.mainContext)
        }
        let container = try #require(HistoryStore.openRecovering(at: url))
        #expect(try dates(container) == [1, 2])
    }

    @Test func broughtBackHistoryKeepsToTheLimit() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let limit = HistoryStore.retentionLimit
        try moveAsideStore(at: url, holding: (0..<limit).map { entry(Double($0)) })
        do {
            let context = ModelContext(try HistoryStore.open(at: url))
            for offset in limit..<(limit + 5) { context.insert(entry(Double(offset))) }
            try context.save()
        }
        let container = try #require(HistoryStore.openRecovering(at: url))
        #expect(try dates(container) == (5..<(limit + 5)).map(Double.init))
    }

    @Test func leavesADamagedCopyAlone() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let damaged = Data("not a database".utf8)
        let copy = URL(fileURLWithPath: url.path + ".unreadable")
        try damaged.write(to: copy)
        do {
            let container = try HistoryStore.open(at: url)
            HistoryStore.record(entry(1), in: container.mainContext)
        }
        let container = try #require(HistoryStore.openRecovering(at: url))
        #expect(try dates(container) == [1])
        #expect(try Data(contentsOf: copy) == damaged)
    }

    /// A store that fails must not cost the results in an earlier copy.
    @Test func bringsBackACopyWhenTheStoreIsDamagedToo() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try moveAsideStore(at: url, holding: [entry(1)])
        let damaged = Data("not a database".utf8)
        try damaged.write(to: url)

        let container = try #require(HistoryStore.openRecovering(at: url))
        #expect(try dates(container) == [1])
        #expect(!hasCopy(of: url))
        #expect(try Data(contentsOf: URL(fileURLWithPath: url.path + ".unreadable2")) == damaged)
        #expect(HistoryHealth.shared.didResetUnreadableStore)
    }

    /// The earlier copy may be from a newer build, which can still read it.
    @Test func keepsAnUnreadableCopyWhenTheStoreIsDamagedToo() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let copies = [".unreadable", ".unreadable2"].map { URL(fileURLWithPath: url.path + $0) }
        try Data("first".utf8).write(to: copies[0])
        for damaged in ["second", "third"] {
            try Data(damaged.utf8).write(to: url)
            let container = try #require(HistoryStore.openRecovering(at: url))
            #expect(try dates(container) == [])
            #expect(try copies.map { try String(contentsOf: $0, encoding: .utf8) } == ["first", damaged])
            withExtendedLifetime(container) {}
        }
    }

    @Test func bringsBackBothCopies() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try moveAsideStore(at: url, holding: [entry(1)])
        try moveAsideStore(at: url, holding: [entry(2)])
        #expect(FileManager.default.fileExists(atPath: url.path + ".unreadable2"))
        let container = try #require(HistoryStore.openRecovering(at: url))
        #expect(try dates(container) == [1, 2])
        #expect(!hasCopy(of: url))
        #expect(!FileManager.default.fileExists(atPath: url.path + ".unreadable2"))
    }

    /// Results that couldn't be saved must not show, or deleting one would
    /// last only until the copy is read again.
    @Test func keepsTheCopyWhenItsResultsCannotBeSaved() throws {
        let url = try temporaryStoreURL()
        defer {
            HistoryHealth.shared.lastError = nil
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        let limit = HistoryStore.retentionLimit
        try moveAsideStore(at: url, holding: [entry(Double(limit))])
        do {
            let context = ModelContext(try HistoryStore.open(at: url))
            for offset in 0..<limit { context.insert(entry(Double(offset))) }
            try context.save()
        }
        do {
            let readOnly = try ModelContainer(
                for: HistoryStore.schema,
                configurations: ModelConfiguration(schema: HistoryStore.schema, url: url, allowsSave: false, cloudKitDatabase: .none)
            )
            HistoryStore.bringBackCopies(of: url, into: readOnly.mainContext)
            #expect(hasCopy(of: url))
            #expect(HistoryHealth.shared.lastError != nil)
            // As it was: the new one isn't in, and the oldest isn't out.
            let shown = try readOnly.mainContext.fetch(FetchDescriptor<TestHistoryEntry>()).map(\.date).sorted()
            #expect(shown == (0..<limit).map { entry(Double($0)).date })
        }
        let container = try #require(HistoryStore.openRecovering(at: url))
        #expect(try dates(container) == (1...limit).map(Double.init))
        #expect(!hasCopy(of: url))
    }

    @Test func deleteAllAlsoDeletesTheCopies() throws {
        let url = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try HistoryStore.open(at: url)
        for name in [".unreadable", "-wal.unreadable", ".unreadable2"] {
            try Data("not a database".utf8).write(to: URL(fileURLWithPath: url.path + name))
        }
        HistoryStore.record(entry(1), in: container.mainContext)
        #expect(HistoryStore.deleteAll(in: container.mainContext))
        let left = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        #expect(left.filter { $0.contains("unreadable") } == [])
        #expect(try dates(container) == [])
    }
}
