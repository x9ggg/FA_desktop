import Foundation

// MARK: - Trading calendar seam (freshness + continuity)

/// Trading-calendar seam used by Data-Quality Gate and interval derivation.
/// Unknown calendars must not assert freshness (glossary: Market Data Freshness).
protocol TradingCalendarProviding: Sendable {
    /// Whether a known calendar exists for the exchange/session key.
    func isCalendarKnown(forExchange exchange: String) -> Bool

    /// Whether a known calendar exists for a Market Series session key.
    func isCalendarKnown(sessionKey: String) -> Bool

    /// Expected close time (UTC epoch ms) for a bar that opened at `openMs` on `timeframe`.
    /// Returns nil when the calendar cannot establish the boundary.
    func expectedCloseMs(openMs: Double, timeframe: String, sessionKey: String) -> Double?

    /// Expected open of the next bar after a closed bar that opened at `openMs`.
    /// For continuous sessions this is typically the previous close; for equities it skips closed sessions.
    func expectedNextOpenMs(afterOpenMs openMs: Double, timeframe: String, sessionKey: String) -> Double?

    /// Whether the interval between two consecutive closed-bar opens is an explained session gap
    /// (weekend, holiday, planned closure) rather than an unexplained continuity break.
    func isExplainedGap(
        previousOpenMs: Double,
        nextOpenMs: Double,
        timeframe: String,
        sessionKey: String
    ) -> Bool
}

// Default protocol helpers so existing unknown calendar stays minimal.
extension TradingCalendarProviding {
    func isCalendarKnown(sessionKey: String) -> Bool {
        isCalendarKnown(forExchange: sessionKey)
    }

    func expectedCloseMs(openMs: Double, timeframe: String, sessionKey: String) -> Double? {
        guard isCalendarKnown(sessionKey: sessionKey) else { return nil }
        guard let seconds = timeframeToSeconds(timeframe) else {
            if isMonthlyTimeframe(timeframe) {
                return monthlyCloseMs(openMs: openMs)
            }
            return nil
        }
        return openMs + Double(seconds) * 1000
    }

    func expectedNextOpenMs(afterOpenMs openMs: Double, timeframe: String, sessionKey: String) -> Double? {
        expectedCloseMs(openMs: openMs, timeframe: timeframe, sessionKey: sessionKey)
    }

    func isExplainedGap(
        previousOpenMs: Double,
        nextOpenMs: Double,
        timeframe: String,
        sessionKey: String
    ) -> Bool {
        // Explained only when `next` is exactly the calendar's next expected open.
        // Multi-step holes inside a trading session are unexplained missing bars;
        // weekends/holidays are already skipped inside `expectedNextOpenMs`.
        guard let expected = expectedNextOpenMs(
            afterOpenMs: previousOpenMs,
            timeframe: timeframe,
            sessionKey: sessionKey
        ) else {
            return false
        }
        return abs(nextOpenMs - expected) <= 1
    }
}

private func monthlyCloseMs(openMs: Double) -> Double {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    let open = Date(timeIntervalSince1970: openMs / 1000)
    let close = cal.date(byAdding: .month, value: 1, to: open)
        ?? open.addingTimeInterval(30 * 86_400)
    return close.timeIntervalSince1970 * 1000
}

/// Default production calendar: no session claims freshness or explained gaps.
struct UnknownTradingCalendar: TradingCalendarProviding {
    func isCalendarKnown(forExchange exchange: String) -> Bool { false }

    func isCalendarKnown(sessionKey: String) -> Bool { false }

    func expectedCloseMs(openMs: Double, timeframe: String, sessionKey: String) -> Double? { nil }

    func expectedNextOpenMs(afterOpenMs openMs: Double, timeframe: String, sessionKey: String) -> Double? {
        nil
    }

    func isExplainedGap(
        previousOpenMs: Double,
        nextOpenMs: Double,
        timeframe: String,
        sessionKey: String
    ) -> Bool {
        false
    }
}

/// Continuous 24×7 calendar (crypto and similar). Knows every fixed-duration step.
struct ContinuousTradingCalendar: TradingCalendarProviding {
    func isCalendarKnown(forExchange exchange: String) -> Bool { true }

    func isCalendarKnown(sessionKey: String) -> Bool { true }

    // Uses protocol defaults for expectedClose / nextOpen / explained gap.
}

/// Weekday continuous calendar in a fixed IANA zone (FX-style: no weekend bars).
/// Gaps that span Saturday/Sunday in the zone are explained; mid-week missing steps are not.
struct WeekdayTradingCalendar: TradingCalendarProviding {
    var ianaTimeZone: String

    private var timeZone: TimeZone {
        TimeZone(identifier: ianaTimeZone) ?? TimeZone(identifier: "UTC")!
    }

    func isCalendarKnown(forExchange exchange: String) -> Bool { true }

    func isCalendarKnown(sessionKey: String) -> Bool { true }

    func expectedCloseMs(openMs: Double, timeframe: String, sessionKey: String) -> Double? {
        guard let seconds = timeframeToSeconds(timeframe) else { return nil }
        return openMs + Double(seconds) * 1000
    }

    func expectedNextOpenMs(afterOpenMs openMs: Double, timeframe: String, sessionKey: String) -> Double? {
        guard let seconds = timeframeToSeconds(timeframe) else { return nil }
        let stepMs = Double(seconds) * 1000
        var candidate = openMs + stepMs
        // Skip weekend open times (Sat/Sun in exchange zone).
        for _ in 0..<400 {
            if isWeekdayOpen(candidate) { return candidate }
            candidate += stepMs
        }
        return nil
    }

    func isExplainedGap(
        previousOpenMs: Double,
        nextOpenMs: Double,
        timeframe: String,
        sessionKey: String
    ) -> Bool {
        guard let expected = expectedNextOpenMs(
            afterOpenMs: previousOpenMs,
            timeframe: timeframe,
            sessionKey: sessionKey
        ) else {
            return false
        }
        return abs(nextOpenMs - expected) <= 1
    }

    private func isWeekdayOpen(_ openMs: Double) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let date = Date(timeIntervalSince1970: openMs / 1000)
        let weekday = cal.component(.weekday, from: date) // 1 = Sunday
        return weekday != 1 && weekday != 7
    }
}

/// Exchange-session calendar for mainland China and Hong Kong equities. It models the
/// morning/afternoon auction windows and deterministic recurring exchange holidays; one-off
/// closures can be injected by date without changing the rule implementation.
struct RegionalEquityTradingCalendar: TradingCalendarProviding {
    enum Region: Sendable {
        case cnAShare
        case hongKong
    }

    var region: Region
    var additionalHolidays: Set<String> = []

    private var ianaTimeZone: String {
        switch region {
        case .cnAShare: return "Asia/Shanghai"
        case .hongKong: return "Asia/Hong_Kong"
        }
    }

    private var sessionWindows: [(start: Int, end: Int)] {
        switch region {
        case .cnAShare: return [(9 * 60 + 30, 11 * 60 + 30), (13 * 60, 15 * 60)]
        case .hongKong: return [(9 * 60 + 30, 12 * 60), (13 * 60, 16 * 60)]
        }
    }

    func isCalendarKnown(forExchange exchange: String) -> Bool { true }
    func isCalendarKnown(sessionKey: String) -> Bool { true }

    func expectedCloseMs(openMs: Double, timeframe: String, sessionKey: String) -> Double? {
        guard let seconds = timeframeToSeconds(timeframe) else { return nil }
        return openMs + Double(seconds) * 1_000
    }

    func expectedNextOpenMs(afterOpenMs openMs: Double, timeframe: String, sessionKey: String) -> Double? {
        guard let seconds = timeframeToSeconds(timeframe) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: ianaTimeZone)!
        let sourceDate = Date(timeIntervalSince1970: openMs / 1_000)

        if seconds >= 86_400 {
            for offset in 1...370 {
                guard let candidate = calendar.date(byAdding: .day, value: offset, to: sourceDate) else {
                    continue
                }
                if isTradingDay(candidate, calendar: calendar) {
                    return candidate.timeIntervalSince1970 * 1_000
                }
            }
            return nil
        }

        for dayOffset in 0...370 {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: sourceDate) else {
                continue
            }
            let dayStart = calendar.startOfDay(for: day)
            guard isTradingDay(dayStart, calendar: calendar) else { continue }
            for window in sessionWindows {
                var minute = window.start
                while minute < window.end {
                    guard let candidate = calendar.date(
                        bySettingHour: minute / 60,
                        minute: minute % 60,
                        second: 0,
                        of: dayStart
                    ) else { break }
                    let candidateMs = candidate.timeIntervalSince1970 * 1_000
                    if candidateMs > openMs + 1 { return candidateMs }
                    minute += max(1, seconds / 60)
                }
            }
        }
        return nil
    }

    func isExplainedGap(
        previousOpenMs: Double,
        nextOpenMs: Double,
        timeframe: String,
        sessionKey: String
    ) -> Bool {
        guard let expected = expectedNextOpenMs(
            afterOpenMs: previousOpenMs,
            timeframe: timeframe,
            sessionKey: sessionKey
        ) else { return false }
        return abs(nextOpenMs - expected) <= 1
    }

    private func isTradingDay(_ date: Date, calendar: Calendar) -> Bool {
        let weekday = calendar.component(.weekday, from: date)
        guard weekday != 1 && weekday != 7 else { return false }
        let day = String(
            format: "%04d-%02d-%02d",
            calendar.component(.year, from: date),
            calendar.component(.month, from: date),
            calendar.component(.day, from: date)
        )
        guard !additionalHolidays.contains(day) else { return false }
        return !RegionalEquityHolidayRules.isFullClosure(date, region: region, calendar: calendar)
    }
}

/// Recurring exchange-closure rules. These deliberately cover only full-day closures;
/// unexpected emergency closures remain injectable and an unrecognized observed timestamp
/// makes evidence continuity fail closed.
private enum RegionalEquityHolidayRules {
    static func isFullClosure(
        _ date: Date,
        region: RegionalEquityTradingCalendar.Region,
        calendar: Calendar
    ) -> Bool {
        let month = calendar.component(.month, from: date)
        let day = calendar.component(.day, from: date)
        switch region {
        case .cnAShare:
            if isObservedFixedHoliday(date, month: 1, day: 1, calendar: calendar) { return true }
            if month == 5 && (1...3).contains(day) { return true }
            if month == 10 && (1...7).contains(day) { return true }
            if month == 4 && day == qingmingDay(year: calendar.component(.year, from: date)) {
                return true
            }
            let lunar = lunarComponents(for: date, timeZone: calendar.timeZone)
            if lunar.month == 1 && (1...7).contains(lunar.day) { return true }
            if lunar.month == 5 && lunar.day == 5 { return true }
            if lunar.month == 8 && lunar.day == 15 { return true }
            return false

        case .hongKong:
            if isObservedFixedHoliday(date, month: 1, day: 1, calendar: calendar)
                || isObservedFixedHoliday(date, month: 5, day: 1, calendar: calendar)
                || isObservedFixedHoliday(date, month: 7, day: 1, calendar: calendar)
                || isObservedFixedHoliday(date, month: 10, day: 1, calendar: calendar)
                || isObservedFixedHoliday(date, month: 12, day: 25, calendar: calendar)
                || isObservedFixedHoliday(date, month: 12, day: 26, calendar: calendar) {
                return true
            }
            let year = calendar.component(.year, from: date)
            if let easter = easterSunday(year: year, calendar: calendar),
               let goodFriday = calendar.date(byAdding: .day, value: -2, to: easter),
               let easterMonday = calendar.date(byAdding: .day, value: 1, to: easter) {
                let target = dayString(date, calendar: calendar)
                if target == dayString(goodFriday, calendar: calendar)
                    || target == dayString(easterMonday, calendar: calendar) { return true }
            }
            if month == 4 && day == qingmingDay(year: year) { return true }
            let lunar = lunarComponents(for: date, timeZone: calendar.timeZone)
            if lunar.month == 1 && (1...3).contains(lunar.day) { return true }
            if lunar.month == 4 && lunar.day == 8 { return true }
            if lunar.month == 5 && lunar.day == 5 { return true }
            if lunar.month == 8 && lunar.day == 16 { return true }
            if lunar.month == 9 && lunar.day == 9 { return true }
            return false
        }
    }

    private static func lunarComponents(for date: Date, timeZone: TimeZone) -> (month: Int, day: Int) {
        var lunar = Calendar(identifier: .chinese)
        lunar.timeZone = timeZone
        return (
            lunar.component(.month, from: date),
            lunar.component(.day, from: date)
        )
    }

    private static func isObservedFixedHoliday(
        _ date: Date,
        month: Int,
        day: Int,
        calendar: Calendar
    ) -> Bool {
        let year = calendar.component(.year, from: date)
        guard let fixed = calendar.date(
            from: DateComponents(year: year, month: month, day: day, hour: 12)
        ) else { return false }
        let weekday = calendar.component(.weekday, from: fixed)
        let observed: Date
        if weekday == 1 {
            observed = calendar.date(byAdding: .day, value: 1, to: fixed) ?? fixed
        } else if weekday == 7 {
            observed = calendar.date(byAdding: .day, value: 2, to: fixed) ?? fixed
        } else {
            observed = fixed
        }
        return dayString(date, calendar: calendar) == dayString(observed, calendar: calendar)
            || dayString(date, calendar: calendar) == dayString(fixed, calendar: calendar)
    }

    private static func qingmingDay(year: Int) -> Int {
        let y = year % 100
        let coefficient = year >= 2000 ? 4.81 : 5.59
        return Int((Double(y) * 0.2422 + coefficient).rounded(.down)) - Int(Double(y / 4))
    }

    private static func easterSunday(year: Int, calendar: Calendar) -> Date? {
        let a = year % 19, b = year / 100, c = year % 100
        let d = b / 4, e = b % 4, f = (b + 8) / 25, g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30
        let i = c / 4, k = c % 4, l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let month = (h + l - 7 * m + 114) / 31
        let day = ((h + l - 7 * m + 114) % 31) + 1
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
    }

    private static func dayString(_ date: Date, calendar: Calendar) -> String {
        String(
            format: "%04d-%02d-%02d",
            calendar.component(.year, from: date),
            calendar.component(.month, from: date),
            calendar.component(.day, from: date)
        )
    }
}

/// US equity RTH-style calendar: regular session windows + calculated NYSE holidays +
/// caller-supplied exceptional closures, all in a DST-aware exchange zone.
/// Session: Mon–Fri 09:30–16:00 America/New_York. Bars may only open inside RTH.
struct USEquityTradingCalendar: TradingCalendarProviding {
    var ianaTimeZone: String = "America/New_York"
    /// Holidays as `yyyy-MM-dd` in the exchange zone.
    var holidays: Set<String>

    private var timeZone: TimeZone {
        TimeZone(identifier: ianaTimeZone) ?? TimeZone(identifier: "America/New_York")!
    }

    init(holidays: Set<String> = []) {
        self.holidays = holidays
    }

    func isCalendarKnown(forExchange exchange: String) -> Bool { true }

    func isCalendarKnown(sessionKey: String) -> Bool {
        sessionKey == "us_equity" || sessionKey == "NYSE" || sessionKey == "NASDAQ" || !sessionKey.isEmpty
    }

    func expectedCloseMs(openMs: Double, timeframe: String, sessionKey: String) -> Double? {
        guard let seconds = timeframeToSeconds(timeframe) else { return nil }
        return openMs + Double(seconds) * 1000
    }

    func expectedNextOpenMs(afterOpenMs openMs: Double, timeframe: String, sessionKey: String) -> Double? {
        guard let seconds = timeframeToSeconds(timeframe) else { return nil }
        let stepMs = Double(seconds) * 1000
        var candidate = openMs + stepMs
        for _ in 0..<10_000 {
            if isValidBarOpen(candidate, timeframe: timeframe) { return candidate }
            candidate += stepMs
        }
        return nil
    }

    func isExplainedGap(
        previousOpenMs: Double,
        nextOpenMs: Double,
        timeframe: String,
        sessionKey: String
    ) -> Bool {
        guard let expected = expectedNextOpenMs(
            afterOpenMs: previousOpenMs,
            timeframe: timeframe,
            sessionKey: sessionKey
        ) else {
            return false
        }
        return abs(nextOpenMs - expected) <= 1
    }

    /// Whether `openMs` falls inside regular trading hours on a non-holiday weekday.
    func isValidBarOpen(_ openMs: Double) -> Bool {
        isValidBarOpen(openMs, timeframe: "1m")
    }

    private func isValidBarOpen(_ openMs: Double, timeframe: String) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let date = Date(timeIntervalSince1970: openMs / 1000)
        let weekday = cal.component(.weekday, from: date)
        if weekday == 1 || weekday == 7 { return false }
        let day = dayString(date, calendar: cal)
        if holidays.contains(day) || USEquityHolidayRules.isFullClosure(date, calendar: cal) {
            return false
        }
        if let seconds = timeframeToSeconds(timeframe), seconds >= 86_400 {
            return true
        }
        let minutes = cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date)
        let closeMinutes = USEquityHolidayRules.isEarlyClose(date, calendar: cal)
            ? 13 * 60
            : 16 * 60
        // 09:30 inclusive … session close exclusive as bar open.
        return minutes >= 9 * 60 + 30 && minutes < closeMinutes
    }

    private func dayString(_ date: Date, calendar: Calendar) -> String {
        let y = calendar.component(.year, from: date)
        let m = calendar.component(.month, from: date)
        let d = calendar.component(.day, from: date)
        return String(format: "%04d-%02d-%02d", y, m, d)
    }
}

/// Deterministic NYSE full-day/early-close rules. Exceptional one-off closures remain
/// injectable through `USEquityTradingCalendar.holidays`.
private enum USEquityHolidayRules {
    static func isFullClosure(_ date: Date, calendar: Calendar) -> Bool {
        let year = calendar.component(.year, from: date)
        let target = dayString(date, calendar: calendar)
        // Include adjacent years because an observed New Year's Day may land on Dec 31.
        return holidayDays(year: year - 1, calendar: calendar).contains(target)
            || holidayDays(year: year, calendar: calendar).contains(target)
            || holidayDays(year: year + 1, calendar: calendar).contains(target)
    }

    static func isEarlyClose(_ date: Date, calendar: Calendar) -> Bool {
        let year = calendar.component(.year, from: date)
        let target = dayString(date, calendar: calendar)
        var days = Set<String>()

        // NYSE schedules the Independence early close on July 3 only when July 3 is
        // itself a regular weekday session; it does not roll back to Friday when 7/4
        // is a Monday/Sunday observed holiday.
        if let july3 = makeDate(year: year, month: 7, day: 3, calendar: calendar) {
            let weekday = calendar.component(.weekday, from: july3)
            if weekday != 1 && weekday != 7
                && !isFullClosure(july3, calendar: calendar) {
                days.insert(dayString(july3, calendar: calendar))
            }
        }
        // Friday immediately after Thanksgiving.
        if let thanksgiving = nthWeekday(
            ordinal: 4, weekday: 5, month: 11, year: year, calendar: calendar
        ), let friday = calendar.date(byAdding: .day, value: 1, to: thanksgiving) {
            days.insert(dayString(friday, calendar: calendar))
        }
        // Christmas Eve when it is an ordinary weekday session.
        if let christmasEve = makeDate(year: year, month: 12, day: 24, calendar: calendar) {
            let weekday = calendar.component(.weekday, from: christmasEve)
            if weekday != 1 && weekday != 7
                && !isFullClosure(christmasEve, calendar: calendar) {
                days.insert(dayString(christmasEve, calendar: calendar))
            }
        }
        return days.contains(target)
    }

    private static func holidayDays(year: Int, calendar: Calendar) -> Set<String> {
        var dates: [Date] = []
        if let newYear = makeDate(year: year, month: 1, day: 1, calendar: calendar) {
            dates.append(observedFixedHoliday(newYear, calendar: calendar))
        }
        if let mlk = nthWeekday(ordinal: 3, weekday: 2, month: 1, year: year, calendar: calendar) {
            dates.append(mlk)
        }
        if let presidents = nthWeekday(ordinal: 3, weekday: 2, month: 2, year: year, calendar: calendar) {
            dates.append(presidents)
        }
        if let easter = easterSunday(year: year, calendar: calendar),
           let goodFriday = calendar.date(byAdding: .day, value: -2, to: easter) {
            dates.append(goodFriday)
        }
        if let memorial = lastWeekday(weekday: 2, month: 5, year: year, calendar: calendar) {
            dates.append(memorial)
        }
        if year >= 2022,
           let juneteenth = makeDate(year: year, month: 6, day: 19, calendar: calendar) {
            dates.append(observedFixedHoliday(juneteenth, calendar: calendar))
        }
        if let independence = makeDate(year: year, month: 7, day: 4, calendar: calendar) {
            dates.append(observedFixedHoliday(independence, calendar: calendar))
        }
        if let labor = nthWeekday(ordinal: 1, weekday: 2, month: 9, year: year, calendar: calendar) {
            dates.append(labor)
        }
        if let thanksgiving = nthWeekday(
            ordinal: 4, weekday: 5, month: 11, year: year, calendar: calendar
        ) {
            dates.append(thanksgiving)
        }
        if let christmas = makeDate(year: year, month: 12, day: 25, calendar: calendar) {
            dates.append(observedFixedHoliday(christmas, calendar: calendar))
        }
        return Set(dates.map { dayString($0, calendar: calendar) })
    }

    private static func observedFixedHoliday(_ date: Date, calendar: Calendar) -> Date {
        switch calendar.component(.weekday, from: date) {
        case 1: return calendar.date(byAdding: .day, value: 1, to: date) ?? date
        case 7: return calendar.date(byAdding: .day, value: -1, to: date) ?? date
        default: return date
        }
    }

    private static func nthWeekday(
        ordinal: Int,
        weekday: Int,
        month: Int,
        year: Int,
        calendar: Calendar
    ) -> Date? {
        guard let first = makeDate(year: year, month: month, day: 1, calendar: calendar) else {
            return nil
        }
        let firstWeekday = calendar.component(.weekday, from: first)
        let offset = (weekday - firstWeekday + 7) % 7 + (ordinal - 1) * 7
        return calendar.date(byAdding: .day, value: offset, to: first)
    }

    private static func lastWeekday(
        weekday: Int,
        month: Int,
        year: Int,
        calendar: Calendar
    ) -> Date? {
        guard let nextMonth = calendar.date(
            from: DateComponents(year: year, month: month + 1, day: 1)
        ), let last = calendar.date(byAdding: .day, value: -1, to: nextMonth) else {
            return nil
        }
        let lastWeekday = calendar.component(.weekday, from: last)
        let offset = (lastWeekday - weekday + 7) % 7
        return calendar.date(byAdding: .day, value: -offset, to: last)
    }

    /// Anonymous Gregorian computus; sufficient for Good Friday closure calculation.
    private static func easterSunday(year: Int, calendar: Calendar) -> Date? {
        let a = year % 19
        let b = year / 100
        let c = year % 100
        let d = b / 4
        let e = b % 4
        let f = (b + 8) / 25
        let g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30
        let i = c / 4
        let k = c % 4
        let l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let month = (h + l - 7 * m + 114) / 31
        let day = ((h + l - 7 * m + 114) % 31) + 1
        return makeDate(year: year, month: month, day: day, calendar: calendar)
    }

    private static func makeDate(
        year: Int,
        month: Int,
        day: Int,
        calendar: Calendar
    ) -> Date? {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
    }

    private static func dayString(_ date: Date, calendar: Calendar) -> String {
        String(
            format: "%04d-%02d-%02d",
            calendar.component(.year, from: date),
            calendar.component(.month, from: date),
            calendar.component(.day, from: date)
        )
    }
}

/// Composite calendar used in production: maps known session keys to concrete rules.
struct CompositeTradingCalendar: TradingCalendarProviding {
    var continuous = ContinuousTradingCalendar()
    var usEquity = USEquityTradingCalendar()
    var fx = WeekdayTradingCalendar(ianaTimeZone: "America/New_York")
    var cnEquity = RegionalEquityTradingCalendar(region: .cnAShare)
    var hkEquity = RegionalEquityTradingCalendar(region: .hongKong)

    func isCalendarKnown(forExchange exchange: String) -> Bool {
        isCalendarKnown(sessionKey: MarketSessionDefaults.sessionRules(forExchange: exchange).sessionKey)
    }

    func isCalendarKnown(sessionKey: String) -> Bool {
        switch sessionKey {
        case "crypto_24x7", "us_equity", "fx_weekday", "commodity_us", "cn_a_share", "hk_equity":
            return true
        default:
            return false
        }
    }

    func expectedCloseMs(openMs: Double, timeframe: String, sessionKey: String) -> Double? {
        calendar(for: sessionKey)?.expectedCloseMs(
            openMs: openMs, timeframe: timeframe, sessionKey: sessionKey
        )
    }

    func expectedNextOpenMs(afterOpenMs openMs: Double, timeframe: String, sessionKey: String) -> Double? {
        calendar(for: sessionKey)?.expectedNextOpenMs(
            afterOpenMs: openMs, timeframe: timeframe, sessionKey: sessionKey
        )
    }

    func isExplainedGap(
        previousOpenMs: Double,
        nextOpenMs: Double,
        timeframe: String,
        sessionKey: String
    ) -> Bool {
        calendar(for: sessionKey)?.isExplainedGap(
            previousOpenMs: previousOpenMs,
            nextOpenMs: nextOpenMs,
            timeframe: timeframe,
            sessionKey: sessionKey
        ) ?? false
    }

    private func calendar(for sessionKey: String) -> (any TradingCalendarProviding)? {
        switch sessionKey {
        case "crypto_24x7", "commodity_us":
            // Metals/energy feeds via TVC/COMEX often include near-continuous hours;
            // use continuous stepping so ordinary gold bars are not false-gapped.
            return continuous
        case "us_equity":
            return usEquity
        case "fx_weekday":
            return fx
        case "cn_a_share":
            return cnEquity
        case "hk_equity":
            return hkEquity
        default:
            return nil
        }
    }
}
