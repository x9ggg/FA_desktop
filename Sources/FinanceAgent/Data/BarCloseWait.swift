import Foundation

/// 当前系统墙钟毫秒。
func nowLocalMs() -> Int {
    Int(Date().timeIntervalSince1970 * 1000)
}

private let utcCalendar: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()

/// 是否为月线周期（如 "1M"）。单位必须是大写 M——小写 m 是分钟。
func isMonthlyTimeframe(_ timeframe: String) -> Bool {
    let tf = timeframe.trimmingCharacters(in: .whitespaces)
    guard tf.count >= 2, tf.last == "M" else { return false }
    return tf.dropLast().allSatisfy { $0.isASCII && $0.isNumber } && !tf.dropLast().isEmpty
}

/// 周期字符串 → 固定秒数。月线（"1M"）时长不固定，返回 nil，
/// 由调用方（secondsUntilBarCloses / isBarStillForming）用 UTC 日历月计算。
/// 注意：必须区分大小写，否则 "1M" 会被误判为 1 分钟。
func timeframeToSeconds(_ timeframe: String) -> Int? {
    let tf = timeframe.trimmingCharacters(in: .whitespaces)
    if tf.isEmpty { return nil }
    switch tf {
    case "1m": return 60
    case "5m": return 5 * 60
    case "15m": return 15 * 60
    case "1h": return 3600
    case "4h": return 4 * 3600
    case "1d": return 86400
    default: break
    }
    if isMonthlyTimeframe(tf) { return nil }
    guard tf.count >= 2 else { return nil }
    let unit = tf.last!
    let numPart = tf.dropLast()
    guard !numPart.isEmpty,
          numPart.allSatisfy({ $0.isASCII && $0.isNumber }),
          let n = Int(numPart), n > 0
    else { return nil }
    switch unit {
    case "m": return n * 60
    case "h", "H": return n * 3600
    case "d", "D": return n * 86400
    case "w", "W": return n * 7 * 86400
    default: return nil
    }
}

/// 月线收盘时刻：ts_open 按 UTC 日历 +1 个月。
private func monthlyBarCloseMs(tsOpenMs: Int64) -> Int64 {
    let open = Date(timeIntervalSince1970: Double(tsOpenMs) / 1000)
    let close = utcCalendar.date(byAdding: .month, value: 1, to: open)
        ?? open.addingTimeInterval(30 * 86400)
    return Int64((close.timeIntervalSince1970 * 1000).rounded())
}

/// 距离 ts_open 开的这根 K 线收盘还剩多少整秒；周期无法识别返回 nil。
/// 取模算法（抗数据源固定时区偏移）：
///   elapsed == 0 → duration；rem = elapsed % durMs；
///   rem == 0 → (elapsed > 0 ? 0 : duration)；否则 ceil((durMs - rem)/1000)。
/// 月线用 UTC 日历月做绝对收盘时刻判定（月长不固定，取模不适用）。
func secondsUntilBarCloses(tsOpenMs: Double, timeframe: String, nowMs: Int? = nil) -> Int? {
    let now = Int64(nowMs ?? nowLocalMs())
    let ts = Int64(tsOpenMs)

    if isMonthlyTimeframe(timeframe) {
        let closeMs = monthlyBarCloseMs(tsOpenMs: ts)
        if now <= ts { return Int((closeMs - ts) / 1000) } // 未开盘/刚开盘 → 整月
        let remaining = closeMs - now
        if remaining <= 0 { return 0 }
        return Int((remaining + 999) / 1000)
    }

    guard let durationS = timeframeToSeconds(timeframe) else { return nil }
    let durMs = Int64(durationS) * 1000
    let elapsed = now - ts
    if elapsed == 0 { return durationS }
    // Swift 对负数取余时结果可为负，这里修正为非负余数。
    var rem = elapsed % durMs
    if rem < 0 { rem += durMs }
    if rem == 0 { return elapsed > 0 ? 0 : durationS }
    let remaining = durMs - rem
    return Int((remaining + 999) / 1000) // 向上取整
}

/// 最新棒是否仍在形成中。closed == true 直接短路 False（因此对来源数据
/// 只能在 index 0 用 secondsUntilBarCloses 判定，而不能依赖本函数）。
/// 简化说明：A 股 1d 交易时段查询不在此层处理。
func isBarStillForming(_ bar: KlineBar, timeframe: String, nowMs: Int? = nil) -> Bool {
    if bar.closed { return false }
    let now = Int64(nowMs ?? nowLocalMs())
    let ts = Int64(bar.tsOpen)

    let closeMs: Int64
    if isMonthlyTimeframe(timeframe) {
        closeMs = monthlyBarCloseMs(tsOpenMs: ts)
    } else if let s = timeframeToSeconds(timeframe) {
        closeMs = ts + Int64(s) * 1000
    } else {
        return true // 周期无法识别：保守认为仍在形成
    }
    if now >= closeMs { return false }

    // 1d/1w 安全网：服务器时间可能停摆（周末/休市），本机墙钟超收盘 6h 强制判已收盘
    let tf = timeframe.trimmingCharacters(in: .whitespaces).lowercased()
    if tf == "1d" || tf == "1w" {
        let localMs = Int64(nowLocalMs())
        if localMs >= closeMs + 6 * 3600 * 1000 { return false }
    }
    return true
}

/// index 0 是否为真正的形成中棒（排除休市后残留的 closed=false 标记）。
func hasFormingBarAtHead(_ bars: [KlineBar], timeframe: String?, nowMs: Int? = nil) -> Bool {
    guard let first = bars.first else { return false }
    guard let tf = timeframe, !tf.isEmpty else { return !first.closed }
    return isBarStillForming(first, timeframe: tf, nowMs: nowMs)
}
