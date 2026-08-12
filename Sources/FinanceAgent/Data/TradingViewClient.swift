import Foundation

/// TradingView 历史 K 线单行（ts 为 Unix 秒；返回顺序 oldest-first，与服务端一致）。
typealias TVHistRow = (ts: Double, o: Double, h: Double, l: Double, c: Double, v: Double)

/// 客户端层错误。上层（TradingViewSource）据此分派中文错误文案后
/// 统一包成 DataSourceError.transient。
enum TradingViewClientError: Error, LocalizedError {
    case timeout
    case symbolError(String)   // resolve_symbol 失败（品种无法识别）
    case protocolError(String) // critical_error / protocol_error
    case network(String)       // WebSocket 连接/收发失败

    var errorDescription: String? {
        switch self {
        case .timeout: return "TradingView 请求超时（timeout）"
        case .symbolError(let m), .protocolError(let m), .network(let m): return m
        }
    }
}

/// TradingView WebSocket 协议原生实现（零第三方依赖）。
/// 每次 fetchHist 新开一条 socket，拉完即断，
/// 规避匿名限流；切品种由上层 cancel 在飞 Task 打断阻塞的 receive。
final class TradingViewClient: Sendable {
    private let authToken: String

    /// authToken：匿名为 "unauthorized_user_token"；登录后可传真实 token。
    init(authToken: String = "unauthorized_user_token") {
        self.authToken = authToken.isEmpty ? "unauthorized_user_token" : authToken
    }

    /// 单次拉取历史 K 线，oldest-first 原样返回。
    /// 整体超时 timeoutS 秒；结束（成功/失败/取消）后必关 socket。
    func fetchHist(
        symbol: String,
        exchange: String,
        resolution: String,
        nBars: Int,
        timeoutS: Double = 10
    ) async throws -> [TVHistRow] {
        let socket = Self.makeSocket()
        socket.resume()
        defer { socket.cancel(with: .normalClosure, reason: nil) }

        let token = authToken
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: [TVHistRow].self) { group in
                group.addTask {
                    try await Self.runProtocol(
                        socket: socket,
                        authToken: token,
                        symbol: symbol,
                        exchange: exchange,
                        resolution: resolution,
                        nBars: nBars
                    )
                }
                group.addTask {
                    // 超时竞速：到点先关 socket 解除阻塞的 receive，再抛超时
                    do {
                        try await Task.sleep(nanoseconds: UInt64(timeoutS * 1_000_000_000))
                    } catch {
                        return [] // 被取消（成功路径已返回），静默让位
                    }
                    socket.cancel(with: .goingAway, reason: nil)
                    throw TradingViewClientError.timeout
                }
                guard let rows = try await group.next() else { return [] }
                group.cancelAll()
                // 被上层取消时（切品种）以 CancellationError 收尾，避免误报"无数据"
                try Task.checkCancellation()
                return rows
            }
        } onCancel: {
            // 上层切品种取消 Task 时立即断开，打断阻塞中的 receive
            socket.cancel(with: .goingAway, reason: nil)
        }
    }

    // ── 协议流程 ─────────────────────────────────────────────────────────

    private static func runProtocol(
        socket: URLSessionWebSocketTask,
        authToken: String,
        symbol: String,
        exchange: String,
        resolution: String,
        nBars: Int
    ) async throws -> [TVHistRow] {
        let cs = "cs_" + randomSessionSuffix(12)
        let fullSymbol = exchange.isEmpty ? symbol : "\(exchange):\(symbol)"
        let symbolSpec = try jsonString([
            "symbol": fullSymbol,
            "adjustment": "splits",
            "session": "regular",
        ])

        try await send(socket, method: "set_auth_token", params: [authToken])
        try await send(socket, method: "chart_create_session", params: [cs, ""])
        try await send(socket, method: "resolve_symbol", params: [cs, "sds_sym_1", "=" + symbolSpec])
        try await send(socket, method: "create_series",
                       params: [cs, "sds_1", "s1", "sds_sym_1", resolution, nBars, ""])

        var rows: [Int: TVHistRow] = [:] // 按序号合并 timescale_update / du 更新
        while true {
            let raw = try await receiveText(socket)
            for payload in splitFrames(raw) {
                if payload.hasPrefix("~h~") {
                    // 心跳原样回发
                    try await sendRaw(socket, "~m~\(payload.utf8.count)~m~\(payload)")
                    continue
                }
                guard let data = payload.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else { continue }
                if obj["session_id"] != nil { continue } // 服务器握手首条消息，忽略
                guard let method = obj["m"] as? String else { continue }

                switch method {
                case "timescale_update", "du":
                    mergeSeriesRows(from: obj, into: &rows)
                case "series_completed":
                    return rows.keys.sorted().map { rows[$0]! }
                case "symbol_error":
                    throw TradingViewClientError.symbolError(
                        "TradingView 无法解析品种 \(fullSymbol)，请检查交易所与代码组合")
                case "critical_error", "protocol_error":
                    throw TradingViewClientError.protocolError(
                        "TradingView 协议错误（\(method)），请稍后重试")
                default:
                    break
                }
            }
        }
    }

    /// 从 timescale_update / du 消息中提取 sds_1.s[]，按条目序号 i 合并。
    /// 每项 v = [ts秒, o, h, l, c, v(可能缺)]。
    private static func mergeSeriesRows(from obj: [String: Any], into rows: inout [Int: TVHistRow]) {
        guard let p = obj["p"] as? [Any], p.count >= 2,
              let body = p[1] as? [String: Any],
              let series = body["sds_1"] as? [String: Any],
              let items = series["s"] as? [Any]
        else { return }
        for item in items {
            guard let dict = item as? [String: Any],
                  let v = dict["v"] as? [Any], v.count >= 5
            else { continue }
            func num(_ i: Int) -> Double? { (v[i] as? NSNumber)?.doubleValue }
            guard let ts = num(0), let o = num(1), let h = num(2),
                  let l = num(3), let c = num(4)
            else { continue }
            let vol = v.count >= 6 ? (num(5) ?? 0) : 0
            let idx = (dict["i"] as? NSNumber)?.intValue ?? ((rows.keys.max() ?? -1) + 1)
            rows[idx] = (ts: ts, o: o, h: h, l: l, c: c, v: vol)
        }
    }

    // ── 帧编解码 ─────────────────────────────────────────────────────────

    /// 报文 = 连续的 "~m~<utf8字节长度>~m~<payload>"，按字节长度切分。
    static func splitFrames(_ raw: String) -> [String] {
        let bytes = Array(raw.utf8)
        var out: [String] = []
        var i = 0
        func marker() -> Bool { // "~m~"
            guard i + 3 <= bytes.count,
                  bytes[i] == 0x7E, bytes[i + 1] == 0x6D, bytes[i + 2] == 0x7E
            else { return false }
            i += 3
            return true
        }
        while i < bytes.count {
            guard marker() else { break }
            var len = 0
            var sawDigit = false
            while i < bytes.count, bytes[i] >= 0x30, bytes[i] <= 0x39 {
                len = len * 10 + Int(bytes[i] - 0x30)
                i += 1
                sawDigit = true
            }
            guard sawDigit, marker(), i + len <= bytes.count else { break }
            out.append(String(decoding: bytes[i..<(i + len)], as: UTF8.self))
            i += len
        }
        return out
    }

    private static func send(_ socket: URLSessionWebSocketTask, method: String, params: [Any]) async throws {
        let payload = try jsonString(["m": method, "p": params])
        try await sendRaw(socket, "~m~\(payload.utf8.count)~m~\(payload)")
    }

    private static func sendRaw(_ socket: URLSessionWebSocketTask, _ frame: String) async throws {
        do {
            try await socket.send(.string(frame))
        } catch {
            throw TradingViewClientError.network("TradingView 连接发送失败：\(error.localizedDescription)")
        }
    }

    private static func receiveText(_ socket: URLSessionWebSocketTask) async throws -> String {
        let message: URLSessionWebSocketTask.Message
        do {
            message = try await socket.receive()
        } catch {
            throw TradingViewClientError.network("TradingView 连接中断：\(error.localizedDescription)")
        }
        switch message {
        case .string(let s): return s
        case .data(let d): return String(decoding: d, as: UTF8.self)
        @unknown default: return ""
        }
    }

    // ── 工具 ─────────────────────────────────────────────────────────────

    private static func makeSocket() -> URLSessionWebSocketTask {
        var request = URLRequest(
            url: URL(string: "wss://data.tradingview.com/socket.io/websocket?from=chart%2F&type=chart")!)
        // 必须带 Origin，否则握手返回 HTTP 400
        request.setValue("https://data.tradingview.com", forHTTPHeaderField: "Origin")
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        return URLSession.shared.webSocketTask(with: request)
    }

    private static func randomSessionSuffix(_ length: Int) -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<length).map { _ in chars.randomElement()! })
    }

    private static func jsonString(_ obj: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}
