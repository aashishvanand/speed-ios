import Foundation
import Testing
@testable import CFSpeedKit

@Suite("History CSV export")
struct HistoryCSVTests {
    private func row(
        isp: String?,
        connection: String = "Wi-Fi",
        jitter: Double? = 1.5,
        at seconds: TimeInterval = 0,
        downloadLoadedLatencyMs: Double? = nil,
        uploadLoadedLatencyMs: Double? = nil,
        colo: String? = nil,
        city: String? = nil,
        bytesTransferred: Int64? = nil,
        videoStreaming: String? = nil,
        onlineGaming: String? = nil,
        videoChatting: String? = nil
    ) -> HistoryCSV.Row {
        HistoryCSV.Row(
            date: Date(timeIntervalSince1970: 1_800_000_000 + seconds),
            connection: connection,
            downloadMbps: 487.5, uploadMbps: 92, latencyMs: 11, jitterMs: jitter,
            isp: isp,
            downloadLoadedLatencyMs: downloadLoadedLatencyMs,
            uploadLoadedLatencyMs: uploadLoadedLatencyMs,
            colo: colo,
            city: city,
            bytesTransferred: bytesTransferred,
            videoStreaming: videoStreaming,
            onlineGaming: onlineGaming,
            videoChatting: videoChatting
        )
    }

    private func lines(_ rows: [HistoryCSV.Row]) -> [String] {
        HistoryCSV.csv(rows).components(separatedBy: "\n")
    }

    private let emptyExtras = ",,,,,,,,,full,,"

    @Test func writesAHeaderAndOneLinePerRow() {
        let out = lines([row(
            isp: "Example Fiber",
            downloadLoadedLatencyMs: 21.5,
            uploadLoadedLatencyMs: 28.0,
            colo: "SJC",
            city: "San Jose",
            bytesTransferred: 538_000_000,
            videoStreaming: "Great",
            onlineGaming: "Good",
            videoChatting: "Good"
        )])
        #expect(out == [
            HistoryCSV.header,
            "2027-01-15T08:00:00Z,Wi-Fi,487.5,92.0,11.0,1.5,Example Fiber,21.5,28.0,SJC,San Jose,538000000,Great,Good,Good,full,,",
        ])
    }

    @Test func listsOldestFirst() {
        // Rows arrive newest first, as the history list shows them.
        let out = lines([row(isp: "New", at: 60), row(isp: "Old", at: 0)])
        #expect(out[1].hasSuffix(",Old\(emptyExtras)"))
        #expect(out[2].hasSuffix(",New\(emptyExtras)"))
    }

    @Test func leavesMissingFieldsEmpty() {
        #expect(lines([row(isp: nil, jitter: nil)])[1].hasSuffix(",11.0,,\(emptyExtras)"))
    }

    @Test("Formula-leading text is neutralized", arguments: [
        ("=HYPERLINK(\"http://x\")", "\"'=HYPERLINK(\"\"http://x\"\")\""),
        ("+1 ISP", "'+1 ISP"),
        ("-2+3", "'-2+3"),
        ("@SUM(A1)", "'@SUM(A1)"),
        ("\tTab ISP", "'\tTab ISP"),
        ("\rCR ISP", "\"'\rCR ISP\""),
    ])
    func neutralizesFormulas(isp: String, expected: String) {
        #expect(lines([row(isp: isp)])[1].hasSuffix(",\(expected)\(emptyExtras)"))
    }

    @Test func neutralizesFormulasInColoAndCity() {
        let out = lines([row(isp: "Acme", colo: "=CMD()", city: "+City")])
        #expect(out[1].hasSuffix(",Acme,,,'=CMD(),'+City,,,,,full,,"))
    }

    @Test func namesTheTestType() {
        for mode in TestMode.allCases {
            let entry = TestHistoryEntry(downloadMbps: 1, uploadMbps: 1, pingMs: 1, jitterMs: 1, ispName: nil, connectionType: .wifi, testMode: mode)
            #expect(HistoryCSV.csv([entry]).hasSuffix(",\(mode.rawValue),,"))
        }
    }

    @Test func includesThePlaceName() {
        func csv(_ name: String?) -> String {
            HistoryCSV.csv([TestHistoryEntry(downloadMbps: 1, uploadMbps: 1, pingMs: 1, jitterMs: 1, ispName: nil, connectionType: .wifi, placeName: name)])
        }
        #expect(csv("Living room").hasSuffix(",full,Living room,"))
        #expect(csv("=1+1").hasSuffix(",full,'=1+1,"))
        #expect(csv("Desk, upstairs").hasSuffix(",full,\"Desk, upstairs\","))
    }

    @Test func leavesOrdinaryTextAlone() {
        #expect(HistoryCSV.text("Acme-Net") == "Acme-Net")
        #expect(HistoryCSV.text("A=B") == "A=B")
        #expect(HistoryCSV.text("") == "")
    }

    @Test func escapesCommasAndQuotesPerRFC4180() {
        #expect(lines([row(isp: "Acme, \"Inc\"")])[1].hasSuffix(",\"Acme, \"\"Inc\"\"\"\(emptyExtras)"))
    }

    /// Swift reads "\r\n" as one Character equal to neither "\r" nor "\n",
    /// so a Character-level check would leave this field unquoted.
    @Test(arguments: ["Example\r\nFiber", "Example\nFiber", "Example\rFiber"])
    func quotesEveryLineBreak(isp: String) {
        #expect(HistoryCSV.escape(isp) == "\"\(isp)\"")
    }

    @Test func quotesACommaUnderACombiningMark() {
        // "," + U+0301 is a single Character that isn't ",".
        let field = "Acme,\u{301} Inc"
        #expect(HistoryCSV.escape(field) == "\"\(field)\"")
    }
}
