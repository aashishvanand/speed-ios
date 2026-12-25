import SwiftUI
import SwiftData
#if !os(tvOS)
import MapKit
#endif
import CFSpeedKit

struct SpeedTestView: View {
    @State private var runner = SpeedTestRunner()
    @State private var connectivity = ConnectivityMonitor()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showHistory = false
    #if os(macOS)
    /// Held while a test runs; see `onChange(of: runner.isRunning)`.
    @State private var runActivity: (any NSObjectProtocol)?
    #endif
    #if !os(tvOS)
    @State private var shareCardData: ShareCardData?
    #endif
    /// Whether a test starts by itself: on launch, on return from the
    /// background, and when the network comes back after a dropped run. A
    /// full test moves about a gigabyte each way at 1 Gbps, so
    /// people on capped plans the OS can't see (home, satellite, a phone
    /// hotspot that isn't flagged as one) can turn that off.
    @AppStorage("startsAutomatically") private var startsAutomatically = true
    /// The kind of test the button and automatic starts run.
    @AppStorage("testMode") private var testMode = TestMode.full
    /// Whether those tests add the phase that downloads and uploads at once.
    /// Off by default, because it adds 8 s and as much data again.
    @AppStorage("testsBothDirections") private var testsBothDirections = false
    /// Whether those tests also measure latency over IPv4 and over IPv6. Off
    /// by default: it can add up to 4 s, and few people need it.
    @AppStorage("comparesIPVersions") private var comparesIPVersions = false
    /// A full test on a link the OS flags as costing money or being kept
    /// down (cellular, a hotspot, Low Data Mode) moves as much data as the
    /// link can carry. Auto-start already refuses those links; this is the
    /// same caution for the deliberate tap, and anyone on a plan where the
    /// data doesn't matter can turn it off.
    @AppStorage("warnsBeforeMeteredTest") private var warnsBeforeMeteredTest = true
    /// Optional ISP plan speeds in Mbps, stored on the device only. Zero means
    /// unset, leaving the result screen unchanged.
    @AppStorage("planDownloadMbps") private var planDownloadMbps: Double = 0
    @AppStorage("planUploadMbps") private var planUploadMbps: Double = 0
    @State private var showPlanSettings = false
    /// A manual tap parked on the metered-link confirmation.
    @State private var confirmingMeteredStart = false
    /// Set once the person has read the privacy notice, which comes before
    /// the first test, automatic or not: as on speed.cloudflare.com, running
    /// a test shares their IP address with Cloudflare.
    @AppStorage("acknowledgedSpeedTestPrivacy") private var acknowledgedPrivacy = false
    /// The privacy notice on screen, and why it was opened.
    @State private var privacyNotice: PrivacyNoticeReason?
    /// What to do once the notice has closed after Continue. Run from the
    /// sheet's `onDismiss`, so a metered-link confirmation never tries to
    /// present while the sheet is still going away.
    @State private var startAfterPrivacyNotice: PrivacyNoticeReason?
    /// The control was used while the notice for an automatic start was up, so
    /// Continue starts a test the way a tap does, even on a metered link.
    @State private var controlUsedDuringNotice = false
    /// Shown only on request: a TV in a shared room and screen shares
    /// shouldn't put the address on display.
    @State private var revealsIP = false
    /// The launch-time automatic run is attempted once per launch, as soon as
    /// the network path is known.
    @State private var didConsiderAutoStart = false
    /// The kind of run cut short by backgrounding, to pick back up on return.
    @State private var interruptedRun: (mode: TestMode, bothDirections: Bool, comparingIPVersions: Bool)?
    /// Width of the scrollable area, which decides between one and two columns.
    @State private var availableWidth: CGFloat = 0
    /// Height of the header, so the second column's cards can start level
    /// with the hero card whatever the platform's fonts or text size.
    @State private var headerHeight: CGFloat = 0
    /// tvOS: lets the action button, not History in the top corner, take
    /// focus when the screen opens.
    @Namespace private var focusNamespace
    #if os(tvOS)
    /// Width of History and Options, which the header beside them stays clear of.
    @State private var cornerButtonsWidth: CGFloat = 0
    #endif

    var body: some View {
        NavigationStack {
            ZStack {
                backgroundGradient

                ScrollView {
                    Group {
                        #if os(tvOS)
                        tvLayout
                        #else
                        if usesTwoColumns, let result = runner.result {
                            // Wide screens (an unfolded iPhone Duo, iPad in
                            // landscape, a stretched Mac window): results
                            // beside the numbers rather than below the fold.
                            HStack(alignment: .top, spacing: 24) {
                                // Each column keeps its natural height. An
                                // HStack offers both columns the taller one's
                                // height, which the graphs would stretch to fill.
                                VStack(spacing: 28) { primaryColumn }
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: 560)
                                VStack(spacing: 28) { resultSections(result) }
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: 560)
                                    // Line the cards up with the hero card,
                                    // not with the header above it.
                                    .padding(.top, headerHeight + 28)
                            }
                            .frame(maxWidth: 1144)
                        } else {
                            VStack(spacing: 28) {
                                primaryColumn
                                if let result = runner.result {
                                    resultSections(result)
                                }
                            }
                            // Readable line lengths on iPad and wide Mac windows.
                            .frame(maxWidth: 640)
                        }
                        #endif
                    }
                    .frame(maxWidth: .infinity)
                    .padding(20)
                    .padding(.top, 12)
                }
                // Screenshot mode's "details" scene opens on the cards below the fold.
                .defaultScrollAnchor(ScreenshotDemo.scene == .details ? .bottom : .top)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { width in
                    availableWidth = width
                }
            }
            #if !os(tvOS)
            // tvOS squeezes nav-bar labels to "Hi…ry" and "O…ns", so there
            // the buttons sit in the page itself (see `tvLayout`).
            .toolbar {
                if let result = runner.result {
                    ToolbarItem(placement: historyButtonPlacement) {
                        Button {
                            shareCardData = ShareCardData(result: result)
                        } label: {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                        .accessibilityLabel("Share result as image")
                    }
                }
                ToolbarItem(placement: historyButtonPlacement) { historyButton }
                ToolbarItem(placement: historyButtonPlacement) { optionsMenu }
            }
            #endif
            #if os(tvOS)
            // A tvOS sheet is a narrow glass card the result screen shows
            // through; full screen gives every row its numbers side by side.
            .fullScreenCover(isPresented: $showHistory) {
                HistoryView()
            }
            #else
            .sheet(isPresented: $showHistory, onDismiss: startIfRequested) {
                HistoryView()
                    #if os(macOS)
                    // A List has no ideal size, so without this the sheet
                    // opens at whatever minimum macOS picks.
                    .frame(minWidth: 460, idealWidth: 520, minHeight: 480, idealHeight: 600)
                    #endif
            }
            #endif
            .confirmationDialog(
                "This network may be metered",
                isPresented: $confirmingMeteredStart,
                titleVisibility: .visible
            ) {
                Button("Light Test") { runner.start(mode: .light, comparingIPVersions: comparesIPVersions) }
                switch testMode {
                case .full: Button("Full Test") { startChosenTest() }
                case .singleConnection: Button("Single Connection Test") { startChosenTest() }
                case .light: EmptyView()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if testMode == .light {
                    Text("A light test uses at most \(Self.lightTestLimit) each way.")
                } else if testsBothDirections {
                    Text("A light test uses at most \(Self.lightTestLimit) each way. Other tests move as much data as this link can carry for about 24 seconds: about 2 GB each way at 1 Gbps, far less at typical cellular speeds.")
                } else {
                    Text("A light test uses at most \(Self.lightTestLimit) each way. Other tests move as much data as this link can carry for about 16 seconds: about 1 GB each way at 1 Gbps, far less at typical cellular speeds.")
                }
            }
            .sheet(item: $privacyNotice, onDismiss: continueAfterPrivacyNotice) { reason in
                PrivacyNoticeView(asksToContinue: reason != .review) {
                    acknowledgedPrivacy = true
                    startAfterPrivacyNotice = controlUsedDuringNotice ? .beforeManualStart : reason
                    privacyNotice = nil
                } onClose: {
                    privacyNotice = nil
                }
                #if os(macOS)
                .frame(width: 480)
                .frame(minHeight: 420)
                #endif
            }
            #if !os(tvOS)
            .sheet(item: $shareCardData, onDismiss: startIfRequested) { data in
                ShareResultSheet(data: data)
            }
            #endif
            .sheet(isPresented: $showPlanSettings, onDismiss: startIfRequested) {
                PlanSpeedSettingsView(
                    downloadMbps: $planDownloadMbps,
                    uploadMbps: $planUploadMbps
                )
                #if os(macOS)
                .frame(width: 400)
                #endif
            }
        }
        .onChange(of: connectivity.hasResolvedPath, initial: true) { _, resolved in
            // Wait for the first real path before deciding: until then the
            // expensive/constrained flags are placeholders. A full test can
            // move hundreds of MB, so it only starts by itself on an
            // unmetered link; on cellular or Low Data Mode it waits for a tap.
            guard resolved, !didConsiderAutoStart else { return }
            didConsiderAutoStart = true
            #if DEBUG
            if let scene = ScreenshotDemo.scene {
                ScreenshotDemo.apply(scene, to: runner)
                showHistory = scene == .history
                return
            }
            #endif
            if runner.phase == .idle, startsAutomatically, connectivity.allowsAutomaticTest {
                if acknowledgedPrivacy {
                    startChosenTest()
                } else {
                    privacyNotice = .beforeAutomaticStart
                }
            }
        }
        #if !os(tvOS)
        // After the automatic start above, which this must not repeat, and
        // again once the path is known: the metered warning depends on it.
        .onChange(of: connectivity.hasResolvedPath) { startIfRequested() }
        .onChange(of: StartRequest.shared.isPending, initial: true) { startIfRequested() }
        #endif
        .onChange(of: runner.phase) { oldPhase, newPhase in
            announce(newPhase, from: oldPhase)
            // Cancelling brings back a result that was already saved.
            guard newPhase == .finished, !runner.isShowingPreviousResult,
                  let result = runner.result, !ScreenshotDemo.isActive else { return }
            saveHistoryEntry(for: result)
        }
        #if os(iOS)
        .onChange(of: runner.isRunning) { _, running in
            // A slow run can take 30 s or more (latency budget plus two or
            // three 8 s phases), as long as the shortest auto-lock; locking backgrounds
            // the app, which cancels the run. Stay awake only while it runs:
            // finish, cancel and background all end it.
            UIApplication.shared.isIdleTimerDisabled = running
        }
        #elseif os(macOS)
        .onChange(of: runner.isRunning) { _, running in
            // A hidden or minimized run carries on here, but App Nap would
            // slow its timers and idle sleep would cut it off.
            if let runActivity { ProcessInfo.processInfo.endActivity(runActivity) }
            runActivity = running
                ? ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Running a speed test")
                : nil
        }
        #endif
        .onChange(of: connectivity.isOnline) { _, isOnline in
            // Coming back online after a failed run is the moment the user
            // wants a result, so pick the test back up rather than making
            // them notice the connection returned and tap again — as long as
            // the link it came back on isn't metered, and the failure is one
            // a returning network fixes. Retrying a 429 at once would only
            // make the rate limit worse.
            guard isOnline, case .failed(let failure) = runner.phase, failure.allowsAutomaticRetry,
                  startsAutomatically, connectivity.allowsAutomaticTest, acknowledgedPrivacy,
                  !ScreenshotDemo.isActive else { return }
            // The same kind of test as the one that failed.
            runner.start(mode: runner.mode, bothDirections: runner.includesBothDirections, comparingIPVersions: runner.comparesIPVersions)
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background:
                // Suspended transfers keep counting wall-clock time, so a run
                // that resumes would finish with a bogus (low) number and
                // save it to history. Abandon it and start clean on return.
                // macOS doesn't suspend a hidden or minimized app, so there
                // the run carries on.
                #if !os(macOS)
                if runner.isRunning {
                    // Read first: cancelling brings back the last result's mode.
                    interruptedRun = (runner.mode, runner.includesBothDirections, runner.comparesIPVersions)
                    runner.cancel()
                }
                #endif
            case .active:
                // Only pick the run back up where an automatic start would be
                // allowed: it may have begun on Wi-Fi and be coming back on
                // cellular or in Low Data Mode. Otherwise leave the earlier
                // result up, or stay idle; the subtitle explains why.
                if let run = interruptedRun {
                    interruptedRun = nil
                    if startsAutomatically, connectivity.allowsAutomaticTest {
                        runner.start(mode: run.mode, bothDirections: run.bothDirections, comparingIPVersions: run.comparingIPVersions)
                    }
                }
            default:
                break
            }
        }
    }

    // MARK: - Layout

    /// Two columns once each can be at least as wide as a phone screen, the
    /// way a website reflows as its window widens. Not on tvOS, which always
    /// has the width and lays itself out in `tvLayout`. On the Mac this
    /// relies on the window being sized by the person, not by its content
    /// (`.contentMinSize`), or the layout would feed back into the window size.
    private var usesTwoColumns: Bool {
        #if os(iOS) || os(macOS)
        availableWidth >= 820
        #else
        false
        #endif
    }

    #if os(tvOS)
    /// The header with History and Options beside it, then — once there are
    /// results — the numbers, the network cards and the latency card in three
    /// columns, so a whole result fits on one TV screen without scrolling.
    private var tvLayout: some View {
        VStack(spacing: 28) {
            ZStack(alignment: .trailing) {
                ViewThatFits(in: .horizontal) {
                    // Centered on the screen, if that leaves the buttons clear.
                    header.padding(.horizontal, cornerButtonsWidth + 28)
                    // Too long for that, as in some languages: all the space
                    // beside them.
                    header
                        .frame(maxWidth: .infinity)
                        .padding(.trailing, cornerButtonsWidth + 28)
                }
                .frame(maxWidth: .infinity)
                HStack(spacing: 20) {
                    historyButton
                    optionsMenu
                }
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cornerButtonsWidth = $0 }
            }

            if let result = runner.result {
                HStack(alignment: .top, spacing: 28) {
                    VStack(spacing: 28) { numbersAndAction }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 452)
                    VStack(spacing: 20) { networkSections(result) }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 606)
                    VStack(spacing: 20) {
                        latencySection(result)
                        planSection(result)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 606)
                }
            } else {
                VStack(spacing: 28) { numbersAndAction }
                    .frame(maxWidth: 640)
            }
        }
        .frame(maxWidth: 1760)
        .focusScope(focusNamespace)
    }
    #endif

    /// Header, live numbers and the action button.
    @ViewBuilder
    private var primaryColumn: some View {
        header
        numbersAndAction
    }

    /// The live numbers and the action button.
    @ViewBuilder
    private var numbersAndAction: some View {
        VStack(spacing: 16) {
            GlassEffectContainer {
                if case .failed(let failure) = runner.phase {
                    failureCard(failure)
                } else {
                    HeroCard(runner: runner)
                }
            }
            if runner.phase == .finished || isRunning {
                GlassEffectContainer(spacing: 16) {
                    SecondaryStatsRow(runner: runner)
                }
            }
        }

        // Right under the numbers, so "Test Again" doesn't sit below every
        // result card.
        actionButton
    }

    /// The detail cards shown once a run has finished.
    @ViewBuilder
    private func resultSections(_ result: TestResult) -> some View {
        networkSections(result)
        latencySection(result)
    }

    /// Everything but latency, which has its own column on tvOS.
    @ViewBuilder
    private func networkSections(_ result: TestResult) -> some View {
        // No quality card when a metric the scoring needs went unmeasured:
        // better a missing card than a grade we can't stand behind.
        if let quality = result.quality {
            qualitySection(quality, summary: ConnectionSummary(result: result))
        }
        #if !os(tvOS)
        // On tvOS this column is full, so the plan sits under latency.
        planSection(result)
        #endif
        serverSection(result.meta, ipVersions: result.ipVersions)
    }

    /// Tells VoiceOver what the run is doing at each step — but not the 5 Hz
    /// number updates, which would drown everything else out.
    private func announce(_ phase: TestPhase, from oldPhase: TestPhase) {
        let text: String
        switch phase {
        case .latency: text = String(localized: "Measuring latency")
        case .download: text = String(localized: "Testing download speed")
        case .upload: text = String(localized: "Testing upload speed")
        case .bothDirections: text = String(localized: "Testing both directions at once")
        case .finished where runner.isShowingPreviousResult:
            text = String(localized: "Test stopped. Showing the previous result")
        case .finished:
            guard let result = runner.result else { return }
            var summary = String(localized: "Test complete. Download \(SpeedFormat.text(result.downloadMbps)), upload \(SpeedFormat.text(result.uploadMbps)), latency \(SpeedFormat.number(result.idleLatency.medianMs, fractionDigits: 0)) milliseconds")
            if let dlLoaded = result.downloadLoadedLatency?.medianMs {
                summary += String(localized: ", download loaded latency \(SpeedFormat.number(dlLoaded, fractionDigits: 0)) milliseconds")
            }
            if let ulLoaded = result.uploadLoadedLatency?.medianMs {
                summary += String(localized: ", upload loaded latency \(SpeedFormat.number(ulLoaded, fractionDigits: 0)) milliseconds")
            }
            if let bothLoaded = result.bothDirections?.loadedLatency?.medianMs {
                summary += String(localized: ", loaded latency in both directions at once \(SpeedFormat.number(bothLoaded, fractionDigits: 0)) milliseconds")
            }
            text = summary + "."
        case .failed(let failure):
            text = String(localized: "Test failed. \(failure.title).")
        case .idle:
            guard oldPhase != .idle, oldPhase != .finished else { return }
            if case .failed = oldPhase { return }
            text = String(localized: "Test stopped")
        case .connecting:
            return
        }
        AccessibilityNotification.Announcement(text).post()
    }

    private func saveHistoryEntry(for result: TestResult) {
        let entry = TestHistoryEntry(result: result, connectionType: connectivity.connectionType)
        HistoryStore.record(entry, in: modelContext)
    }

    // MARK: - Background

    private var backgroundGradient: some View {
        LinearGradient(
            colors: colorScheme == .dark
                ? [Color.cfOrange.opacity(0.24), Color.platformBackground]
                : [Color.cfOrange.opacity(0.38), Color.cfOrange.opacity(0.1), Color.platformBackground],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }

    private var historyButton: some View {
        Button {
            showHistory = true
        } label: {
            // A real Label even where it shows as an icon: VoiceOver names
            // toolbar items from the Label title, not explicit labels, so an
            // icon-only item would read as the symbol's auto-description.
            Label("History", systemImage: "clock.arrow.circlepath")
        }
    }

    private var optionsMenu: some View {
        Menu {
            Picker("Test Type", selection: $testMode) {
                Text("Full").tag(TestMode.full)
                Text("Light (up to \(Self.lightTestLimit) each way)").tag(TestMode.light)
                Text("Single Connection").tag(TestMode.singleConnection)
            }
            .pickerStyle(.menu)
            // A light test leaves it out to keep to its limit.
            Toggle("Also Test Both Directions at Once", isOn: $testsBothDirections)
                .disabled(!testMode.allowsBothDirections)
            Toggle("Compare IPv4 and IPv6 Latency", isOn: $comparesIPVersions)
            Toggle("Start Tests Automatically", isOn: $startsAutomatically)
            Toggle("Warn on Metered Networks", isOn: $warnsBeforeMeteredTest)
            Button("Plan Speed…") { showPlanSettings = true }
            Section("Not affiliated with Cloudflare") {
                Button("Privacy and Speed Test") { privacyNotice = .review }
                #if !os(tvOS)
                Link("Privacy Policy", destination: PrivacyNoticeView.appPrivacyPolicy)
                #endif
            }
        } label: {
            Label("Options", systemImage: "ellipsis.circle")
        }
        #if os(tvOS)
        // In the page, a tvOS Menu's button carries no name of its own,
        // only the Label inside it.
        .accessibilityLabel("Options")
        #endif
    }

    private var historyButtonPlacement: ToolbarItemPlacement {
        #if os(macOS)
        .automatic
        #else
        .topBarTrailing
        #endif
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 4) {
            Text(titleText)
                .font(.title2.bold())
                // Wraps at large text sizes; keep it centered like the status line.
                .multilineTextAlignment(.center)
                .contentTransition(reduceMotion ? .identity : .opacity)
                .animation(reduceMotion ? nil : .easeInOut, value: titleText)
                .accessibilityAddTraits(.isHeader)
            // Re-evaluated every minute so "Measured 5 min ago" keeps up on a
            // Mac or Apple TV left open.
            TimelineView(.everyMinute) { context in
                let text = statusText(now: context.date)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .contentTransition(reduceMotion ? .identity : .opacity)
                    .animation(reduceMotion ? nil : .easeInOut, value: text)
            }
            if isRunning || runner.phase == .finished, let modeNote {
                modeNote
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            headerHeight = height
        }
    }

    /// What sets this run's speeds apart from a full test's, or nil for one.
    private var modeNote: Text? {
        switch runner.mode {
        case .full: return nil
        case .light: return Text("Light test · Fast connections may read lower")
        case .singleConnection: return Text("Single connection · Speed of one download or stream")
        }
    }

    /// "25 MB"
    private static var lightTestLimit: String {
        SpeedFormat.bytes(UInt64(TestMode.lightBytesPerPhase))
    }

    // MARK: - Failure

    /// Stands in for the hero number when a run can't produce one, keeping
    /// the same glass shape so the layout doesn't jump between states.
    private func failureCard(_ failure: TestFailure) -> some View {
        VStack(spacing: 14) {
            Image(systemName: failure.systemImage)
                .font(.system(size: 52))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)

            Text(failure.title)
                .font(.title3.bold())
                .multilineTextAlignment(.center)

            Text(failure.message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .padding(.vertical, 44)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: .rect(cornerRadius: 32))
        .accessibilityElement(children: .combine)
    }

    // MARK: - Network quality

    private func qualitySection(_ quality: NetworkQuality, summary: ConnectionSummary?) -> some View {
        card(title: "Network Quality") {
            VStack(spacing: 10) {
                qualityRow(label: "Video Streaming", grade: quality.videoStreaming)
                Divider()
                qualityRow(label: "Online Gaming", grade: quality.onlineGaming)
                Divider()
                qualityRow(label: "Video Chatting", grade: quality.videoChatting)
                if let summary {
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        streamingSummaryText(summary.streaming)
                        videoCallSummaryText(summary.videoCalls)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func streamingSummaryText(_ capability: ConnectionSummary.StreamingCapability) -> Text {
        switch capability {
        case .ultraHD4K(let streams) where streams >= 4:
            return Text("Enough for 4K streaming on 4 or more screens.")
        case .ultraHD4K(let streams) where streams == 1:
            return Text("Enough for 4K streaming on 1 screen.")
        case .ultraHD4K(let streams):
            return Text("Enough for 4K streaming on \(streams) screens.")
        case .fullHD1080p:
            return Text("Enough for 1080p HD streaming.")
        case .hd720p:
            return Text("Enough for 720p HD streaming.")
        case .belowHD:
            return Text("Below the speed needed for HD streaming.")
        }
    }

    private func videoCallSummaryText(_ capability: ConnectionSummary.VideoCallCapability) -> Text {
        switch capability {
        case .mayStutterUnderLoad:
            return Text("Video calls may stutter while the connection is busy.")
        case .limitedBandwidth:
            return Text("Video calls may struggle at this bandwidth.")
        case .smoothHD1080p:
            return Text("Smooth 1080p HD video calls.")
        case .smoothHD720p:
            return Text("Smooth 720p HD video calls.")
        }
    }

    private func qualityRow(label: LocalizedStringResource, grade: QualityGrade) -> some View {
        AdaptiveRow {
            Text(label)
        } value: {
            Text(grade.displayName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(grade.textColor(scheme: colorScheme, contrast: colorSchemeContrast))
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Plan speed

    @ViewBuilder
    private func planSection(_ result: TestResult) -> some View {
        let downloadText = SpeedFormat.planComparisonText(measuredMbps: result.downloadMbps, planMbps: planDownloadMbps)
        let uploadText = SpeedFormat.planComparisonText(measuredMbps: result.uploadMbps, planMbps: planUploadMbps)
        if downloadText != nil || uploadText != nil {
            card(title: "Your Plan") {
                VStack(spacing: 10) {
                    if let downloadText {
                        infoRow(label: "Download", value: downloadText)
                    }
                    if downloadText != nil && uploadText != nil {
                        Divider()
                    }
                    if let uploadText {
                        infoRow(label: "Upload", value: uploadText)
                    }
                }
            }
        }
    }

    // MARK: - Server location

    private func serverSection(_ meta: NetworkMeta, ipVersions: IPVersionComparison?) -> some View {
        card(title: "Server Location") {
            VStack(spacing: 10) {
                #if !os(tvOS)
                if let latitude = meta.latitude, let longitude = meta.longitude {
                    ColoMapView(
                        coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                        title: meta.colo ?? String(localized: "Server")
                    )
                    .frame(height: 150)
                    .clipShape(.rect(cornerRadius: 18))
                    // Decorative: the rows below say the same in words.
                    .accessibilityHidden(true)
                }
                #endif

                infoRow(label: "Server", value: serverLocationText(meta))
                if let country = meta.country {
                    Divider()
                    infoRow(label: "Country", value: Locale.current.localizedString(forRegionCode: country) ?? country)
                }
                if meta.ispName != nil || meta.asn != nil {
                    Divider()
                    infoRow(label: "Your network", value: networkText(meta))
                }
                if let ip = meta.clientIP {
                    Divider()
                    ipRow(ip)
                }
                if let ipVersions {
                    Divider()
                    infoRow(
                        label: meta.ipVersion.map { "Using \($0.displayName)" } ?? "IP version",
                        value: comparisonText(ipVersions, used: meta.ipVersion)
                    )
                } else if let version = meta.ipVersion {
                    Divider()
                    infoRow(label: "IP version", value: version.displayName)
                }
            }
        }
    }

    private func ipRow(_ ip: String) -> some View {
        AdaptiveRow {
            Text("Your IP").foregroundStyle(.secondary)
        } value: {
            Button(revealsIP ? ip : String(localized: "Show")) {
                revealsIP.toggle()
            }
            #if os(tvOS)
            .buttonStyle(.plain)
            #else
            .buttonStyle(.borderless)
            #endif
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
        // macOS drops the value of a combined element, so the helper folds
        // it into the label there ("Your IP, Hidden").
        .accessibilityLabelAndValue(String(localized: "Your IP"), revealsIP ? ip : String(localized: "Hidden"))
        .accessibilityHint(revealsIP ? "Hides the address" : "Shows the address")
    }

    /// Both latencies in one row, because on a TV the card has room for one.
    private func comparisonText(_ comparison: IPVersionComparison, used: IPVersion?) -> String {
        // The test itself got through, so this says nothing about the network.
        if comparison.ipv4Ms == nil, comparison.ipv6Ms == nil { return String(localized: "Not measured") }
        func text(_ version: IPVersion, _ ms: Double?) -> String {
            if let ms { return "\(version.displayName) \(SpeedFormat.number(ms, fractionDigits: 0)) ms" }
            // The test just used this one, so it does work here.
            if version == used { return String(localized: "\(version.displayName) not measured") }
            return String(localized: "\(version.displayName) not available")
        }
        return "\(text(.v4, comparison.ipv4Ms)) · \(text(.v6, comparison.ipv6Ms))"
    }

    private func networkText(_ meta: NetworkMeta) -> String {
        switch (meta.ispName, meta.asn) {
        case let (isp?, asn?): return "\(isp) (AS\(asn))"
        case let (isp?, nil): return isp
        case let (nil, asn?): return "AS\(asn)"
        case (nil, nil): return ""
        }
    }

    private func serverLocationText(_ meta: NetworkMeta) -> String {
        switch (meta.city, meta.colo) {
        case let (city?, colo?): return "\(city) (\(colo))"
        case let (city?, nil): return city
        case let (nil, colo?): return colo
        case (nil, nil): return ""
        }
    }

    private func infoRow(label: LocalizedStringResource, value: String) -> some View {
        AdaptiveRow {
            Text(label).foregroundStyle(.secondary)
        } value: {
            Text(value.isEmpty ? "–" : value)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Latency measurements

    private func latencySection(_ result: TestResult) -> some View {
        let hasRPM = SpeedFormat.responsivenessRPM(loadedLatencyMs: result.downloadLoadedLatency?.medianMs) != nil
            || SpeedFormat.responsivenessRPM(loadedLatencyMs: result.uploadLoadedLatency?.medianMs) != nil
            || SpeedFormat.responsivenessRPM(loadedLatencyMs: result.bothDirections?.loadedLatency?.medianMs) != nil
        #if os(tvOS)
        // A whole result fits on one TV screen, and with every row, the
        // router tip and a plan there's no room for this too. The rows
        // already mark RPM as an estimate.
        let explainsRPM = hasRPM && result.bufferbloatGrade?.needsRouterTip != true
        #else
        let explainsRPM = hasRPM
        #endif
        return card(title: "Latency Measurements") {
            VStack(spacing: 10) {
                latencyRow(label: "Unloaded", summary: result.idleLatency)
                Divider()
                latencyRow(label: "During download", summary: result.downloadLoadedLatency, showsRPM: true)
                Divider()
                latencyRow(label: "During upload", summary: result.uploadLoadedLatency, showsRPM: true)
                if let both = result.bothDirections {
                    Divider()
                    latencyRow(label: "During both", summary: both.loadedLatency, showsRPM: true)
                }
                if let grade = result.bufferbloatGrade, let increase = result.loadedLatencyIncreaseMs {
                    Divider()
                    bufferbloatRow(grade: grade, increaseMs: increase)
                    if grade.needsRouterTip {
                        Text("Turning on Smart Queue, SQM, or similar on your router usually helps. Some latency rise is normal on cellular.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if explainsRPM {
                    Text("RPM is an estimate from loaded latency (60,000 ÷ ms); a full responsiveness test measures it differently.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func bufferbloatRow(grade: BufferbloatGrade, increaseMs: Double) -> some View {
        let detail = "\(grade.rawValue) (+\(SpeedFormat.milliseconds(increaseMs)))"
        return AdaptiveRow {
            Text("Bufferbloat").foregroundStyle(.secondary)
        } value: {
            Text(detail)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(grade.textColor(scheme: colorScheme, contrast: colorSchemeContrast))
        }
        .font(.subheadline)
        .accessibilityElement(children: .ignore)
        .accessibilityLabelAndValue(String(localized: "Bufferbloat"), String(localized: "Grade \(grade.rawValue), plus \(SpeedFormat.milliseconds(increaseMs))"))
    }

    private func latencyRow(label: LocalizedStringResource, summary: LatencySummary?, showsRPM: Bool = false) -> some View {
        let rpm = showsRPM ? SpeedFormat.responsivenessRPM(loadedLatencyMs: summary?.medianMs) : nil
        return AdaptiveRow {
            Text(label).foregroundStyle(.secondary)
        } value: {
            if let summary {
                Text(latencyText(summary, rpm: rpm))
                    .monospacedDigit()
            } else {
                Text("Not measured")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .ignore)
        .accessibilityLabelAndValue(String(localized: label), latencyAccessibilityText(summary, rpm: rpm))
    }

    private func latencyText(_ summary: LatencySummary, rpm: Int?) -> String {
        let average = String(localized: "\(SpeedFormat.milliseconds(summary.avgMs, fractionDigits: 1)) avg")
        var parts = [average]
        if let jitter = summary.jitterMs {
            parts.append(String(localized: "\(SpeedFormat.milliseconds(jitter, fractionDigits: 1)) jitter"))
        }
        if let rpm {
            parts.append(String(localized: "~\(rpm.formatted(.number.grouping(.automatic))) RPM est."))
        }
        return parts.joined(separator: " · ")
    }

    private func latencyAccessibilityText(_ summary: LatencySummary?, rpm: Int?) -> String {
        guard let summary else { return String(localized: "Not measured") }
        var parts = [String(localized: "\(SpeedFormat.milliseconds(summary.avgMs, fractionDigits: 1)) average")]
        if let jitter = summary.jitterMs {
            parts.append(String(localized: "\(SpeedFormat.milliseconds(jitter, fractionDigits: 1)) jitter"))
        }
        if let rpm {
            parts.append(String(localized: "estimated \(rpm) round trips per minute"))
        }
        return parts.joined(separator: ", ")
    }

    // MARK: - Shared card container

    private func card<Content: View>(title: LocalizedStringResource, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        #if os(tvOS)
        // A container, so the tvOS UI test can check the whole card's frame,
        // not just its heading; its rows stay individually readable. tvOS
        // only: elsewhere the container re-exposes the accessibility-hidden
        // MapKit view in Server Location.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ResultCard.\(title.key)")
        // A tvOS ScrollView only scrolls to focusable content, so without
        // this the cards below the fold can't be reached with the remote.
        .focusable()
        #endif
    }

    // MARK: - Action button

    @ViewBuilder
    private var actionButton: some View {
        if isRunning {
            Button(role: .cancel) {
                interruptedRun = nil
                runner.cancel()
            } label: {
                Text("Cancel")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 24)
            }
            .buttonStyle(.glass)
            .macGlassShape()
            .padding(.horizontal, 40)
            #if os(tvOS)
            .prefersDefaultFocus(in: focusNamespace)
            #endif
        } else {
            Button(action: requestStart) {
                Text(actionButtonTitle)
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 24)
            }
            .buttonStyle(.glassProminent)
            .macGlassShape()
            .padding(.horizontal, 40)
            #if os(tvOS)
            .prefersDefaultFocus(in: focusNamespace)
            #endif
        }
    }

    /// Starts the kind of test chosen under Options.
    private func startChosenTest() {
        runner.start(mode: testMode, bothDirections: testsBothDirections, comparingIPVersions: comparesIPVersions)
    }

    /// A deliberate tap bypasses every automatic-start guard, so metered
    /// links get one pause before the data moves.
    private func requestStart() {
        if !acknowledgedPrivacy {
            privacyNotice = .beforeManualStart
        } else if needsMeteredWarning {
            confirmingMeteredStart = true
        } else {
            startChosenTest()
        }
    }

    /// Starts the test the Control Center control asked for, as if the button
    /// had been tapped, so the privacy notice and the metered-network warning
    /// still come first. Called whenever something that may have held it up
    /// changes.
    private func startIfRequested() {
        #if !os(tvOS)
        guard StartRequest.shared.isPending, connectivity.hasResolvedPath else { return }
        // The test and its warning belong to this screen. Closing a sheet
        // calls this again.
        if showHistory || showPlanSettings || shareCardData != nil {
            showHistory = false
            showPlanSettings = false
            shareCardData = nil
            return
        }
        StartRequest.shared.isPending = false
        switch privacyNotice {
        case .review:
            // Opened from Options just to read. Close it, then start.
            startAfterPrivacyNotice = .beforeManualStart
            privacyNotice = nil
            return
        case .beforeAutomaticStart:
            controlUsedDuringNotice = true
            return
        case .beforeManualStart:
            return
        case nil:
            break
        }
        // Already running, or already asking about this very start.
        guard !runner.isRunning, !confirmingMeteredStart else { return }
        interruptedRun = nil
        requestStart()
        #endif
    }

    /// Picks up the start the privacy notice interrupted, now it has closed.
    /// An automatic start rechecks its guards: the link may have changed
    /// while the notice was up.
    private func continueAfterPrivacyNotice() {
        controlUsedDuringNotice = false
        guard let reason = startAfterPrivacyNotice else { return }
        startAfterPrivacyNotice = nil
        switch reason {
        case .beforeAutomaticStart:
            if runner.phase == .idle, connectivity.allowsAutomaticTest {
                startChosenTest()
            }
        case .beforeManualStart:
            requestStart()
        case .review:
            break
        }
    }

    /// The OS flags cellular, personal hotspots and Low Data Mode — the
    /// same links `allowsAutomaticTest` refuses. It can't see capped home
    /// or satellite links, so this is a floor on which taps get warned, not
    /// a ceiling; the result subtitle always shows the data actually used.
    private var needsMeteredWarning: Bool {
        warnsBeforeMeteredTest && connectivity.hasResolvedPath && connectivity.isOnline
            && (connectivity.isExpensive || connectivity.isConstrained)
    }

    private var actionButtonTitle: String {
        switch runner.phase {
        case .failed: return String(localized: "Try Again")
        case .finished: return String(localized: "Test Again")
        default: return String(localized: "Start Test")
        }
    }

    private var isRunning: Bool { runner.isRunning }

    /// Header title tracks the run: an invitation before, live narration
    /// during, and a summary label once results are on screen.
    private var titleText: String {
        switch runner.phase {
        case .idle, .failed: return String(localized: "Speed Test")
        case .finished: return String(localized: "Speed Test Result")
        default: return String(localized: "Testing Network Speed…")
        }
    }

    private func statusText(now: Date) -> String {
        switch runner.phase {
        case .idle:
            // Explain why nothing happened on launch rather than leaving the
            // user to wonder whether the app is broken.
            if connectivity.hasResolvedPath, !connectivity.isOnline {
                return String(localized: "You're offline — connect to run a test")
            }
            if didConsiderAutoStart, connectivity.hasResolvedPath, !connectivity.allowsAutomaticTest {
                // Whole sentences, in the platform's own words: a translation
                // can't be put together from pieces.
                #if os(macOS)
                return connectivity.isConstrained
                    ? String(localized: "Low Data Mode is on — click Start Test")
                    : String(localized: "On a metered connection — click Start Test")
                #elseif os(tvOS)
                return connectivity.isConstrained
                    ? String(localized: "Low Data Mode is on — select Start Test")
                    : String(localized: "On a metered connection — select Start Test")
                #else
                return connectivity.isConstrained
                    ? String(localized: "Low Data Mode is on — tap to test")
                    : String(localized: "On a metered connection — tap to test")
                #endif
            }
            return String(localized: "Ready to test")
        case .connecting: return String(localized: "Finding the nearest server…")
        case .latency: return String(localized: "Measuring latency…")
        case .download: return String(localized: "Testing download speed…")
        case .upload: return String(localized: "Testing upload speed…")
        case .bothDirections: return String(localized: "Testing both directions at once…")
        case .finished:
            guard let result = runner.result else { return String(localized: "Measured just now") }
            let used = SpeedFormat.bytes(result.bytesTransferred)
            guard now.timeIntervalSince(result.date) >= 60 else {
                return String(localized: "Measured just now · \(used) used")
            }
            let when = result.date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
            return String(localized: "Measured \(when) · \(used) used")
        // The card below carries the title and the explanation, so the
        // subtitle stays short rather than repeating either.
        case .failed: return String(localized: "Test couldn't complete")
        }
    }
}

// MARK: - Live cards
//
// Split out of `SpeedTestView` so Observation scopes the 5 Hz tick updates to
// these two views: only their bodies read the per-tick properties
// (`downloadMbps`, samples, `latencyMs`), so the rest of the screen isn't
// re-evaluated on every tick.

/// The big number with the live throughput graph behind it.
private struct HeroCard: View {
    let runner: SpeedTestRunner
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Scales with Dynamic Type, unlike a fixed point size.
    @ScaledMetric(relativeTo: .largeTitle) private var valueFontSize: CGFloat = 72

    var body: some View {
        ZStack {
            ThroughputGraph(
                samples: heroSamples,
                color: heroGraphColor,
                latencySamples: heroLatencySamples,
                blurred: runner.phase == .finished
            )
            .clipShape(.rect(cornerRadius: 32))

            if let maxLatencyMs = heroLatencyMaxMs {
                VStack {
                    HStack {
                        Spacer()
                        Text("0–\(SpeedFormat.milliseconds(maxLatencyMs))")
                            .font(.caption2.monospacedDigit())
                            // Plain orange is too pale to read on light glass.
                            .foregroundStyle(QualityGrade.poor.textColor(scheme: colorScheme, contrast: colorSchemeContrast))
                            .padding(.horizontal, 14)
                            .padding(.top, 10)
                    }
                    Spacer()
                }
            }

            VStack(spacing: 6) {
                Image(systemName: heroIcon)
                    .font(.title3)
                    .foregroundStyle(.secondary)

                Text(heroValueText)
                    .font(.system(size: valueFontSize, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    // Live ticks arrive every 200 ms; a spring per tick would stack
                    // animations faster than they finish. A short linear
                    // roll keeps the digits readable without the churn.
                    .animation(reduceMotion ? nil : .linear(duration: 0.15), value: heroValueText)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 2)

                Text(heroUnitText)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.secondary)
                    .shadow(color: .black.opacity(0.12), radius: 4, y: 1)

                Text(heroLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .shadow(color: .black.opacity(0.12), radius: 4, y: 1)

                // A light test on a fast link can report its average instead.
                if runner.phase == .finished, runner.mode != .light {
                    Text("90th percentile")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .shadow(color: .black.opacity(0.1), radius: 3, y: 1)
                }
            }
            .padding(.vertical, 32)
        }
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: .rect(cornerRadius: 32))
        // One element: "Download, 412 Mbps", not five fragments.
        .accessibilityElement(children: .ignore)
        .accessibilityLabelAndValue(accessibilityLabelText, accessibilityValueText)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var accessibilityLabelText: String {
        switch runner.phase {
        case .connecting, .latency: return String(localized: "Ping")
        case .download: return String(localized: "Download")
        case .upload: return String(localized: "Upload")
        case .bothDirections: return String(localized: "Loaded Latency")
        case .finished: return runner.mode == .light ? String(localized: "Download") : String(localized: "Download, 90th percentile")
        default: return String(localized: "Speed")
        }
    }

    private var accessibilityValueText: String {
        heroValueText == "—" ? String(localized: "Pending") : "\(heroValueText) \(heroUnitText)"
    }

    private var heroSamples: [Double] {
        switch runner.phase {
        case .download: return runner.downloadSamples
        case .upload: return runner.uploadSamples
        case .finished: return runner.downloadSamples
        default: return []
        }
    }

    private var heroLatencySamples: [Double] {
        switch runner.phase {
        case .download: return runner.downloadLatencySamples
        case .upload: return runner.uploadLatencySamples
        case .bothDirections: return runner.bothDirectionsLatencySamples
        default: return []
        }
    }

    private var heroLatencyMaxMs: Double? {
        guard let maxVal = heroLatencySamples.max(), maxVal > 0 else { return nil }
        return (maxVal * 1.25).rounded(.up)
    }

    private var heroGraphColor: Color {
        switch runner.phase {
        case .upload: return .purple
        default: return .blue
        }
    }

    private var heroIcon: String {
        switch runner.phase {
        case .connecting, .latency: return "dot.radiowaves.left.and.right"
        case .download: return "arrow.down.circle"
        case .upload: return "arrow.up.circle"
        case .bothDirections: return "arrow.up.arrow.down.circle"
        case .finished: return "checkmark.circle"
        // Nothing has been measured, so nothing to tick off.
        default: return "gauge.with.needle"
        }
    }

    private var heroLabel: String {
        switch runner.phase {
        case .connecting, .latency: return String(localized: "Ping")
        case .download: return String(localized: "Download")
        case .upload: return String(localized: "Upload")
        case .bothDirections: return String(localized: "Loaded Latency")
        case .finished: return String(localized: "Download")
        default: return " "
        }
    }

    private var heroValueText: String {
        switch runner.phase {
        case .connecting, .latency:
            // Nothing measured yet reads as pending, not as a 0 ms ping.
            return runner.latencyMs > 0 ? SpeedFormat.number(runner.latencyMs, fractionDigits: 0) : "—"
        case .download:
            return runner.downloadSamples.isEmpty ? "—" : SpeedFormat.value(runner.downloadMbps)
        case .upload:
            return runner.uploadSamples.isEmpty ? "—" : SpeedFormat.value(runner.uploadMbps)
        case .bothDirections:
            // This phase measures latency, not speed. Until its first probe
            // returns, `latencyMs` is still the upload phase's.
            return runner.bothDirectionsLatencySamples.isEmpty ? "—" : SpeedFormat.number(runner.latencyMs, fractionDigits: 0)
        case .finished:
            return SpeedFormat.value(runner.result?.downloadMbps ?? 0)
        default:
            return "—"
        }
    }

    private var heroUnitText: String {
        switch runner.phase {
        case .connecting, .latency, .bothDirections: return "ms"
        case .download: return SpeedFormat.unit(runner.downloadMbps)
        case .upload: return SpeedFormat.unit(runner.uploadMbps)
        case .finished: return SpeedFormat.unit(runner.result?.downloadMbps ?? 0)
        default: return ""
        }
    }
}

/// Upload / latency / jitter chips under the hero card.
private struct SecondaryStatsRow: View {
    let runner: SpeedTestRunner
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// "Not measured yet", distinct from a real zero.
    private static let pending = "—"

    var body: some View {
        // Side by side normally; stacked at accessibility text sizes, where
        // three chips can't share one row legibly.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            statChip(icon: "arrow.up.circle", label: "Upload", value: chipUploadText, samples: runner.phase == .finished ? runner.uploadSamples : [], graphColor: .purple)
            if runner.phase == .bothDirections {
                // The hero card has the latency, so show the speed it replaced.
                statChip(icon: "arrow.down.circle", label: "Download", value: SpeedFormat.text(runner.downloadMbps))
            } else {
                statChip(icon: "timer", label: latencyLabel, value: chipLatencyText)
            }
            statChip(icon: "waveform.path", label: "Jitter", value: chipJitterText)
        }
    }

    private var chipUploadText: String {
        if let result = runner.result {
            return SpeedFormat.text(result.uploadMbps)
        }
        if runner.phase == .upload || runner.phase == .bothDirections, !runner.uploadSamples.isEmpty {
            return SpeedFormat.text(runner.uploadMbps)
        }
        return Self.pending
    }

    /// While transfers run, the live number is latency *under load*; once the
    /// run is done the chip shows the idle median. Say which.
    private var latencyLabel: LocalizedStringResource {
        switch runner.phase {
        case .download, .upload: return "Loaded Latency"
        case .finished: return "Idle Latency"
        default: return "Latency"
        }
    }

    private var chipLatencyText: String {
        if let result = runner.result {
            return SpeedFormat.milliseconds(result.idleLatency.medianMs)
        }
        return runner.latencyMs > 0 ? SpeedFormat.milliseconds(runner.latencyMs) : Self.pending
    }

    private var chipJitterText: String {
        // No jitter from a single latency sample: pending, not 0 ms.
        guard let jitter = runner.result?.idleLatency.jitterMs else { return Self.pending }
        return SpeedFormat.milliseconds(jitter, fractionDigits: 1)
    }

    private func statChip(icon: String, label: LocalizedStringResource, value: String, samples: [Double] = [], graphColor: Color? = nil) -> some View {
        ZStack {
            if let graphColor, !samples.isEmpty {
                ThroughputGraph(samples: samples, color: graphColor, blurred: true)
                    .clipShape(.rect(cornerRadius: 20))
            }

            VStack(spacing: 4) {
                Image(systemName: icon)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.headline)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 6)
        }
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .ignore)
        .accessibilityLabelAndValue(String(localized: label), value == Self.pending ? String(localized: "Pending") : value)
    }
}

/// A label/value row that sits side by side when it fits and stacks when it
/// doesn't — long ISP names, narrow phones, accessibility text sizes.
private struct AdaptiveRow<Label: View, Value: View>: View {
    @ViewBuilder var label: Label
    @ViewBuilder var value: Value

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                label
                Spacer(minLength: 12)
                value
                    .multilineTextAlignment(.trailing)
            }
            VStack(alignment: .leading, spacing: 2) {
                label
                value
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Live area+line sparkline of instantaneous Mbps samples, meant to sit
/// behind a glass card's number — the "speedtest feel" of a graph growing
/// in real time as the test runs, like speed.cloudflare.com's own result
/// charts. Hand-drawn with Canvas rather than Swift Charts: at a 200ms tick
/// rate Charts was rebuilding a full mark/legend/axis view tree every tick
/// (all overhead we don't need for an unlabeled sparkline), and a fixed
/// per-tick `.animation` shorter than the tick interval was stacking
/// animations faster than they could finish. Canvas is immediate-mode — one
/// cheap path fill+stroke per frame — and still composites via Core
/// Animation's normal Metal-backed layer tree, so there's nothing a
/// hand-rolled Metal renderer would meaningfully speed up here.
private struct ThroughputGraph: View {
    let samples: [Double]
    let color: Color
    var latencySamples: [Double] = []
    var latencyColor: Color = .orange
    var blurred: Bool = false

    var body: some View {
        Canvas { context, size in
            if samples.count > 1 {
                let maxValue = max(samples.max() ?? 1, 1) * 1.25
                let stepX = size.width / CGFloat(samples.count - 1)
                let points = samples.enumerated().map { index, value in
                    CGPoint(x: CGFloat(index) * stepX, y: size.height * (1 - CGFloat(value / maxValue)))
                }

                let line = smoothPath(through: points)
                var area = line
                area.addLine(to: CGPoint(x: points[points.count - 1].x, y: size.height))
                area.addLine(to: CGPoint(x: points[0].x, y: size.height))
                area.closeSubpath()

                context.fill(
                    area,
                    with: .linearGradient(
                        Gradient(colors: [color.opacity(0.28), color.opacity(0.02)]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )
                context.stroke(
                    line,
                    with: .color(color.opacity(blurred ? 0.85 : 0.7)),
                    lineWidth: blurred ? 2.5 : 2
                )
            }

            // Loaded latency overlay on its own independent ms scale.
            if !latencySamples.isEmpty {
                let maxLatency = max(latencySamples.max() ?? 1, 1) * 1.25
                let count = latencySamples.count
                let latencyPoints: [CGPoint] = latencySamples.enumerated().map { index, ms in
                    let x = count == 1 ? size.width / 2 : size.width * CGFloat(index) / CGFloat(count - 1)
                    let y = size.height * (1 - CGFloat(max(0, ms) / maxLatency))
                    return CGPoint(x: x, y: y)
                }
                if latencyPoints.count > 1 {
                    let latencyLine = smoothPath(through: latencyPoints)
                    context.stroke(
                        latencyLine,
                        with: .color(latencyColor.opacity(0.75)),
                        style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])
                    )
                }
                for point in latencyPoints {
                    let dot = Path(ellipseIn: CGRect(x: point.x - 2.5, y: point.y - 2.5, width: 5, height: 5))
                    context.fill(dot, with: .color(latencyColor.opacity(0.85)))
                }
            }
        }
        .blur(radius: blurred ? 6 : 0)
    }

    /// Quadratic-curve-through-midpoints smoothing — a lightweight stand-in
    /// for Swift Charts' catmullRom interpolation.
    private func smoothPath(through points: [CGPoint]) -> Path {
        var path = Path()
        path.move(to: points[0])
        for i in 1..<points.count {
            let mid = CGPoint(x: (points[i - 1].x + points[i].x) / 2, y: (points[i - 1].y + points[i].y) / 2)
            path.addQuadCurve(to: mid, control: points[i - 1])
        }
        path.addLine(to: points[points.count - 1])
        return path
    }
}

#if !os(tvOS)
/// Static, non-interactive map pin at the colo's coordinates — matches the
/// "Server Location" map on speed.cloudflare.com's own results page.
private struct ColoMapView: View {
    let coordinate: CLLocationCoordinate2D
    let title: String

    var body: some View {
        Map(
            initialPosition: .region(
                MKCoordinateRegion(center: coordinate, span: MKCoordinateSpan(latitudeDelta: 0.15, longitudeDelta: 0.15))
            ),
            interactionModes: []
        ) {
            Marker(title, coordinate: coordinate)
                .tint(Color.cfOrange)
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .allowsHitTesting(false)
    }
}
#endif

private extension Color {
    static let cfOrange = Color(red: 246 / 255, green: 130 / 255, blue: 31 / 255)

    static var platformBackground: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #elseif os(tvOS)
        .black
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
}

#Preview {
    SpeedTestView()
        .modelContainer(HistoryStore.previewContainer())
}

// MARK: - Privacy notice

/// Why the privacy notice is on screen.
enum PrivacyNoticeReason: Identifiable {
    /// A launch-time automatic test is waiting on it.
    case beforeAutomaticStart
    /// A tap on Start Test is waiting on it.
    case beforeManualStart
    /// Opened again from Options, to read.
    case review

    var id: Self { self }
}

/// What running a test shares, shown once before the first test, as
/// speed.cloudflare.com does before its own. Cloudflare's wording, in
/// short: it receives the IP address, estimates the city and country and
/// the ISP's network from it, and truncates it.
struct PrivacyNoticeView: View {
    static let appPrivacyPolicy = URL(string: "https://speed-ios-website.aashishvanand.workers.dev/privacy")!
    static let cloudflarePrivacyPolicy = URL(string: "https://www.cloudflare.com/privacypolicy/")!

    /// Before a test: Continue and Not Now. From Options: just Done.
    let asksToContinue: Bool
    let onContinue: () -> Void
    let onClose: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Privacy and Speed Test")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                    .remoteReadable()
                Text("Edge Speed measures your connection against Cloudflare's speed test servers. When you run a test, your IP address is shared with Cloudflare and processed under Cloudflare's privacy policy.")
                    .remoteReadable()
                Text("Cloudflare uses it to estimate your country and city and to identify your internet provider's network (ASN). Cloudflare says it truncates the address it receives, and shares only anonymized measurements, never your IP address, with its measurement partners.")
                    .remoteReadable()
                Text("Edge Speed itself collects nothing: your results stay on this device. Edge Speed isn't affiliated with Cloudflare.")
                    .remoteReadable()
                Text("A full test can use a lot of data: about 1 GB each way at 1 Gbps, and more on faster connections. To use less, choose Light under Options → Test Type.")
                    .foregroundStyle(.secondary)
                    .remoteReadable()
                links
                    .remoteReadable()
                buttons
                    .padding(.top, 8)
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var links: some View {
        #if os(tvOS)
        // tvOS can't open web pages, so give the addresses to type elsewhere.
        VStack(alignment: .leading, spacing: 4) {
            Text("Cloudflare's privacy policy: cloudflare.com/privacypolicy")
            Text("Edge Speed's privacy policy: speed-ios-website.aashishvanand.workers.dev/privacy")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        #else
        VStack(alignment: .leading, spacing: 8) {
            Link("Cloudflare Privacy Policy", destination: Self.cloudflarePrivacyPolicy)
            Link("Edge Speed Privacy Policy", destination: Self.appPrivacyPolicy)
        }
        #endif
    }

    @ViewBuilder private var buttons: some View {
        if asksToContinue {
            VStack(spacing: 12) {
                Button(action: onContinue) {
                    Text("Continue")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 24)
                }
                .buttonStyle(.glassProminent)
                .macGlassShape()
                .defaultActionShortcut()
                Button(action: onClose) {
                    Text("Not Now")
                        .frame(maxWidth: .infinity, minHeight: 24)
                }
                .buttonStyle(.glass)
                .macGlassShape()
                .cancelActionShortcut()
            }
        } else {
            Button(action: onClose) {
                Text("Done")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 24)
            }
            .buttonStyle(.glassProminent)
            .macGlassShape()
            .defaultActionShortcut()
        }
    }
}

private extension View {
    /// A tvOS ScrollView only scrolls to focusable content, and the remote
    /// moves focus only between focusable views. Without this the notice's
    /// paragraphs above Continue could never be scrolled back into view.
    @ViewBuilder func remoteReadable() -> some View {
        #if os(tvOS)
        focusable()
        #else
        self
        #endif
    }

    /// On macOS the glass button styles otherwise fall back to a flat,
    /// small-radius push button; a capsule at extra-large size is the Liquid
    /// Glass button iOS draws by default.
    @ViewBuilder func macGlassShape() -> some View {
        #if os(macOS)
        buttonBorderShape(.capsule)
            .controlSize(.extraLarge)
        #else
        self
        #endif
    }

    /// Return and Escape on iPad keyboards and the Mac; tvOS has no keyboard
    /// shortcuts.
    @ViewBuilder func defaultActionShortcut() -> some View {
        #if os(tvOS)
        self
        #else
        keyboardShortcut(.defaultAction)
        #endif
    }

    @ViewBuilder func cancelActionShortcut() -> some View {
        #if os(tvOS)
        self
        #else
        keyboardShortcut(.cancelAction)
        #endif
    }
}

// MARK: - Plan speed settings

private struct PlanSpeedSettingsView: View {
    @Binding var downloadMbps: Double
    @Binding var uploadMbps: Double
    @Environment(\.dismiss) private var dismiss
    @State private var downloadInput = ""
    @State private var uploadInput = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    speedField(title: String(localized: "Download (Mbps)"), text: $downloadInput)
                    speedField(title: String(localized: "Upload (Mbps)"), text: $uploadInput)
                } footer: {
                    Text("Optional. Stored on this device only. Enter 1000 for 1 Gbps, or leave blank to hide plan comparisons.")
                }

                if downloadMbps > 0 || uploadMbps > 0 {
                    Section {
                        Button("Clear Plan Speed", role: .destructive) {
                            downloadMbps = 0
                            uploadMbps = 0
                            dismiss()
                        }
                    }
                }
            }
            #if !os(tvOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Plan Speed")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        // Text that isn't a speed would otherwise be saved as
                        // "no plan" without a word.
                        .disabled(!Self.isValid(downloadInput) || !Self.isValid(uploadInput))
                }
            }
            .onAppear {
                downloadInput = SpeedFormat.planInputText(downloadMbps)
                uploadInput = SpeedFormat.planInputText(uploadMbps)
            }
        }
    }

    private func speedField(title: String, text: Binding<String>) -> some View {
        TextField(title, text: text)
            #if os(iOS)
            .keyboardType(.decimalPad)
            #endif
    }

    private func save() {
        downloadMbps = SpeedFormat.planMbps(fromInput: downloadInput) ?? 0
        uploadMbps = SpeedFormat.planMbps(fromInput: uploadInput) ?? 0
        dismiss()
    }

    /// Blank clears the plan; anything else has to be a speed.
    private static func isValid(_ input: String) -> Bool {
        input.allSatisfy(\.isWhitespace) || SpeedFormat.planMbps(fromInput: input) != nil
    }
}
