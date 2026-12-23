import Foundation

/// One way of writing a speed, shared by the results screen and history so
/// the same measurement never reads differently in two places.
///
/// Precision scales with magnitude, so slow links don't round to "0":
/// 0.42 Mbps, 4.2 Mbps, 42 Mbps, 420 Mbps, 1.23 Gbps, 12.3 Gbps. Thresholds
/// sit at the rounding boundary, so 999.7 Mbps reads "1.00 Gbps", never
/// "1000 Mbps".
///
/// Numbers follow the region's decimal separator ("4,2 Mbps" in Germany)
/// even though the UI is English-only.
public enum SpeedFormat {
    public static func value(_ mbps: Double, locale: Locale = .current) -> String {
        let mbps = mbps.isFinite ? max(mbps, 0) : 0
        if mbps >= 999.5 {
            let gbps = mbps / 1000
            return number(gbps, fractionDigits: gbps < 9.995 ? 2 : 1, locale: locale)
        }
        if mbps < 0.995 { return number(mbps, fractionDigits: 2, locale: locale) }
        if mbps < 9.95 { return number(mbps, fractionDigits: 1, locale: locale) }
        return number(mbps, fractionDigits: 0, locale: locale)
    }

    public static func unit(_ mbps: Double) -> String {
        mbps.isFinite && mbps >= 999.5 ? "Gbps" : "Mbps"
    }

    /// "42 Mbps".
    public static func text(_ mbps: Double, locale: Locale = .current) -> String {
        "\(value(mbps, locale: locale)) \(unit(mbps))"
    }

    /// "12 ms", "1.6 ms": a duration in milliseconds, in the region's format.
    public static func milliseconds(_ ms: Double, fractionDigits: Int = 0, locale: Locale = .current) -> String {
        "\(number(ms.isFinite ? max(ms, 0) : 0, fractionDigits: fractionDigits, locale: locale)) ms"
    }

    /// A fixed number of decimals in `locale`'s format, without grouping:
    /// a speed or latency never reaches the thousands that would need it.
    public static func number(_ value: Double, fractionDigits: Int, locale: Locale = .current) -> String {
        value.formatted(
            .number
                .precision(.fractionLength(fractionDigits))
                .rounded(rule: .toNearestOrAwayFromZero)
                .grouping(.never)
                .locale(locale)
        )
    }

    /// "1.9 GB": a byte count for "data used".
    public static func bytes(_ count: UInt64, locale: Locale = .current) -> String {
        Int64(clamping: count).formatted(.byteCount(style: .file).locale(locale))
    }

    /// "82% of your 500 Mbps plan", or `nil` when no positive finite plan speed
    /// is configured. Units follow `SpeedFormat.text` (Mbps / Gbps).
    public static func planComparisonText(measuredMbps: Double, planMbps: Double, locale: Locale = .current) -> String? {
        guard planMbps.isFinite, planMbps > 0, measuredMbps.isFinite else { return nil }
        let ratio = max(0, measuredMbps) / planMbps
        let percentDouble = (ratio * 100).rounded()
        guard percentDouble.isFinite, percentDouble >= 0, percentDouble < Double(Int.max) else { return nil }
        let percent = Int(percentDouble)
        return String(localized: "\(percent)% of your \(text(planMbps, locale: locale)) plan", locale: locale)
    }

    /// Estimated responsiveness in round trips per minute (60,000 ÷ loaded
    /// latency in ms), from the IETF "Responsiveness under Working Conditions"
    /// metric concept. Returns `nil` when loaded latency wasn't measured or is
    /// non-positive / non-finite.
    public static func responsivenessRPM(loadedLatencyMs: Double?) -> Int? {
        guard let loadedLatencyMs, loadedLatencyMs.isFinite, loadedLatencyMs > 0 else { return nil }
        let rpm = (60_000.0 / loadedLatencyMs).rounded()
        guard rpm.isFinite, rpm >= 0, rpm < Double(Int.max) else { return nil }
        return Int(rpm)
    }

    /// A saved plan speed as editable text, with the region's decimal
    /// separator. Empty when no plan is set.
    public static func planInputText(_ mbps: Double, locale: Locale = .current) -> String {
        guard mbps.isFinite, mbps > 0 else { return "" }
        return mbps.formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(locale))
    }

    /// The positive speed typed as `input`, or `nil` if it isn't one.
    ///
    /// The region's grouping separator only counts as grouping where it sits
    /// between groups of digits: "1,000" is a thousand in the US and one in
    /// Germany, while "2.5" in Germany is a decimal typed the English way,
    /// not 25.
    public static func planMbps(fromInput input: String, locale: Locale = .current) -> Double? {
        // Digits of any script to ASCII, so "٥٠٠" works too.
        var text = String(input.filter { !$0.isWhitespace }.map { character in
            character.wholeNumberValue.flatMap { (0...9).contains($0) ? Character(String($0)) : nil } ?? character
        })
        let decimal = locale.decimalSeparator ?? "."
        if let grouping = locale.groupingSeparator, !grouping.isEmpty, grouping != decimal {
            let whole = text.components(separatedBy: decimal)[0]
            let groups = whole.components(separatedBy: grouping)
            // Lakh-style grouping ("1,00,000") has pairs before the last three.
            if groups.count > 1, (1...3).contains(groups[0].count), groups.last?.count == 3,
               groups.dropFirst().dropLast().allSatisfy({ (2...3).contains($0.count) }) {
                text = groups.joined() + text.dropFirst(whole.count)
            }
        }
        text = text.replacingOccurrences(of: decimal, with: ".").replacingOccurrences(of: ",", with: ".")
        guard text.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
              let value = Double(text), value.isFinite, value > 0 else { return nil }
        return value
    }
}
