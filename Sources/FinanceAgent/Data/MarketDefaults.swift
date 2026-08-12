import Foundation

/// TradingView 市场预设与自动探测计划。
/// 约定：这里只改写传给协议层的参数，不改写 UI 输入。

/// UI 交易所下拉 = 自动探测顺序（"" = 自动）。
let tvExchangePresets: [String] = [
    "OANDA", "PEPPERSTONE", "FOREXCOM", "FX", "TVC", "CAPITALCOM",
    "SSE", "SZSE", "HKEX",
    "SP", "NYSE", "NASDAQ", "CBOT", "CME_MINI",
    "",
]

/// 各交易所的现货黄金正确代码——TVC/CAPITALCOM 必须用 GOLD（TVC:XAUUSD 返回 0 根）。
let tvGoldSymbolByExchange: [String: String] = [
    "OANDA": "XAUUSD",
    "PEPPERSTONE": "XAUUSD",
    "FOREXCOM": "XAUUSD",
    "FX": "XAUUSD",
    "FXCM": "XAUUSD",
    "TVC": "GOLD",
    "CAPITALCOM": "GOLD",
]

let goldTvSymbols: Set<String> = ["XAUUSD", "GOLD", "XAU"]
let goldTvDefaultSymbol = "XAUUSD"
let goldTvDefaultExchange = "OANDA"

let tvAshareExchanges: Set<String> = ["SSE", "SZSE"]
let tvHkExchange = "HKEX"
let tvHkExchanges: Set<String> = ["HKEX", "HK", "HKG", "HONGKONG"]
let tvEquityExchanges: Set<String> = tvAshareExchanges.union(tvHkExchanges)
let tvSseIndexCodes: Set<String> = ["000016", "000300", "000905", "000852"]

private let cryptoHints = ["BTC", "ETH", "USDT", "SOL", "DOGE", "BNB", "XRP", "CRYPTO"]

/// 加密交易所探测顺序。
let tvCryptoExchanges: [String] = [
    "BINANCE", "BITSTAMP", "COINBASE", "BYBIT", "OKX", "BITFINEX", "HUOBI",
]
private let tvCryptoExchangeSet = Set(tvCryptoExchanges)

/// 常见加密对的首选交易所。
let cryptoSymbolExchangeHints: [String: String] = [
    "BTCUSDT": "BINANCE",
    "ETHUSDT": "BINANCE",
    "BTCUSD": "BITSTAMP",
    "ETHUSD": "BITSTAMP",
    "SOLUSDT": "BINANCE",
    "BNBUSDT": "BINANCE",
    "XRPUSDT": "BINANCE",
    "DOGEUSDT": "BINANCE",
]

/// 已知指数/期货 ticker → (exchange, symbol) 探测顺序。
/// 这些必须指定交易所，外汇/黄金兜底永远探不到。
let knownIndexTickers: [String: [TVSymbolPair]] = [
    "SPX": [("SP", "SPX"), ("NYSE", "SPX"), ("CBOT", "SPX"), ("TVC", "SPX")],
    "NDX": [("NASDAQ", "NDX"), ("TVC", "NDX")],
    "DJI": [("DJ", "DJI"), ("NYSE", "DJI"), ("TVC", "DJI")],
    "VIX": [("CBOT", "VIX"), ("CBOE", "VIX"), ("TVC", "VIX")],
    "ES1!": [("CME_MINI", "ES1!"), ("CME", "ES1!")],
    "NQ1!": [("CME_MINI", "NQ1!"), ("CME", "NQ1!")],
    "YM1!": [("CBOT", "YM1!"), ("CME", "YM1!")],
    "RUT": [("NYSE", "RUT"), ("TVC", "RUT")],
    // 指数/商品 CFD 常用代码（含数字，必须在此登记，否则会被误判成港股代码）
    "NAS100": [("PEPPERSTONE", "NAS100"), ("CAPITALCOM", "NAS100"), ("FOREXCOM", "NAS100"), ("FX", "NAS100")],
    "US100": [("CAPITALCOM", "US100"), ("PEPPERSTONE", "NAS100")],
    "US500": [("PEPPERSTONE", "US500"), ("CAPITALCOM", "US500"), ("FOREXCOM", "SPXUSD"), ("TVC", "SPX")],
    "SPX500": [("PEPPERSTONE", "US500"), ("CAPITALCOM", "US500"), ("FOREXCOM", "SPXUSD")],
    "US30": [("PEPPERSTONE", "US30"), ("CAPITALCOM", "US30"), ("FOREXCOM", "DJIUSD")],
    "UK100": [("PEPPERSTONE", "UK100"), ("CAPITALCOM", "UK100"), ("TVC", "UKX")],
    "GER40": [("PEPPERSTONE", "GER40"), ("CAPITALCOM", "DE40"), ("TVC", "DAX")],
    "DE40": [("CAPITALCOM", "DE40"), ("PEPPERSTONE", "GER40")],
    "JP225": [("PEPPERSTONE", "JP225"), ("CAPITALCOM", "J225"), ("TVC", "NI225")],
    "HK50": [("PEPPERSTONE", "HK50"), ("CAPITALCOM", "HK50")],
    "USOIL": [("TVC", "USOIL"), ("FOREXCOM", "USOIL"), ("CAPITALCOM", "OIL_CRUDE"), ("PEPPERSTONE", "USOIL")],
    "UKOIL": [("TVC", "UKOIL"), ("FOREXCOM", "UKOIL"), ("CAPITALCOM", "OIL_BRENT")],
]

/// 显式 "EXCHANGE:CODE" 输入（如 `PEPPERSTONE:NAS100`），直接指定交易所、跳过探测。
func parseExplicitTvPair(_ symbol: String) -> TVSymbolPair? {
    let parts = symbol.trimmingCharacters(in: .whitespaces).split(separator: ":", maxSplits: 1)
    guard parts.count == 2 else { return nil }
    let ex = parts[0].trimmingCharacters(in: .whitespaces).uppercased()
    let code = parts[1].trimmingCharacters(in: .whitespaces).uppercased()
    guard !ex.isEmpty, !code.isEmpty,
          ex.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") })
    else { return nil }
    return (ex, code)
}

/// 是否为"纯数字型"代码输入（可带常见市场前后缀）。
/// 只有这类输入才允许走 A 股 / 港股的数字代码分支——否则 `NAS100`、`US500`
/// 这类含字母的代码会被抽出数字误判成港股（曾导致拉到完全无关的品种）。
func isNumericCodeInput(_ symbol: String) -> Bool {
    var s = symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    for suffix in [".HK", ".SS", ".SH", ".SZ", ".SI", "-HK"] where s.hasSuffix(suffix) {
        s = String(s.dropLast(suffix.count))
        break
    }
    for prefix in ["SH", "SZ", "HK"] where s.hasPrefix(prefix) && s.count > 2 {
        let rest = String(s.dropFirst(prefix.count))
        if rest.allSatisfy({ $0.isASCII && $0.isNumber }) { return true }
    }
    return !s.isEmpty && s.allSatisfy { $0.isASCII && $0.isNumber }
}

// ── 基础判定 ──────────────────────────────────────────────────────────────

/// "" 或 "AUTO" = 自动探测。
func isTvExchangeAuto(_ exchange: String) -> Bool {
    let ex = exchange.trimmingCharacters(in: .whitespaces).uppercased()
    return ex.isEmpty || ex == "AUTO"
}

func isLikelyCryptoSymbol(_ symbol: String) -> Bool {
    let s = symbol.uppercased()
        .replacingOccurrences(of: "/", with: "")
        .replacingOccurrences(of: "-", with: "")
    return cryptoHints.contains { s.contains($0) }
}

/// 用户输入 → 6 位 A 股代码（"sh600519"/尾 6 位数字等）。
func normalizeAshareTvCode(_ symbol: String) -> String {
    let raw = symbol.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if (raw.hasPrefix("sh") || raw.hasPrefix("sz")) && raw.count >= 8 {
        let rest = String(raw.dropFirst(2))
        if rest.allSatisfy({ $0.isASCII && $0.isNumber }) {
            return String(rest.prefix(6))
        }
    }
    let digits = raw.filter { $0.isASCII && $0.isNumber }
    return digits.count >= 6 ? String(digits.suffix(6)) : digits
}

func isAshareTvCode(_ code: String) -> Bool {
    code.count == 6 && code.allSatisfy { $0.isASCII && $0.isNumber }
}

/// 提取纯数字港股代码（保留原样，勿加前导零）。
func normalizeHkTvCode(_ symbol: String) -> String {
    symbol.trimmingCharacters(in: .whitespaces).filter { $0.isASCII && $0.isNumber }
}

func isHkTvCode(_ code: String) -> Bool {
    !code.isEmpty && (1...5).contains(code.count) && code.allSatisfy { $0.isASCII && $0.isNumber }
}

/// 6 位代码推断 SSE / SZSE。科创板 688/689 在 TradingView 仅 SSE（填 SZSE 会 0 根）。
func inferAshareTvExchange(_ code: String) -> String {
    if code.hasPrefix("688") || code.hasPrefix("689") { return "SSE" }
    if tvSseIndexCodes.contains(code) { return "SSE" }
    if ["5", "600", "601", "603", "605", "900"].contains(where: { code.hasPrefix($0) }) {
        return "SSE"
    }
    if ["399", "300", "301", "002", "003", "001", "000"].contains(where: { code.hasPrefix($0) }) {
        return "SZSE"
    }
    return "SSE"
}

func isAshareTvRequest(exchange: String, symbol: String) -> Bool {
    let ex = exchange.trimmingCharacters(in: .whitespaces).uppercased()
    if tvAshareExchanges.contains(ex)
        || ["SH", "SZ", "SHSE", "XSHE", "SHANGHAI", "SHENZHEN"].contains(ex) {
        return true
    }
    return isAshareTvCode(normalizeAshareTvCode(symbol))
}

func isHkTvRequest(exchange: String, symbol: String) -> Bool {
    let ex = exchange.trimmingCharacters(in: .whitespaces).uppercased()
    if tvHkExchanges.contains(ex) { return true }
    return isHkTvCode(normalizeHkTvCode(symbol))
}

// ── 自动探测计划 ──────────────────────────────────────────────────────────

/// equity 五级优先：①已知指数 ②名称查别名 ③A 股 6 位 ④港股 1-5 位 ⑤加密。
/// 均不命中返回空数组。
func equityTvAutoProbePlan(_ symbol: String) -> [TVSymbolPair] {
    let upper = symbol.trimmingCharacters(in: .whitespaces).uppercased()

    // 0. 显式 EXCHANGE:CODE
    if let explicit = parseExplicitTvPair(symbol) { return [explicit] }

    // 1. 已知指数/期货 ticker
    if let plan = knownIndexTickers[upper] { return plan }

    // 2. 中文/小写英文名称 → 别名表
    if isTvNameInput(symbol) {
        if let hit = lookupTvSymbolByName(symbol) { return [hit] }
        return []
    }

    // 3/4. 数字代码分支：仅接受纯数字型输入，避免 NAS100 → HKEX:100 之类的误判
    if isNumericCodeInput(symbol) {
        // A 股 6 位代码：推断所在所优先，另一个所兜底
        let codeA = normalizeAshareTvCode(symbol)
        if isAshareTvCode(codeA) {
            let first = inferAshareTvExchange(codeA)
            let second = first == "SSE" ? "SZSE" : "SSE"
            return [(first, codeA), (second, codeA)]
        }
        // 港股 1-5 位数字
        let codeH = normalizeHkTvCode(symbol)
        if isHkTvCode(codeH) { return [(tvHkExchange, codeH)] }
    }

    // 5. 加密：hint 交易所优先 + 其余顺序
    if isLikelyCryptoSymbol(upper) {
        var pairs: [TVSymbolPair] = []
        let hint = cryptoSymbolExchangeHints[upper]
        if let hint { pairs.append((hint, upper)) }
        for ex in tvCryptoExchanges where ex != hint {
            pairs.append((ex, upper))
        }
        return pairs
    }

    return []
}

/// 外汇/黄金兜底：按 presets 顺序遍历，跳过股票/加密所；黄金按交易所换码并去重。
func tvForexAutoProbePlan(_ symbol: String) -> [TVSymbolPair] {
    var sym = symbol.trimmingCharacters(in: .whitespaces).uppercased()
    if sym.isEmpty { sym = goldTvDefaultSymbol }
    var pairs: [TVSymbolPair] = []
    var seen: Set<String> = []
    for ex in tvExchangePresets {
        if ex.isEmpty || tvEquityExchanges.contains(ex) || tvCryptoExchangeSet.contains(ex) {
            continue
        }
        let pair: TVSymbolPair
        if goldTvSymbols.contains(sym) {
            guard let feed = tvGoldSymbolByExchange[ex] else { continue }
            pair = (ex, feed)
        } else {
            pair = (ex, sym)
        }
        let key = "\(pair.exchange):\(pair.code)"
        if seen.insert(key).inserted { pairs.append(pair) }
    }
    return pairs
}

/// 完整自动探测计划：先 equity，无命中则外汇/黄金兜底。
func tvAutoProbePlan(_ symbol: String) -> [TVSymbolPair] {
    let equity = equityTvAutoProbePlan(symbol)
    return equity.isEmpty ? tvForexAutoProbePlan(symbol) : equity
}

/// 非自动模式下解析拉取参数：名称查表；黄金按交易所换码（避开 TVC:XAUUSD 陷阱）。
/// 只影响协议参数，不改写 UI 输入。
func resolveTvFetchPair(exchange: String, symbol: String) -> TVSymbolPair {
    let ex = exchange.trimmingCharacters(in: .whitespaces).uppercased()
    let sym = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
    // 品种里写了 EXCHANGE:CODE 时以它为准（优先于下拉框选的交易所）
    if let explicit = parseExplicitTvPair(sym) { return explicit }
    if isTvExchangeAuto(ex) { return ("", sym) }
    if isTvNameInput(sym), let hit = lookupTvSymbolByName(sym) { return hit }
    let upper = sym.uppercased()
    if goldTvSymbols.contains(upper), let feed = tvGoldSymbolByExchange[ex] {
        return (ex, feed)
    }
    return (ex, sym)
}

// ── 错误文案分派 ──────────────────────────

/// 拉取失败的状态栏中文文案。causeText 为底层错误描述；isTimeout 显式标记超时。
func formatTradingViewFetchError(
    symbol: String,
    exchange: String,
    emptyData: Bool = false,
    causeText: String? = nil,
    isTimeout: Bool = false
) -> String {
    let sym = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
    let ex = exchange.trimmingCharacters(in: .whitespaces).uppercased()
    let exHint = ex.isEmpty ? "未填写" : ex
    let cause = (causeText ?? "").lowercased()

    if isTimeout || cause.contains("timed out") || cause.contains("timeout") || cause.contains("超时") {
        if isAshareTvRequest(exchange: ex, symbol: sym) {
            let code = normalizeAshareTvCode(sym)
            let inferred = inferAshareTvExchange(code)
            var extra = ""
            if (code.hasPrefix("688") || code.hasPrefix("689")) && ex == "SZSE" {
                extra = "（科创板 688/689 只能用 SSE，不能用 SZSE）"
            }
            return "TradingView 连接超时（\(exHint) / \(sym)）\(extra)："
                + "请检查能否访问 TradingView，A 股建议 \(inferred)+\(code)，稍后重试"
        }
        return "TradingView 连接超时（\(exHint) / \(sym)）："
            + "匿名访问有频率限制，稍等几秒重试；若持续超时请检查网络/代理，"
            + "或把刷新间隔调大到 ≥1000ms（日线 ≥3000ms）"
    }

    if sym.lowercased().hasSuffix("m") && sym.count > 2 {
        return "TradingView 无数据（\(exHint) / \(sym)）："
            + "品种名像 MT5 券商后缀（…m），请去掉后缀 m：XAUUSDm → XAUUSD。"
            + "黄金示例：交易所 OANDA + 品种 XAUUSD"
    }

    if ex == "TVC" && sym.uppercased() == "XAUUSD" {
        return "TradingView 组合错误：TVC 上黄金是 GOLD，不是 XAUUSD。"
            + "请用 OANDA + XAUUSD，或 TVC + GOLD"
    }

    if emptyData || cause.contains("no data") {
        if isAshareTvRequest(exchange: ex, symbol: sym) {
            let code = normalizeAshareTvCode(sym)
            let inferred = inferAshareTvExchange(code)
            var starHint = ""
            if code.hasPrefix("688") || code.hasPrefix("689") {
                starHint = "科创板 688/689 在 TradingView 上属于上交所 SSE，"
                if ex == "SZSE" { starHint += "SZSE 无此标的；" }
            }
            return "TradingView 无 A 股数据（\(exHint) / \(sym)）："
                + "\(starHint)请用 \(inferred) + \(code)（例 SSE:600519、SZSE:000001）"
        }
        if isHkTvRequest(exchange: ex, symbol: sym) {
            let code = normalizeHkTvCode(sym)
            return "TradingView 无港股数据（\(exHint) / \(sym)）："
                + "请用 \(tvHkExchange) + \(code)（勿加前导零，如 1810 非 01810）；"
                + "或输入已支持名称如「小米集团」"
        }
        if ex.isEmpty {
            return "TradingView 无数据（品种 \(sym)，未填交易所）："
                + "黄金 OANDA+XAUUSD；A 股 SSE/SZSE+6 位；港股 HKEX+代码或名称"
        }
        if isTvNameInput(sym) {
            return "TradingView 无数据（名称 \(sym)）："
                + "请改用代码，或在 config/tv_symbol_aliases.json 添加别名"
        }
        var hint = "OANDA + XAUUSD"
        if ex == "TVC" { hint = "TVC + GOLD" } else if ex == "CAPITALCOM" { hint = "CAPITALCOM + GOLD" }
        return "TradingView 无数据（\(ex) / \(sym)）：该组合可能无效，现货黄金请用 \(hint)"
    }

    if let causeText, !causeText.isEmpty {
        return "TradingView 拉取失败（\(exHint) / \(sym)）：\(causeText)"
    }
    return "TradingView 拉取失败（\(exHint) / \(sym)），请检查交易所与品种"
}
