import Foundation

/// Time presentation: bar identity is always UTC epoch; charts default to exchange-local time
/// with an explicit IANA timezone label (ADR-0039). Device-local time is secondary only.
enum TimeFormat {
    // MARK: - Formatters

    private static let utcFull: DateFormatter = {
        makeFormatter(timeZone: TimeZone(identifier: "UTC")!, format: "yyyy-MM-dd HH:mm:ss")
    }()
    private static let utcShort: DateFormatter = {
        makeFormatter(timeZone: TimeZone(identifier: "UTC")!, format: "yyyy-MM-dd HH:mm")
    }()
    private static let utcTimeOnly: DateFormatter = {
        makeFormatter(timeZone: TimeZone(identifier: "UTC")!, format: "HH:mm:ss")
    }()

    private static let formatterCacheLock = NSLock()
    private static var exchangeFormatterCache: [String: DateFormatter] = [:]

    private static func makeFormatter(timeZone: TimeZone, format: String) -> DateFormatter {
        let f = DateFormatter()
        f.dateFormat = format
        f.timeZone = timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }

    private static func exchangeFormatter(ianaTimeZone: String, format: String) -> DateFormatter {
        let key = "\(ianaTimeZone)|\(format)"
        formatterCacheLock.lock()
        defer { formatterCacheLock.unlock() }
        if let cached = exchangeFormatterCache[key] { return cached }
        let tz = TimeZone(identifier: ianaTimeZone) ?? TimeZone(identifier: "UTC")!
        let f = makeFormatter(timeZone: tz, format: format)
        exchangeFormatterCache[key] = f
        return f
    }

    // MARK: - Canonical identity helpers

    /// UTC epoch milliseconds → Date (bar identity basis).
    static func dateFromEpochMs(_ ms: Double) -> Date {
        Date(timeIntervalSince1970: ms / 1000)
    }

    /// Canonical UTC epoch milliseconds for a Date.
    static func epochMs(from date: Date) -> Double {
        date.timeIntervalSince1970 * 1000
    }

    // MARK: - UTC wall-clock display (kept for selftest / secondary context)

    /// Render epoch ms as UTC wall clock (no local offset). Prefer exchange display for charts.
    static func epochForDisplay(_ ms: Double, short useShort: Bool = false) -> String {
        let d = dateFromEpochMs(ms)
        return (useShort ? utcShort : utcFull).string(from: d)
    }

    static func epochTimeOnly(_ ms: Double) -> String {
        utcTimeOnly.string(from: dateFromEpochMs(ms))
    }

    // MARK: - Market Display Time (exchange-local + IANA label)

    /// Exchange-local rendering of a Canonical Bar Time.
    /// - Returns: time string without zone suffix.
    static func epochForExchangeDisplay(
        _ ms: Double,
        ianaTimeZone: String,
        short useShort: Bool = false
    ) -> String {
        let format = useShort ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd HH:mm:ss"
        return exchangeFormatter(ianaTimeZone: ianaTimeZone, format: format)
            .string(from: dateFromEpochMs(ms))
    }

    static func epochExchangeTimeOnly(_ ms: Double, ianaTimeZone: String) -> String {
        exchangeFormatter(ianaTimeZone: ianaTimeZone, format: "HH:mm:ss")
            .string(from: dateFromEpochMs(ms))
    }

    /// Chart axis label: exchange-local time (no zone — zone is shown once in the chrome).
    static func chartAxisLabel(
        _ ms: Double,
        ianaTimeZone: String,
        timeframe: String
    ) -> String {
        let tf = timeframe.trimmingCharacters(in: .whitespaces)
        if tf.hasSuffix("d") || tf.hasSuffix("w") || tf.hasSuffix("M") || isMonthlyTimeframe(tf) {
            return String(epochForExchangeDisplay(ms, ianaTimeZone: ianaTimeZone, short: true).prefix(10))
        }
        return String(epochExchangeTimeOnly(ms, ianaTimeZone: ianaTimeZone).prefix(5))
    }

    /// Full chart hover label including explicit IANA timezone.
    static func chartHoverLabel(
        _ ms: Double,
        ianaTimeZone: String,
        seqPart: String = ""
    ) -> String {
        let body = epochForExchangeDisplay(ms, ianaTimeZone: ianaTimeZone, short: true)
        return "\(body) \(ianaTimeZone)\(seqPart)"
    }

    /// Secondary device-local context (never bar identity).
    static func epochForDeviceLocalDisplay(_ ms: Double, short useShort: Bool = false) -> String {
        let f = DateFormatter()
        f.dateFormat = useShort ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd HH:mm:ss"
        f.timeZone = .current
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: dateFromEpochMs(ms))
    }

    static func localISONow() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.string(from: Date())
    }

    /// Short zone label for UI chrome (e.g. "America/New_York").
    static func zoneLabel(_ ianaTimeZone: String) -> String {
        ianaTimeZone.isEmpty ? "UTC" : ianaTimeZone
    }
}
