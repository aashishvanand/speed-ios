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

    public var displayName: String {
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
