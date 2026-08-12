import Foundation

// MARK: - Injectable HTTP transport (no live network in formal tests)

protocol MarketHTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Shared request policy applied by every transport (production + fixture).
/// Unofficial hosts such as Sina reject bare requests without a finance Referer.
enum MarketHTTPRequestPolicy {
    static let sinaReferer = "https://finance.sina.com.cn"

    /// True when the host is a known Sina finance endpoint that requires Referer.
    static func requiresSinaReferer(host: String) -> Bool {
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return h == "sina.com" || h.hasSuffix(".sina.com")
            || h == "sina.cn" || h.hasSuffix(".sina.cn")
            || h == "sinajs.cn" || h.hasSuffix(".sinajs.cn")
    }

    /// Inject provider-required headers without overwriting caller-supplied values.
    static func apply(_ request: URLRequest) -> URLRequest {
        var req = request
        guard let host = req.url?.host, requiresSinaReferer(host: host) else { return req }
        if req.value(forHTTPHeaderField: "Referer") == nil {
            req.setValue(sinaReferer, forHTTPHeaderField: "Referer")
        }
        return req
    }
}

/// Production transport using URLSession.
struct URLSessionMarketHTTPTransport: MarketHTTPTransport {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let prepared = MarketHTTPRequestPolicy.apply(request)
        let (data, response) = try await session.data(for: prepared)
        guard let http = response as? HTTPURLResponse else {
            throw DataSourceError.transient("无效 HTTP 响应")
        }
        return (data, http)
    }
}

/// Offline transport driven by frozen fixtures / closures (formal tests).
final class FixtureHTTPTransport: MarketHTTPTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)

    private let lock = NSLock()
    private var handler: Handler
    private(set) var requests: [URLRequest] = []

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    /// Convenience: fixed status + body for every request.
    convenience init(statusCode: Int = 200, body: Data, headerFields: [String: String]? = nil) {
        self.init { request in
            let url = request.url ?? URL(string: "https://fixture.local")!
            let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: headerFields
            )!
            return (body, response)
        }
    }

    func setHandler(_ handler: @escaping Handler) {
        lock.lock(); defer { lock.unlock() }
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let prepared = MarketHTTPRequestPolicy.apply(request)
        let currentHandler = lock.withLock {
            requests.append(prepared)
            return handler
        }
        // Secrets must never be required by fixtures; handlers assert redaction separately.
        return try currentHandler(prepared)
    }

    var requestCount: Int {
        lock.lock(); defer { lock.unlock() }
        return requests.count
    }

    var lastRequest: URLRequest? {
        lock.lock(); defer { lock.unlock() }
        return requests.last
    }
}

// MARK: - Shared HTTP helpers

enum MarketHTTPJSON {
    static func decodeObject(_ data: Data) throws -> [String: Any] {
        let obj = try JSONSerialization.jsonObject(with: data)
        guard let dict = obj as? [String: Any] else {
            throw DataSourceError.transient("响应不是 JSON 对象")
        }
        return dict
    }

    static func decodeArray(_ data: Data) throws -> [Any] {
        let obj = try JSONSerialization.jsonObject(with: data)
        guard let arr = obj as? [Any] else {
            throw DataSourceError.transient("响应不是 JSON 数组")
        }
        return arr
    }
}

extension HTTPURLResponse {
    /// Best-effort Retry-After: seconds or HTTP-date → seconds from now.
    func retryAfterSeconds(now: Date = Date()) -> TimeInterval? {
        guard let raw = value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else { return nil }
        if let seconds = TimeInterval(raw) {
            return max(0, seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
        if let date = formatter.date(from: raw) {
            return max(0, date.timeIntervalSince(now))
        }
        return nil
    }
}

// MARK: - Inferred rate-limit signals (ADR-0055)

/// Named constants for transport-layer rate-limit inference and local fixed backoff.
/// Unofficial providers rarely report Retry-After; Finance Agent uses a fixed ladder instead.
enum ProviderRateLimitPolicy {
    /// Consecutive empty HTTP response bodies before treating as inferred rate limit.
    static let consecutiveEmptyResponseThreshold = 3

    /// Local fixed backoff ladder in seconds (1st / 2nd / 3rd+ Provider Rate-Limit Pause entries).
    static let localBackoffLadderSeconds: [TimeInterval] = [60, 300, 900]

    /// Strike is 1-based (first pause → index 0).
    static func localBackoffSeconds(forStrike strike: Int) -> TimeInterval {
        let safeStrike = max(strike, 1)
        let index = min(safeStrike - 1, localBackoffLadderSeconds.count - 1)
        return localBackoffLadderSeconds[index]
    }

    static var maxLocalBackoffSeconds: TimeInterval {
        localBackoffLadderSeconds.last ?? 900
    }
}

/// Transport-layer signals that imply Provider Rate-Limit Pause without an explicit provider report.
enum TransportRateLimitSignal: Equatable, Sendable {
    case httpStatus(Int)
    case plainTextTooManyRequests
    case redirectScript
    case consecutiveEmptyResponses(count: Int)

    /// User-visible reason: always marks the pause as **inferred** (not provider-reported).
    var inferredReasonZh: String {
        switch self {
        case .httpStatus(let code):
            return "推断限流：HTTP \(code)"
        case .plainTextTooManyRequests:
            return "推断限流：响应体为纯文本 Too Many Requests"
        case .redirectScript:
            return "推断限流：响应体为跳转脚本"
        case .consecutiveEmptyResponses(let count):
            return "推断限流：连续 \(count) 次空响应"
        }
    }
}

/// Pure classification of one HTTP response into an immediate rate-limit signal (if any).
/// Does not count consecutive empties — that lives on `TransportRateLimitLedger`.
enum TransportRateLimitClassifier {
    /// Detect immediate signals: 429 / 403 / Too Many Requests text / redirect script.
    /// Empty bodies are **not** immediate; they require the ledger threshold.
    static func detectImmediate(statusCode: Int, data: Data) -> TransportRateLimitSignal? {
        if statusCode == 429 || statusCode == 403 {
            return .httpStatus(statusCode)
        }
        // Body-based signals can appear under 200 or other non-auth status codes.
        if statusCode == 401 { return nil }
        let text = decodeBodyText(data)
        if looksLikeTooManyRequestsPlainText(text) {
            return .plainTextTooManyRequests
        }
        if looksLikeRedirectScript(text) {
            return .redirectScript
        }
        return nil
    }

    static func isEmptyResponseBody(_ data: Data) -> Bool {
        if data.isEmpty { return true }
        guard let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1)
        else {
            // Undecodable non-empty bytes are not "empty".
            return false
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func looksLikeTooManyRequestsPlainText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        // JSON/HTML structured bodies are not "plain text Too Many Requests".
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") || trimmed.hasPrefix("<") {
            // Allow bare HTML that is only the phrase; reject normal pages below via script check.
            if trimmed.hasPrefix("<") {
                let lower = trimmed.lowercased()
                return lower.contains("too many requests") && !lower.contains("<html")
            }
            return false
        }
        let lower = trimmed.lowercased()
        return lower.contains("too many requests")
            || lower == "rate limit exceeded"
            || lower.hasPrefix("rate limit")
    }

    /// Sina-style and similar anti-bot redirect snippets (not a full HTML document with charts).
    static func looksLikeRedirectScript(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        // Full HTML documents are left to other parsers; short redirect payloads match these.
        let hasLocation =
            lower.contains("location.href")
            || lower.contains("document.location")
            || lower.contains("window.location")
            || lower.contains("location.replace")
        if !hasLocation { return false }
        // Prefer short script-like bodies (redirect payloads are typically tiny).
        if trimmed.count <= 2_048 { return true }
        // Longer bodies only if they look like a bare script shell.
        return lower.contains("<script") && !lower.contains("<html")
    }

    private static func decodeBodyText(_ data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if let latin = String(data: data, encoding: .isoLatin1) { return latin }
        return ""
    }
}

/// Stateful empty-response counter that **shares** its count with rate-limit determination.
///
/// ADR-0055 / ADR-0038: no silent HTTP retries. Each response is evaluated once; the same
/// consecutive-empty count both gates the N-threshold pause and is never forked into a
/// separate retry budget.
final class TransportRateLimitLedger: @unchecked Sendable {
    private let lock = NSLock()
    private var consecutiveEmptyCount = 0

    var consecutiveEmptyResponses: Int {
        lock.lock(); defer { lock.unlock() }
        return consecutiveEmptyCount
    }

    /// Reset empty streak after a usable non-rate-limited body (successful parse path).
    func noteUsableResponse() {
        lock.lock(); defer { lock.unlock() }
        consecutiveEmptyCount = 0
    }

    /// Inspect one HTTP response. Throws `DataSourceError.rateLimited` when a signal fires.
    /// Does **not** re-issue the request.
    ///
    /// - Parameter strikeForBackoff: 1-based strike used only to fill `retryAfterSeconds`
    ///   when the caller has not yet applied the coordinator ladder (typically 1).
    func evaluate(
        statusCode: Int,
        data: Data,
        strikeForBackoff: Int = 1
    ) throws {
        if let signal = TransportRateLimitClassifier.detectImmediate(statusCode: statusCode, data: data) {
            lock.lock()
            consecutiveEmptyCount = 0
            lock.unlock()
            throw DataSourceError.rateLimited(
                reason: signal.inferredReasonZh,
                retryAfterSeconds: ProviderRateLimitPolicy.localBackoffSeconds(forStrike: strikeForBackoff)
            )
        }

        if TransportRateLimitClassifier.isEmptyResponseBody(data) {
            lock.lock()
            consecutiveEmptyCount += 1
            let count = consecutiveEmptyCount
            lock.unlock()
            if count >= ProviderRateLimitPolicy.consecutiveEmptyResponseThreshold {
                lock.lock()
                consecutiveEmptyCount = 0
                lock.unlock()
                let signal = TransportRateLimitSignal.consecutiveEmptyResponses(count: count)
                throw DataSourceError.rateLimited(
                    reason: signal.inferredReasonZh,
                    retryAfterSeconds: ProviderRateLimitPolicy.localBackoffSeconds(forStrike: strikeForBackoff)
                )
            }
            // Under threshold: pass through so the adapter can surface a normal empty/transient error.
            // Counter is preserved for the next response (shared with rate-limit determination).
            return
        }

        // Non-empty body that is not an immediate rate-limit signal: clear empty streak.
        // (Caller still validates parse success via `noteUsableResponse` after a good parse.)
        lock.lock()
        consecutiveEmptyCount = 0
        lock.unlock()
    }

    func evaluate(response: HTTPURLResponse, data: Data, strikeForBackoff: Int = 1) throws {
        try evaluate(statusCode: response.statusCode, data: data, strikeForBackoff: strikeForBackoff)
    }
}
