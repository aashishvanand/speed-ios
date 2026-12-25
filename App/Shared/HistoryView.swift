import SwiftUI
import SwiftData
import CFSpeedKit

struct HistoryView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \TestHistoryEntry.date, order: .reverse) private var entries: [TestHistoryEntry]
    @State private var confirmingClearAll = false
    /// The CSV of every entry, on disk, so the share sheet can hand the
    /// system a real file. Rewritten whenever a row is added or removed.
    @State private var exportURL: URL?
    /// Copies of the rows just deleted, while the undo banner is up.
    @State private var undoableEntries: [TestHistoryEntry] = []
    @State private var failedUndos = 0
    // Kept in the app's settings, so filters survive closing History.
    @AppStorage("historyConnection", store: ScreenshotDemo.settings) private var filterConnection: ConnectionType?
    @AppStorage("historyISP", store: ScreenshotDemo.settings) private var filterISP: String?
    @AppStorage("historyTestType", store: ScreenshotDemo.settings) private var filterTestMode: TestMode?
    #if !os(tvOS)
    @State private var chartMetric = HistoryChart.Metric.speed
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControlEnabled
    private let health = HistoryHealth.shared

    var body: some View {
        NavigationStack {
            Group {
                if entries.isEmpty {
                    ContentUnavailableView(
                        "No Results Yet",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("Run a speed test to see your history here.")
                    )
                } else {
                    let shown = entries.filter(filter.matches)
                    List {
                        Section {
                            if !shown.isEmpty { charts(shown) }
                            #if !os(tvOS)
                            filterMenu
                            #endif
                        }
                        Section {
                            if shown.isEmpty { noMatches }
                            ForEach(shown) { entry in
                                NavigationLink {
                                    HistoryDetailView(entry: entry)
                                } label: {
                                    row(entry)
                                }
                                #if !os(tvOS)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        delete(entry)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                                #else
                                // tvOS has no swipe, and `.onDelete` needs
                                // edit mode; a long press on the remote
                                // opens this menu.
                                .contextMenu {
                                    Button(role: .destructive) {
                                        delete(entry)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                                #endif
                            }
                        } footer: {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Only your latest \(HistoryStore.retentionLimit) results are kept. Older ones are removed automatically.")
                                aboutFooter
                            }
                        }
                    }
                }
            }
            #if os(tvOS)
            // Full screen on tvOS; rows stretched across a whole TV would
            // put the date a long way from the connection it belongs to.
            .frame(maxWidth: 1200)
            .frame(maxWidth: .infinity)
            #endif
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    #if os(tvOS)
                    // tvOS crushes a nav-bar title between Done and Clear
                    // All down to "•••", so the title lives in the content.
                    Text("History")
                        .font(.title.bold())
                        .frame(maxWidth: .infinity)
                        // Beside the title for the same reason, and not in
                        // the list, where it would take the first focus from
                        // the newest result.
                        .overlay(alignment: .trailing) {
                            if !entries.isEmpty { filterMenu }
                        }
                        .frame(maxWidth: 1200)
                        .padding(.bottom, 12)
                    #endif
                    healthBanner
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { undoBanner }
            .task(id: UndoExpiry(pending: undoableEntries.count, failedUndos: failedUndos, waits: undoWaitsForUser)) { await expireUndo() }
            #if !os(tvOS)
            .navigationTitle("History")
            #endif
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if !entries.isEmpty {
                    ToolbarItem(placement: .destructiveAction) {
                        Button("Clear All", role: .destructive) { confirmingClearAll = true }
                    }
                    #if !os(tvOS)
                    // tvOS has no share sheet to hand a file to.
                    if let exportURL {
                        ToolbarItem(placement: .primaryAction) {
                            ShareLink("Export", item: exportURL)
                        }
                    }
                    #endif
                }
            }
            .confirmationDialog(
                "Delete all \(entries.count) results?",
                isPresented: $confirmingClearAll,
                titleVisibility: .visible
            ) {
                Button("Delete All", role: .destructive) { clearAll() }
                Button("Cancel", role: .cancel) {}
            } message: {
                if filter.isActive {
                    Text("This includes results hidden by the filter. This can't be undone.")
                } else {
                    Text("This can't be undone.")
                }
            }
            #if !os(tvOS)
            // The rows themselves and their names, not their count: at the retention limit a
            // new result replaces the oldest and the count stays the same.
            .task(id: entries.map { ExportedRow(id: $0.persistentModelID, placeName: $0.placeName) }) {
                guard !entries.isEmpty else {
                    // Clear All shouldn't leave the results behind in a file.
                    removeCSVFile(named: historyCSVName)
                    removeCSVFile(named: resultCSVName)
                    exportURL = nil
                    return
                }
                exportURL = try? writeCSVFile(named: historyCSVName, HistoryCSV.csv(entries))
            }
            #endif
        }
        #if !os(tvOS)
        // The result it was for may since have made way for a newer one.
        .onAppear { removeCSVFile(named: resultCSVName) }
        #endif
        #if os(tvOS)
        // A tvOS full-screen cover is see-through; without this the result
        // screen reads through the rows.
        .background(Color.black.ignoresSafeArea())
        #endif
    }

    /// What can change about the export while History is open.
    private struct ExportedRow: Equatable {
        var id: PersistentIdentifier
        var placeName: String?
    }

    // MARK: Chart and filters

    @ViewBuilder
    private func charts(_ shown: [TestHistoryEntry]) -> some View {
        #if os(tvOS)
        // Room for both, which saves a control to reach with the remote.
        HStack(spacing: 48) {
            ForEach(HistoryChart.Metric.allCases, id: \.self) { metric in
                VStack(alignment: .leading, spacing: 12) {
                    Text(metric.name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    HistoryChart(entries: shown, metric: metric)
                }
            }
        }
        #else
        VStack(spacing: 12) {
            Picker("Chart", selection: $chartMetric) {
                ForEach(HistoryChart.Metric.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            HistoryChart(entries: shown, metric: chartMetric)
        }
        .padding(.vertical, 4)
        #endif
    }

    private var filter: HistoryFilter {
        HistoryFilter(connection: filterConnection, isp: filterISP, testMode: filterTestMode)
    }

    private func clearFilter() {
        filterConnection = nil
        filterISP = nil
        filterTestMode = nil
    }

    private var filterMenu: some View {
        Menu {
            Group {
                Picker("Connection", selection: $filterConnection) {
                    Text("Any Connection").tag(ConnectionType?.none)
                    ForEach(connectionChoices, id: \.self) { Text($0.displayName).tag(ConnectionType?.some($0)) }
                }
                Picker("Network", selection: $filterISP) {
                    Text("Any Network").tag(String?.none)
                    ForEach(ispChoices, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                Picker("Test Type", selection: $filterTestMode) {
                    Text("Any Test Type").tag(TestMode?.none)
                    ForEach(testModeChoices, id: \.self) { Text(testTypeText($0)).tag(TestMode?.some($0)) }
                }
            }
            // A submenu each, rather than every choice in one long list.
            .pickerStyle(.menu)
            if filter.isActive {
                Button("Show All Results", action: clearFilter)
            }
        } label: {
            #if os(iOS)
            // The whole row opens the menu, not just the words in it.
            // Stacked at sizes too large for one line.
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Filter", systemImage: "line.3.horizontal.decrease")
                        Text(filterText).foregroundStyle(Color.secondary)
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack {
                        Label("Filter", systemImage: "line.3.horizontal.decrease")
                        Spacer()
                        Text(filterText)
                            .foregroundStyle(Color.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }
            .contentShape(.rect)
            #else
            Label("Filter: \(filterText)", systemImage: "line.3.horizontal.decrease")
            #endif
        }
    }

    private var filterText: String {
        let parts = [filterConnection?.displayName, filterISP, filterTestMode.map(testTypeText)].compactMap { $0 }
        return parts.isEmpty ? String(localized: "All Results") : parts.joined(separator: ", ")
    }

    // What the saved results contain, plus the current choice: its last
    // result may be gone, and it still has to show as selected.
    private var connectionChoices: [ConnectionType] {
        Set(entries.map(\.connectionType) + [filterConnection].compactMap { $0 }).sorted { $0.displayName < $1.displayName }
    }

    private var ispChoices: [String] {
        Set((entries.map(\.ispName) + [filterISP]).compactMap { $0 }.filter { !$0.isEmpty }).sorted()
    }

    private var testModeChoices: [TestMode] {
        let present = Set(entries.map(\.testMode) + [filterTestMode].compactMap { $0 })
        return TestMode.allCases.filter(present.contains)
    }

    private var noMatches: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No results match the filter.")
                .foregroundStyle(.secondary)
            Button("Show All Results", action: clearFilter)
        }
    }

    /// Edge Speed borrows Cloudflare's name and colour, so say plainly that
    /// it isn't theirs, next to where the data goes.
    private var aboutFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Edge Speed is an independent app. It isn't affiliated with or endorsed by Cloudflare. Tests run against speed.cloudflare.com, which receives your IP address and the measurements.")
            #if !os(tvOS)
            Link("Privacy Policy", destination: Self.privacyPolicyURL)
            #else
            Text("Privacy policy: \(Self.privacyPolicyURL.absoluteString)")
            #endif
        }
    }

    // A static literal, so it can't fail.
    private static let privacyPolicyURL = URL(string: "https://speed-ios-website.aashishvanand.workers.dev/privacy")!

    /// Persistence problems are otherwise only in the log, where nobody whose
    /// results are going missing will ever see them.
    @ViewBuilder
    private var healthBanner: some View {
        if let message = healthMessage {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.yellow.opacity(0.15), in: .rect(cornerRadius: 12))
                .padding(.horizontal)
                .padding(.bottom, 8)
        }
    }

    private var healthMessage: String? {
        if health.isUsingTemporaryStore {
            return "History couldn't be opened, so results are only kept until the app quits."
        }
        if health.didResetUnreadableStore {
            return "Your earlier history couldn't be read, so it was reset."
        }
        if let error = health.lastError {
            return "Couldn't save history: \(error)"
        }
        return nil
    }

    private func row(_ entry: TestHistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let name = entry.placeName {
                Text(name).font(.headline)
            }

            // Connection and date side by side, stacked at large text sizes
            // rather than breaking words like "Ethernet" mid-word.
            ViewThatFits(in: .horizontal) {
                HStack {
                    connectionLabel(entry).fixedSize()
                    Spacer()
                    dateText(entry).fixedSize()
                }
                VStack(alignment: .leading, spacing: 2) {
                    connectionLabel(entry)
                    dateText(entry).fixedSize(horizontal: false, vertical: true)
                }
            }

            // Side by side when they fit, stacked at large text sizes.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { metrics(entry) }
                VStack(alignment: .leading, spacing: 4) { metrics(entry, fixed: false) }
            }

            if entry.testMode != .full {
                Text(testTypeText(entry.testMode))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            if let isp = entry.ispName, !isp.isEmpty {
                Text(isp)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func metrics(_ entry: TestHistoryEntry, fixed: Bool = true) -> some View {
        metric(icon: "arrow.down.circle", name: "Download", value: SpeedFormat.text(entry.downloadMbps), fixed: fixed)
        metric(icon: "arrow.up.circle", name: "Upload", value: SpeedFormat.text(entry.uploadMbps), fixed: fixed)
        metric(icon: "timer", name: "Latency", value: SpeedFormat.milliseconds(entry.pingMs), fixed: fixed)
        if let jitter = entry.jitterMs {
            metric(icon: "waveform.path", name: "Jitter", value: SpeedFormat.milliseconds(jitter, fractionDigits: 1), fixed: fixed)
        }
    }

    private func connectionLabel(_ entry: TestHistoryEntry) -> some View {
        HStack(spacing: 6) {
            Image(systemName: connectionIcon(entry.connectionType))
            Text(entry.connectionType.displayName)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
    }

    private func dateText(_ entry: TestHistoryEntry) -> some View {
        Text(entry.date, format: .dateTime.month().day().year().hour().minute())
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func metric(icon: String, name: String, value: String, fixed: Bool) -> some View {
        // Plain HStack rather than Label: fixed at its ideal size so a value
        // like "2.45 Gbps" never wraps mid-value. If the row is too narrow,
        // ViewThatFits falls back to the stacked layout instead.
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(.tint)
            Text(value)
        }
        .font(.subheadline.weight(.medium))
        .monospacedDigit()
        // Stacked rows (the last resort) may wrap rather than overflow.
        .fixedSize(horizontal: fixed, vertical: fixed)
        // The icon alone means nothing to VoiceOver: "Download, 100 Mbps".
        .accessibilityElement(children: .ignore)
        .accessibilityLabelAndValue(name, value)
    }

    private func connectionIcon(_ type: ConnectionType) -> String {
        switch type {
        case .wifi: return "wifi"
        case .cellular: return "antenna.radiowaves.left.and.right"
        case .wiredEthernet: return "cable.connector"
        case .other, .unknown: return "network"
        }
    }

    /// Deletes in quick succession share one banner, and one Undo.
    @ViewBuilder
    private var undoBanner: some View {
        if !undoableEntries.isEmpty {
            HStack(spacing: 16) {
                Text("\(undoableEntries.count) results deleted")
                    .font(.subheadline)
                Spacer(minLength: 0)
                Button("Undo", action: undoDelete)
                    .font(.subheadline.weight(.semibold))
                    #if !os(tvOS)
                    .buttonStyle(.borderless)
                    #endif
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .glassEffect(.regular, in: .rect(cornerRadius: 20))
            .frame(maxWidth: 560)
            .padding(.horizontal)
            .padding(.bottom, 8)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func delete(_ entry: TestHistoryEntry) {
        let copy = entry.copy()
        let deleted = withAnimation {
            guard HistoryStore.delete([entry], in: modelContext) else { return false }
            undoableEntries.append(copy)
            return true
        }
        // The health banner says why a delete didn't save.
        guard deleted else { return }
        #if !os(tvOS)
        // It may be the one last exported on its own.
        removeCSVFile(named: resultCSVName)
        #endif
        AccessibilityNotification.Announcement(String(localized: "Result deleted. Undo is available.")).post()
    }

    private func undoDelete() {
        withAnimation {
            // If it can't be saved, the banner stays up for another try.
            if HistoryStore.restore(undoableEntries, in: modelContext) {
                undoableEntries = []
            } else {
                failedUndos += 1
            }
        }
    }

    /// Restarts the wait on each delete or failed undo, and when `undoWaitsForUser` changes.
    private struct UndoExpiry: Equatable {
        var pending: Int
        var failedUndos: Int
        var waits: Bool
    }

    /// With VoiceOver or Switch Control, reaching the button can take longer
    /// than any timeout.
    private var undoWaitsForUser: Bool { voiceOverEnabled || switchControlEnabled }

    /// Takes the banner down after a few seconds.
    private func expireUndo() async {
        guard !undoableEntries.isEmpty, !undoWaitsForUser else { return }
        do { try await Task.sleep(for: .seconds(6)) } catch { return }
        withAnimation { undoableEntries = [] }
    }

    private func clearAll() {
        // If the clear can't be saved, earlier deletes can still be undone.
        guard HistoryStore.deleteAll(in: modelContext) else { return }
        undoableEntries = []
        // Or it would hide the next result if that is on another network.
        clearFilter()
    }
}

/// One saved result at reading size: every stored metric, the network it ran
/// on, and — everywhere but tvOS, which has no share sheet — this row as a
/// CSV file of its own.
private struct HistoryDetailView: View {
    let entry: TestHistoryEntry
    @Environment(\.modelContext) private var modelContext
    @State private var name = ""
    @FocusState private var nameFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    /// Kept up to date with the name; the share sheet hands this file over.
    @State private var exportURL: URL?
    #if !os(tvOS)
    @State private var shareCardData: ShareCardData?
    #endif

    var body: some View {
        List {
            Section {
                TextField("Name", text: $name, prompt: Text("Such as Living room"))
                    .focused($nameFocused)
                    .submitLabel(.done)
                    .onSubmit(saveName)
            } header: {
                Text("Name")
            } footer: {
                Text("Optional. Stored on this device only.")
            }
            Section("Measurements") {
                metricRow("Download", icon: "arrow.down.circle", value: SpeedFormat.text(entry.downloadMbps))
                metricRow("Upload", icon: "arrow.up.circle", value: SpeedFormat.text(entry.uploadMbps))
                metricRow("Idle Latency", icon: "timer", value: SpeedFormat.milliseconds(entry.pingMs))
                optionalMetricRow(String(localized: "During download"), icon: "arrow.down.to.line", value: entry.downloadLoadedLatencyMs.map { SpeedFormat.milliseconds($0, fractionDigits: 1) })
                optionalMetricRow(String(localized: "During upload"), icon: "arrow.up.to.line", value: entry.uploadLoadedLatencyMs.map { SpeedFormat.milliseconds($0, fractionDigits: 1) })
                // Only for runs that tested it, unlike the rows every run has.
                if entry.testedBothDirections {
                    optionalMetricRow(String(localized: "During both"), icon: "arrow.up.arrow.down", value: entry.bothDirectionsLoadedLatencyMs.map { SpeedFormat.milliseconds($0, fractionDigits: 1) })
                }
                optionalMetricRow(String(localized: "Jitter"), icon: "waveform.path", value: entry.jitterMs.map { SpeedFormat.milliseconds($0, fractionDigits: 1) })
                optionalMetricRow(String(localized: "Data Used"), icon: "externaldrive", value: entry.bytesTransferred.map { SpeedFormat.bytes(UInt64(max(0, $0))) })
            }
            Section("Network Quality") {
                if let quality = entry.quality {
                    gradeRow(String(localized: "Video Streaming"), grade: quality.videoStreaming)
                    gradeRow(String(localized: "Online Gaming"), grade: quality.onlineGaming)
                    gradeRow(String(localized: "Video Chatting"), grade: quality.videoChatting)
                } else {
                    LabeledContent {
                        Text("Not measured")
                            .foregroundStyle(.secondary)
                    } label: {
                        Text("Quality grades")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                LabeledContent("Test Type", value: entry.testMode.displayName)
            } footer: {
                if entry.testMode == .light {
                    Text("A light test uses little data, so fast connections may read lower.")
                }
            }
            Section("Network") {
                LabeledContent("Connection", value: entry.connectionType.displayName)
                if let server = serverLocationText {
                    LabeledContent("Server", value: server)
                } else {
                    LabeledContent {
                        Text("Not measured")
                            .foregroundStyle(.secondary)
                    } label: {
                        Text("Server")
                    }
                }
                if let isp = entry.ispName, !isp.isEmpty {
                    LabeledContent("Network", value: isp)
                }
                LabeledContent("Date", value: entry.date.formatted(date: .long, time: .shortened))
            }
        }
        .onAppear { name = entry.placeName ?? "" }
        .onChange(of: nameFocused) { _, focused in
            if !focused { saveName() }
        }
        .onDisappear(perform: saveName)
        .navigationTitle("Result")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if !os(tvOS)
        // From the field, not the saved name: Export doesn't take the focus
        // away, so the name can still be unsaved when it is tapped.
        .onChange(of: name, initial: true) {
            // A finished test can prune the row while this is open.
            guard entry.modelContext != nil, !entry.isDeleted else { return }
            let row = entry.copy()
            row.placeName = HistoryStore.placeName(from: name)
            exportURL = try? writeCSVFile(named: resultCSVName, HistoryCSV.csv([row]))
        }
        .sheet(item: $shareCardData) { data in
            ShareResultSheet(data: data)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    shareCardData = ShareCardData(entry: entry)
                } label: {
                    Label("Share Image", systemImage: "photo")
                }
                .accessibilityLabel("Share result as image")
            }
            if let exportURL {
                ToolbarItem(placement: .primaryAction) {
                    ShareLink("Export", item: exportURL)
                }
            }
        }
        #endif
    }

    /// If it can't be saved, History's banner says why.
    private func saveName() {
        guard HistoryStore.rename(entry, to: name, in: modelContext) else { return }
        // What was kept: trimmed, and cut if it was too long.
        name = entry.placeName ?? ""
    }

    private var serverLocationText: String? {
        switch (entry.city, entry.colo) {
        case let (city?, colo?) where !city.isEmpty && !colo.isEmpty: return "\(city) (\(colo))"
        case let (city?, _) where !city.isEmpty: return city
        case let (_, colo?) where !colo.isEmpty: return colo
        default: return nil
        }
    }

    private func metricRow(_ name: String, icon: String, value: String) -> some View {
        LabeledContent {
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
        } label: {
            Label(name, systemImage: icon)
                .foregroundStyle(.secondary)
        }
    }

    private func gradeRow(_ name: String, grade: QualityGrade) -> some View {
        LabeledContent(name) {
            Text(grade.rawValue)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(grade.textColor(scheme: colorScheme, contrast: colorSchemeContrast))
        }
    }

    /// Missing measurements (such as jitter from a single probe or fields
    /// absent in migrated rows) read as "Not measured", never as 0.
    @ViewBuilder
    private func optionalMetricRow(_ name: String, icon: String, value: String?) -> some View {
        if let value {
            metricRow(name, icon: icon, value: value)
        } else {
            LabeledContent {
                Text("Not measured")
                    .foregroundStyle(.secondary)
            } label: {
                Label(name, systemImage: icon)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Names a test that isn't a full one, wherever its speeds are shown.
func testTypeText(_ mode: TestMode) -> String {
    switch mode {
    case .full: return String(localized: "Full test")
    case .light: return String(localized: "Light test")
    case .singleConnection: return String(localized: "Single connection")
    }
}

// MARK: - CSV export

private let historyCSVName = "Edge Speed History.csv"
private let resultCSVName = "Edge Speed Result.csv"

private func removeCSVFile(named filename: String) {
    try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(filename))
}

/// Writes `csv` to a temporary file and returns its URL, so `ShareLink` can
/// hand the system a real `.csv` rather than raw text. If that fails, the
/// earlier file goes too: it can hold results deleted since.
private func writeCSVFile(named filename: String, _ csv: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
    guard let data = csv.data(using: .utf8) else {
        throw CocoaError(.fileWriteUnknown)
    }
    do {
        try data.write(to: url, options: .atomic)
    } catch {
        removeCSVFile(named: filename)
        throw error
    }
    return url
}

#Preview {
    HistoryView()
        .modelContainer(HistoryStore.previewContainer())
}
