import Foundation

/// The history as CSV, for the apps' Export buttons.
///
/// Oldest first, so a spreadsheet reads it as a timeline. Fields are escaped
/// per RFC 4180, and free text that a spreadsheet would evaluate as a
/// formula is neutralized first: ISP names come from Cloudflare's `/meta`,
/// and a value like `=HYPERLINK(…)` must open as text, not run.
public enum HistoryCSV {
    public static let header = "date,connection,download_mbps,upload_mbps,latency_ms,jitter_ms,isp"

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

        public init(date: Date, connection: String, downloadMbps: Double, uploadMbps: Double, latencyMs: Double, jitterMs: Double?, isp: String?) {
            self.date = date
            self.connection = connection
            self.downloadMbps = downloadMbps
            self.uploadMbps = uploadMbps
            self.latencyMs = latencyMs
            self.jitterMs = jitterMs
            self.isp = isp
        }

        init(_ entry: TestHistoryEntry) {
            self.init(
                date: entry.date,
                connection: entry.connectionType.displayName,
                downloadMbps: entry.downloadMbps,
                uploadMbps: entry.uploadMbps,
                latencyMs: entry.pingMs,
                jitterMs: entry.jitterMs,
                isp: entry.ispName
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
}
