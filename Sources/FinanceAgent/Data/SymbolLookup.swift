import Foundation

/// 中文/英文名称 → TradingView (exchange, code) 解析。
/// 内置别名表集中维护，供品种查找复用；
/// config/tv_symbol_aliases.json（AppPaths.symbolAliasesJSON，格式 {"名称": ["EXCHANGE","CODE"]}）可覆盖。

typealias TVSymbolPair = (exchange: String, code: String)

/// 内置别名（验证过的 TradingView 组合）。港股代码勿加前导零（700 而非 0700）。
let builtinTvAliases: [String: TVSymbolPair] = [
    // ── 港股 HKEX ──
    "小米": ("HKEX", "1810"),
    "小米集团": ("HKEX", "1810"),
    "xiaomi": ("HKEX", "1810"),
    "腾讯": ("HKEX", "700"),
    "腾讯控股": ("HKEX", "700"),
    "tencent": ("HKEX", "700"),
    "美团": ("HKEX", "3690"),
    "美团-w": ("HKEX", "3690"),
    "meituan": ("HKEX", "3690"),
    "阿里巴巴": ("HKEX", "9988"),
    "阿里巴巴-w": ("HKEX", "9988"),
    "阿里": ("HKEX", "9988"),
    "alibaba": ("HKEX", "9988"),
    "比亚迪": ("HKEX", "1211"),
    "byd": ("HKEX", "1211"),
    "中国移动": ("HKEX", "941"),
    "建设银行": ("HKEX", "939"),
    "工商银行": ("HKEX", "1398"),
    "汇丰控股": ("HKEX", "5"),
    "hsbc": ("HKEX", "5"),
    "友邦保险": ("HKEX", "1299"),
    "aia": ("HKEX", "1299"),
    "快手": ("HKEX", "1024"),
    "kuaishou": ("HKEX", "1024"),
    "京东": ("HKEX", "9618"),
    "jd": ("HKEX", "9618"),
    "网易": ("HKEX", "9999"),
    "netease": ("HKEX", "9999"),
    "百度": ("HKEX", "9888"),
    "baidu": ("HKEX", "9888"),
    "李宁": ("HKEX", "2331"),
    "哔哩哔哩": ("HKEX", "9626"),
    "哔哩哔哩-w": ("HKEX", "9626"),
    "b站": ("HKEX", "9626"),
    "bilibili": ("HKEX", "9626"),
    "bili": ("NASDAQ", "BILI"),
    "理想汽车": ("HKEX", "2015"),
    "蔚来": ("HKEX", "9866"),
    "nio": ("HKEX", "9866"),
    "小鹏汽车": ("HKEX", "9868"),
    "xpeng": ("HKEX", "9868"),
    // ── A 股（6 位代码 + SSE/SZSE）──
    "贵州茅台": ("SSE", "600519"),
    "茅台": ("SSE", "600519"),
    "宁德时代": ("SZSE", "300750"),
    "平安银行": ("SZSE", "000001"),
    "中国平安": ("SSE", "601318"),
    "招商银行": ("SSE", "600036"),
    "工商银行a": ("SSE", "601398"),
    "比亚迪a": ("SZSE", "002594"),
    "中芯国际": ("SSE", "688981"),
    "紫金矿业": ("SSE", "601899"),
    "沪深300": ("SSE", "000300"),
]

private let nameSuffixes = [
    "集团股份有限公司",
    "股份有限公司",
    "有限公司",
    "控股集团",
    "集团",
    "股份",
    "控股",
]

/// key 归一化：小写 → 依次剥公司后缀 → 去所有空白。
func normalizeTvNameKey(_ name: String) -> String {
    var s = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    for suf in nameSuffixes where s.hasSuffix(suf) {
        s = String(s.dropLast(suf.count))
    }
    return s.filter { !$0.isWhitespace }
}

private func loadUserTvAliases() -> [String: TVSymbolPair] {
    guard let data = try? Data(contentsOf: AppPaths.symbolAliasesJSON),
          let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return [:] }
    var out: [String: TVSymbolPair] = [:]
    for (key, val) in raw {
        guard let arr = val as? [Any], arr.count >= 2,
              let ex = arr[0] as? String, let code = arr[1] as? String
        else { continue }
        out[normalizeTvNameKey(key)] = (
            ex.trimmingCharacters(in: .whitespaces).uppercased(),
            code.trimmingCharacters(in: .whitespaces)
        )
    }
    return out
}

/// 归一化后的合并别名表（内置 + 用户覆盖）。首次访问时加载，进程内缓存。
private let mergedTvAliases: [String: TVSymbolPair] = {
    var merged: [String: TVSymbolPair] = [:]
    for (k, v) in builtinTvAliases { merged[normalizeTvNameKey(k)] = v }
    for (k, v) in loadUserTvAliases() { merged[k] = v }
    return merged
}()

/// 输入是否更像"名称"而非代码。
/// 纯数字/常见外汇金银代码 → false；全小写英文（≥3 位且含字母）→ true；含中文 → true；
/// 大写/混合大小写短串（SPX、NDX 等 ticker）→ false。
func isTvNameInput(_ symbol: String) -> Bool {
    let s = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty { return false }
    if s.allSatisfy({ $0.isASCII && $0.isNumber }) { return false }
    let upper = s.uppercased()
    if ["XAUUSD", "GOLD", "XAGUSD", "EURUSD", "GBPUSD"].contains(upper) { return false }
    let lowerAlnum = s.allSatisfy { c in
        (c.isASCII && (c.isNumber || (c.isLetter && c.isLowercase))) || c == "." || c == "-"
    }
    if lowerAlnum && s.contains(where: \.isLetter) {
        return s.count >= 3
    }
    if s.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
        return true
    }
    return false
}

/// 名称 → (exchange, code)。先精确命中，再双向子串（两边长度均 ≥ 2）。
func lookupTvSymbolByName(_ name: String) -> TVSymbolPair? {
    let key = normalizeTvNameKey(name)
    if key.isEmpty { return nil }
    if let hit = mergedTvAliases[key] { return hit }
    for (aliasKey, pair) in mergedTvAliases {
        if key.contains(aliasKey) || aliasKey.contains(key) {
            if key.count >= 2 && aliasKey.count >= 2 { return pair }
        }
    }
    return nil
}
