import Foundation

/// How a run uses the link.
///
/// Raw values are stable storage codes (history, settings, CSV), never shown
/// to users. Use `displayName` for UI.
public enum TestMode: String, Codable, Sendable, CaseIterable {
    /// Six connections for the whole of each phase: what the link can carry.
    case full
    /// As `full`, but each phase stops at `lightBytesPerPhase`.
    case light
    /// One connection: what a single download or video stream gets.
    case singleConnection = "single_connection"

    /// The most body data a light test moves in each direction.
    public static let lightBytesPerPhase = 25_000_000

    /// Whether a run can add the phase that tests both directions at once. A
    /// light test can't: it promises at most `lightBytesPerPhase` each way.
    public var allowsBothDirections: Bool { self != .light }

    public var displayName: String {
        switch self {
        case .full: return String(localized: "Full")
        case .light: return String(localized: "Light")
        case .singleConnection: return String(localized: "Single Connection")
        }
    }

    /// For Shortcuts, which can compare the exact text. Always English, unlike
    /// `displayName`. (The CSV export has its own names: the raw values.)
    public var exportName: String {
        switch self {
        case .full: return "Full"
        case .light: return "Light"
        case .singleConnection: return "Single Connection"
        }
    }
}

extension SpeedTestConfig {
    /// This config, adjusted for `mode`.
    func applying(_ mode: TestMode) -> SpeedTestConfig {
        var copy = self
        switch mode {
        case .full: break
        case .light: copy.maxBytesPerPhase = min(maxBytesPerPhase ?? .max, TestMode.lightBytesPerPhase)
        case .singleConnection: copy.concurrency = 1
        }
        return copy
    }
}
