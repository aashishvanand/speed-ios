import Foundation

/// Plain-language summary of what a measured connection can handle, derived
/// from published service requirements and latency-under-load guidance.
///
/// Sources:
/// - **Streaming (Netflix Help Center):**
///   https://help.netflix.com/en/node/306
///   - HD (720p): 3 Mbps or higher
///   - Full HD (1080p): 5 Mbps or higher
///   - Ultra HD (4K): 15 Mbps or higher
/// - **Video calling (Zoom Support):**
///   https://support.zoom.com/hc/en/article?id=zm_kb&sysparm_article=KB0058323
///   - Group 720p HD: 1.8 Mbps download, 2.6 Mbps upload
///   - 1080p HD: 3.0 Mbps download, 3.8 Mbps upload
/// - **Latency rise under load (Waveform Bufferbloat Test):**
///   https://www.waveform.com/tools/bufferbloat
///   - Increase of 60 ms or more (worse than grade B) may affect video calls,
///     gaming, and other real-time applications.
public struct ConnectionSummary: Sendable, Equatable {
    public enum StreamingCapability: Sendable, Equatable {
        /// Enough download bandwidth for `streams` simultaneous 4K streams
        /// (at 15 Mbps per stream, per Netflix).
        case ultraHD4K(streams: Int)
        /// Enough for Full HD (1080p) streaming (5 Mbps, per Netflix).
        case fullHD1080p
        /// Enough for HD (720p) streaming (3 Mbps, per Netflix).
        case hd720p
        /// Below Netflix's 3 Mbps minimum for HD (720p) streaming.
        case belowHD
    }

    public enum VideoCallCapability: Sendable, Equatable {
        /// Loaded latency rose by 60 ms or more (Waveform worse-than-B range),
        /// so calls may stutter when the connection is busy.
        case mayStutterUnderLoad
        /// Below Zoom's group 720p HD requirement (1.8 Mbps down / 2.6 Mbps up).
        case limitedBandwidth
        /// Meets Zoom's 1080p HD requirement (3.0 Mbps down / 3.8 Mbps up) with
        /// loaded-latency rise below 60 ms.
        case smoothHD1080p
        /// Meets Zoom's group 720p HD requirement (1.8 Mbps down / 2.6 Mbps up)
        /// with loaded-latency rise below 60 ms.
        case smoothHD720p
    }

    public static let netflixHDMbps = 3.0
    public static let netflixFullHDMbps = 5.0
    public static let netflix4KMbps = 15.0

    public static let zoomGroup720pDownloadMbps = 1.8
    public static let zoomGroup720pUploadMbps = 2.6
    public static let zoom1080pDownloadMbps = 3.0
    public static let zoom1080pUploadMbps = 3.8

    /// Waveform threshold above which latency rise may affect real-time apps.
    public static let realTimeLoadedIncreaseThresholdMs = 60.0

    public var streaming: StreamingCapability
    public var videoCalls: VideoCallCapability

    public init(downloadMbps: Double, uploadMbps: Double, loadedLatencyIncreaseMs: Double) {
        let down = downloadMbps.isFinite ? max(0, downloadMbps) : 0
        let up = uploadMbps.isFinite ? max(0, uploadMbps) : 0
        let increase = loadedLatencyIncreaseMs.isFinite ? max(0, loadedLatencyIncreaseMs) : 0

        if down >= Self.netflix4KMbps {
            self.streaming = .ultraHD4K(streams: Int(down / Self.netflix4KMbps))
        } else if down >= Self.netflixFullHDMbps {
            self.streaming = .fullHD1080p
        } else if down >= Self.netflixHDMbps {
            self.streaming = .hd720p
        } else {
            self.streaming = .belowHD
        }

        if increase >= Self.realTimeLoadedIncreaseThresholdMs {
            self.videoCalls = .mayStutterUnderLoad
        } else if down >= Self.zoom1080pDownloadMbps && up >= Self.zoom1080pUploadMbps {
            self.videoCalls = .smoothHD1080p
        } else if down >= Self.zoomGroup720pDownloadMbps && up >= Self.zoomGroup720pUploadMbps {
            self.videoCalls = .smoothHD720p
        } else {
            self.videoCalls = .limitedBandwidth
        }
    }

    /// Returns `nil` when quality grades or loaded latency were not measured.
    public init?(result: TestResult) {
        guard result.quality != nil else { return nil }
        let loadedMedians = [result.downloadLoadedLatency?.medianMs, result.uploadLoadedLatency?.medianMs].compactMap { $0 }
        guard let maxLoaded = loadedMedians.max() else { return nil }
        let increase = max(0, maxLoaded - result.idleLatency.medianMs)
        self.init(
            downloadMbps: result.download.p90Mbps,
            uploadMbps: result.upload.p90Mbps,
            loadedLatencyIncreaseMs: increase
        )
    }
}
