import CoreFoundation
import Foundation

// MARK: - Independent symbol search (ADR-0056)

/// One hit from a symbol-search endpoint. Resolves an Instrument Alias into identity facts
/// for Provider Candidate Summary cards. Search never produces bars and never enters an
/// Analysis Snapshot — failure semantics are distinct from MarketDataSource (ADR-0056).
struct MarketSymbolSearchHit: Equatable, Sendable {
    var code: String
    var name: String
    var classify: String
    /// Eastmoney-compatible QuoteID / secid (e.g. "1.600519") used as sourceSymbol on candidates.
    var quoteID: String
    var marketHint: String
}

/// Provider-independent symbol search seam. Not a market-data adapter: implementations must
/// not fetch klines, and callers must not treat search success/failure as Series Binding health.
protocol MarketSymbolSearching: Sendable {
    func searchSymbols(query: String, count: Int) async throws -> [MarketSymbolSearchHit]
}

// MARK: - Response text decoding (GBK / GB18030)

/// Shared text decoding for unofficial endpoints that still serve GBK (Tencent smartbox, etc.).
enum MarketResponseTextDecoding {
    /// GB18030 (superset of GBK) as used by Tencent smartbox.
    static var gbk18030: String.Encoding {
        let cf = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let ns = CFStringConvertEncodingToNSStringEncoding(cf)
        return String.Encoding(rawValue: ns)
    }

    /// Decode preferring a known encoding, then UTF-8, then Latin-1 as last resort.
    static func string(from data: Data, preferred: String.Encoding) -> String? {
        if let s = String(data: data, encoding: preferred) { return s }
        if preferred != .utf8, let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: .isoLatin1) { return s }
        return nil
    }
}

// MARK: - Tencent market prefix → Eastmoney secid (single mapping table)

/// Tencent smartbox market prefixes → Eastmoney secid via `EastmoneyMarketRoute` (single routing table).
/// Used only to produce isomorphic candidate cards; it does not select a Market Data Provider.
/// US smartbox lacks exchange granularity; defaults to NASDAQ (`105`) until QuoteID from Eastmoney is preferred.
enum TencentSmartboxMarketPrefix {
    /// Key = lowercase Tencent prefix (`sh` / `sz` / `hk` / `us`).
    static let mapping: [String: (route: EastmoneyMarketRoute, classify: String)] = [
        "sh": (route: .sse, classify: "AStock"),
        "sz": (route: .szse, classify: "AStock"),
        "hk": (route: .hkex, classify: "HKStock"),
        "us": (route: .nasdaq, classify: "USStock"),
    ]

    static func resolve(_ prefix: String) -> (secidPrefix: String, venue: String, classify: String)? {
        guard let m = mapping[prefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] else {
            return nil
        }
        return (secidPrefix: m.route.secidPrefix, venue: m.route.venue, classify: m.classify)
    }

    /// Build Eastmoney-compatible secid from Tencent prefix + code (uses EastmoneyMarketRoute prefixes).
    static func quoteID(prefix: String, code: String) -> String? {
        guard let m = resolve(prefix), !code.isEmpty else { return nil }
        return "\(m.secidPrefix).\(code)"
    }
}

// MARK: - Eastmoney suggest search

/// Primary symbol search via Eastmoney `searchapi` suggest (scraped token; may break without notice).
struct EastmoneySuggestSymbolSearch: MarketSymbolSearching {
    static let searchBaseURL = URL(string: "https://searchapi.eastmoney.com")!
    // scraped constant, may break without notice
    static let searchToken = "D43BF722C8E33BDC906FB84D85E326E8"

    private let transport: any MarketHTTPTransport

    init(transport: any MarketHTTPTransport) {
        self.transport = transport
    }

    func searchSymbols(query: String, count: Int) async throws -> [MarketSymbolSearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }

        var components = URLComponents(
            url: Self.searchBaseURL.appendingPathComponent("api/suggest/get"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "input", value: q),
            URLQueryItem(name: "type", value: "14"),
            URLQueryItem(name: "token", value: Self.searchToken),
            URLQueryItem(name: "count", value: String(max(1, min(count, 50)))),
        ]
        guard let url = components.url else {
            throw DataSourceError.fatal("东方财富搜索 URL 构造失败")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await transport.data(for: request)
        try Self.throwIfHTTPError(response, data: data)
        return try Self.parse(data)
    }

    /// Parse Eastmoney suggest JSON. Missing `QuotationCodeTable` is failure (token / malformed);
    /// present table with empty Data is a legitimate empty hit list (do not degrade for that).
    static func parse(_ data: Data) throws -> [MarketSymbolSearchHit] {
        let obj: [String: Any]
        do {
            obj = try MarketHTTPJSON.decodeObject(data)
        } catch {
            throw DataSourceError.transient("东方财富搜索响应不是 JSON 对象")
        }
        guard let table = obj["QuotationCodeTable"] as? [String: Any] else {
            throw DataSourceError.transient("东方财富搜索响应缺少 QuotationCodeTable（token 可能失效）")
        }
        let rows = (table["Data"] as? [[String: Any]]) ?? []
        return rows.compactMap { item in
            let code = (item["Code"] as? String) ?? ""
            let quoteID = (item["QuoteID"] as? String) ?? ""
            guard !quoteID.isEmpty || !code.isEmpty else { return nil }
            let name = (item["Name"] as? String) ?? ""
            let classify = (item["Classify"] as? String) ?? ""
            let market = (item["Market"] as? String)
                ?? (item["SecurityTypeName"] as? String)
                ?? ""
            let resolvedQuote: String
            if !quoteID.isEmpty {
                resolvedQuote = quoteID
            } else if let inferred = inferSecid(code: code, market: market) {
                resolvedQuote = inferred
            } else {
                return nil
            }
            return MarketSymbolSearchHit(
                code: code.isEmpty ? resolvedQuote : code,
                name: name,
                classify: classify,
                quoteID: resolvedQuote,
                marketHint: EastmoneySource.venue(fromSecid: resolvedQuote) ?? market
            )
        }
    }

    private static func inferSecid(code: String, market: String) -> String? {
        // Prefer the single market routing table; only when Market is a known alias.
        if let secid = EastmoneyMarketRoute.secid(code: code, exchange: market) {
            return secid
        }
        let m = market.uppercased()
        if m.contains("沪") { return EastmoneyMarketRoute.secid(code: code, exchange: "SSE") }
        if m.contains("深") { return EastmoneyMarketRoute.secid(code: code, exchange: "SZSE") }
        if m.contains("港") || m.contains("HK") {
            return EastmoneyMarketRoute.secid(code: code, exchange: "HKEX")
        }
        return nil
    }

    static func throwIfHTTPError(_ response: HTTPURLResponse, data: Data) throws {
        if let signal = TransportRateLimitClassifier.detectImmediate(
            statusCode: response.statusCode,
            data: data
        ) {
            throw DataSourceError.rateLimited(
                reason: signal.inferredReasonZh,
                retryAfterSeconds: ProviderRateLimitPolicy.localBackoffSeconds(forStrike: 1)
            )
        }
        if response.statusCode >= 400 {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw DataSourceError.transient(
                "东方财富搜索 HTTP \(response.statusCode)：\(body.prefix(200))"
            )
        }
    }
}

// MARK: - Tencent smartbox search

/// Secondary symbol search via Tencent `smartbox` (GBK). Used only when primary search fails (ADR-0056).
struct TencentSmartboxSymbolSearch: MarketSymbolSearching {
    static let smartboxBaseURL = URL(string: "https://smartbox.gtimg.cn")!

    private let transport: any MarketHTTPTransport

    init(transport: any MarketHTTPTransport) {
        self.transport = transport
    }

    func searchSymbols(query: String, count: Int) async throws -> [MarketSymbolSearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }

        var components = URLComponents(
            url: Self.smartboxBaseURL.appendingPathComponent("s3/"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "t", value: "all"),
        ]
        guard let url = components.url else {
            throw DataSourceError.fatal("腾讯 smartbox URL 构造失败")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        let (data, response) = try await transport.data(for: request)
        try Self.throwIfHTTPError(response, data: data)
        let hits = try Self.parse(data)
        if hits.isEmpty, data.isEmpty {
            throw DataSourceError.transient("腾讯 smartbox 空响应")
        }
        return Array(hits.prefix(max(1, min(count, 50))))
    }

    /// Parse GBK (or UTF-8 fallback) smartbox body: `v_hint="市场~代码~名称~拼音~类型^..."`.
    static func parse(_ data: Data) throws -> [MarketSymbolSearchHit] {
        guard let text = MarketResponseTextDecoding.string(
            from: data,
            preferred: MarketResponseTextDecoding.gbk18030
        ) else {
            throw DataSourceError.transient("腾讯 smartbox 响应无法解码（GBK/UTF-8）")
        }
        let payload = extractHintPayload(from: text)
        guard !payload.isEmpty else {
            // Valid empty suggest (no matches) vs completely missing v_hint.
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw DataSourceError.transient("腾讯 smartbox 响应为空")
            }
            if !text.contains("v_hint") {
                throw DataSourceError.transient("腾讯 smartbox 响应缺少 v_hint（畸形）")
            }
            return []
        }
        let segments = payload.split(separator: "^", omittingEmptySubsequences: true).map(String.init)
        var hits: [MarketSymbolSearchHit] = []
        for segment in segments {
            let parts = segment.split(separator: "~", omittingEmptySubsequences: false).map(String.init)
            // 市场~代码~名称~拼音~类型 — need at least prefix + code
            guard parts.count >= 2 else { continue }
            let prefix = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let code = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prefix.isEmpty, !code.isEmpty else { continue }
            guard let mapped = TencentSmartboxMarketPrefix.resolve(prefix),
                  let quoteID = TencentSmartboxMarketPrefix.quoteID(prefix: prefix, code: code)
            else { continue }
            let name = parts.count >= 3 ? parts[2].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            hits.append(
                MarketSymbolSearchHit(
                    code: code,
                    name: name,
                    classify: mapped.classify,
                    quoteID: quoteID,
                    marketHint: mapped.venue
                )
            )
        }
        return hits
    }

    /// Extract the `v_hint` value, tolerating optional quotes and surrounding noise.
    static func extractHintPayload(from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: "v_hint") else { return "" }
        var rest = trimmed[range.upperBound...]
        // Skip optional whitespace and '='
        while rest.first?.isWhitespace == true { rest = rest.dropFirst() }
        if rest.first == "=" { rest = rest.dropFirst() }
        while rest.first?.isWhitespace == true { rest = rest.dropFirst() }
        if rest.first == "\"" {
            rest = rest.dropFirst()
            if let end = rest.firstIndex(of: "\"") {
                return String(rest[..<end])
            }
            return String(rest)
        }
        // Unquoted: take to end of line / semicolon
        if let end = rest.firstIndex(where: { $0 == "\n" || $0 == "\r" || $0 == ";" }) {
            return String(rest[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(rest).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func throwIfHTTPError(_ response: HTTPURLResponse, data: Data) throws {
        if let signal = TransportRateLimitClassifier.detectImmediate(
            statusCode: response.statusCode,
            data: data
        ) {
            throw DataSourceError.rateLimited(
                reason: signal.inferredReasonZh,
                retryAfterSeconds: ProviderRateLimitPolicy.localBackoffSeconds(forStrike: 1)
            )
        }
        if response.statusCode >= 400 {
            let body = MarketResponseTextDecoding.string(
                from: data,
                preferred: MarketResponseTextDecoding.gbk18030
            ) ?? ""
            throw DataSourceError.transient(
                "腾讯 smartbox HTTP \(response.statusCode)：\(body.prefix(200))"
            )
        }
    }
}

// MARK: - Degrading composition (search only — not market-data failover)

/// Tries primary search, then secondary on primary **failure**. Successful empty results do not degrade.
/// Both failing throws a visible error — never a silent empty list (ADR-0056).
struct DegradingMarketSymbolSearch: MarketSymbolSearching {
    let primary: any MarketSymbolSearching
    let secondary: any MarketSymbolSearching
    var primaryDisplayName: String = "东方财富搜索"
    var secondaryDisplayName: String = "腾讯 smartbox"

    func searchSymbols(query: String, count: Int) async throws -> [MarketSymbolSearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }

        do {
            return try await primary.searchSymbols(query: q, count: count)
        } catch let primaryError {
            do {
                return try await secondary.searchSymbols(query: q, count: count)
            } catch let secondaryError {
                let p = (primaryError as? DataSourceError)?.message ?? primaryError.localizedDescription
                let s = (secondaryError as? DataSourceError)?.message ?? secondaryError.localizedDescription
                throw DataSourceError.transient(
                    "符号搜索失败：\(primaryDisplayName) 与 \(secondaryDisplayName) 均不可用（\(p)；\(s)）"
                )
            }
        }
    }
}

// MARK: - Factory for Eastmoney-bound discovery path

enum MarketSymbolSearchFactory {
    /// Default stack for Eastmoney discovery: suggest primary, smartbox secondary (ADR-0056).
    static func eastmoneyWithTencentDegrade(
        transport: any MarketHTTPTransport
    ) -> DegradingMarketSymbolSearch {
        DegradingMarketSymbolSearch(
            primary: EastmoneySuggestSymbolSearch(transport: transport),
            secondary: TencentSmartboxSymbolSearch(transport: transport),
            primaryDisplayName: "东方财富搜索",
            secondaryDisplayName: "腾讯 smartbox"
        )
    }
}
