import Foundation

/// The history as CSV, for the apps' Export buttons.
///
/// Oldest first, so a spreadsheet reads it as a timeline. Fields are escaped
/// per RFC 4180, and free text that a spreadsheet would evaluate as a
/// formula is neutralized first: ISP names come from Cloudflare's `/meta`
/// and place names are typed in, and a value like `=HYPERLINK(…)` must open as text, not run.
public enum HistoryCSV {
    public static let header = "date,connection,download_mbps,upload_mbps,latency_ms,jitter_ms,isp,download_loaded_latency_ms,upload_loaded_latency_ms,colo,city,bytes_transferred,video_streaming,online_gaming,video_chatting,test_type,name,both_directions_loaded_latency_ms"

    public static func csv(_ entries: [TestHistoryEntry]) -> String {
        csv(entries.map(Row.init))
    }

    /// One exported row, detached from SwiftData so it can be built and
    /// tested without a model container.
    public struct Row: Sendable {
        public var date: Date
        public var connection: String
        public var downloadMbps: Double
        public var uploadMbps: Double
        public var latencyMs: Double
        public var jitterMs: Double?
        public var isp: String?
        public var downloadLoadedLatencyMs: Double?
        public var uploadLoadedLatencyMs: Double?
        public var colo: String?
        public var city: String?
        public var bytesTransferred: Int64?
        public var videoStreaming: String?
        public var onlineGaming: String?
        public var videoChatting: String?
        /// `TestMode` raw value.
        public var testType: String
        /// The name the user gave the result.
        public var placeName: String?
        /// Empty when the run didn't test both directions at once.
        public var bothDirectionsLoadedLatencyMs: Double?

        public init(
            date: Date,
            connection: String,
            downloadMbps: Double,
            uploadMbps: Double,
            latencyMs: Double,
            jitterMs: Double?,
            isp: String?,
            downloadLoadedLatencyMs: Double? = nil,
            uploadLoadedLatencyMs: Double? = nil,
            colo: String? = nil,
            city: String? = nil,
            bytesTransferred: Int64? = nil,
            videoStreaming: String? = nil,
            onlineGaming: String? = nil,
            videoChatting: String? = nil,
            testType: String = TestMode.full.rawValue,
            placeName: String? = nil,
            bothDirectionsLoadedLatencyMs: Double? = nil
        ) {
            self.date = date
            self.connection = connection
            self.downloadMbps = downloadMbps
            self.uploadMbps = uploadMbps
            self.latencyMs = latencyMs
            self.jitterMs = jitterMs
            self.isp = isp
            self.downloadLoadedLatencyMs = downloadLoadedLatencyMs
            self.uploadLoadedLatencyMs = uploadLoadedLatencyMs
            self.colo = colo
            self.city = city
            self.bytesTransferred = bytesTransferred
            self.videoStreaming = videoStreaming
            self.onlineGaming = onlineGaming
            self.videoChatting = videoChatting
            self.testType = testType
            self.placeName = placeName
            self.bothDirectionsLoadedLatencyMs = bothDirectionsLoadedLatencyMs
        }

        init(_ entry: TestHistoryEntry) {
            let quality = entry.quality
            self.init(
                date: entry.date,
                connection: connectionName(entry.connectionType),
                downloadMbps: entry.downloadMbps,
                uploadMbps: entry.uploadMbps,
                latencyMs: entry.pingMs,
                jitterMs: entry.jitterMs,
                isp: entry.ispName,
                downloadLoadedLatencyMs: entry.downloadLoadedLatencyMs,
                uploadLoadedLatencyMs: entry.uploadLoadedLatencyMs,
                colo: entry.colo,
                city: entry.city,
                bytesTransferred: entry.bytesTransferred,
                videoStreaming: quality?.videoStreaming.rawValue,
                onlineGaming: quality?.onlineGaming.rawValue,
                videoChatting: quality?.videoChatting.rawValue,
                testType: entry.testMode.rawValue,
                placeName: entry.placeName,
                bothDirectionsLoadedLatencyMs: entry.bothDirectionsLoadedLatencyMs
            )
        }
    }

    /// `rows` are newest first, as the history list shows them.
    public static func csv(_ rows: [Row]) -> String {
        let formatter = ISO8601DateFormatter()
        var lines = [header]
        for row in rows.reversed() {
            let fields = [
                formatter.string(from: row.date),
                text(row.connection),
                String(row.downloadMbps),
                String(row.uploadMbps),
                String(row.latencyMs),
                row.jitterMs.map { String($0) } ?? "",
                text(row.isp ?? ""),
                row.downloadLoadedLatencyMs.map { String($0) } ?? "",
                row.uploadLoadedLatencyMs.map { String($0) } ?? "",
                text(row.colo ?? ""),
                text(row.city ?? ""),
                row.bytesTransferred.map { String($0) } ?? "",
                text(row.videoStreaming ?? ""),
                text(row.onlineGaming ?? ""),
                text(row.videoChatting ?? ""),
                text(row.testType),
                text(row.placeName ?? ""),
                row.bothDirectionsLoadedLatencyMs.map { String($0) } ?? "",
            ]
            lines.append(fields.map(escape).joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    /// Free text with a leading `'` when it starts with a character Excel,
    /// Numbers or Sheets would read as the start of a formula (OWASP's CSV
    /// injection list). Numbers and dates are written by us and never need it.
    static func text(_ value: String) -> String {
        guard let first = value.unicodeScalars.first,
              ["=", "+", "-", "@", "\t", "\r"].contains(first) else { return value }
        return "'" + value
    }

    /// RFC 4180: quote a field containing a comma, quote or line break, and
    /// double any quotes inside it.
    static func escape(_ field: String) -> String {
        // Scalars, not Characters: Swift reads "\r\n" as one Character that
        // equals neither "\r" nor "\n", and a comma or quote followed by a
        // combining mark is one Character too.
        guard field.unicodeScalars.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return field }
        return "\"\(field.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    /// Always English, unlike `displayName`, so a file reads the same whatever
    /// the app's language.
    private static func connectionName(_ type: ConnectionType) -> String {
        switch type {
        case .wifi: return "Wi-Fi"
        case .cellular: return "Cellular"
        case .wiredEthernet: return "Ethernet"
        case .other: return "Other"
        case .unknown: return "Unknown"
        }
    }
}
