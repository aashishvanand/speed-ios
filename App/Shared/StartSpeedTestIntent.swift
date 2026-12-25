#if !os(tvOS)
import AppIntents
import Observation

/// Opens the app and starts a test: what the Control Center control does.
///
/// Compiled into the app and the widget extension. The extension only
/// describes the control; the system runs `perform` in the app, because the
/// intent opens it. Unlike `RunSpeedTestIntent`, which runs a test in the
/// background and returns the numbers, this shows it on screen.
struct StartSpeedTestIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Speed Test"
    static let description = IntentDescription("Opens Edge Speed and starts a test.")
    static let supportedModes: IntentModes = .foreground(.immediate)
    /// Shortcuts already has Run Speed Test, which can do more there.
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        StartRequest.shared.isPending = true
        return .result()
    }
}

/// A test asked for from outside the app's window, waiting for
/// `SpeedTestView` to start it the way its own button would.
@MainActor
@Observable
final class StartRequest {
    static let shared = StartRequest()

    var isPending = false

    private init() {
        #if DEBUG
        // `-requestStartAfter 3` acts as if the control had been used 3 s after
        // launch, and 0 as if it had launched the app.
        guard UserDefaults.standard.object(forKey: "requestStartAfter") != nil else { return }
        let delay = UserDefaults.standard.double(forKey: "requestStartAfter")
        isPending = delay <= 0
        guard delay > 0 else { return }
        Task {
            try? await Task.sleep(for: .seconds(delay))
            isPending = true
        }
        #endif
    }
}
#endif
