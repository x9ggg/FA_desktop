import Foundation

/// 分析记录落盘（records/pending）。
/// 文件名 {yyyy-MM-dd_HH-mm-ss}_{symbol}_{tf}.json（使用 mm 表示分钟）。
/// 写盘前整体文本过 MaskSecret.sanitize；磁盘错误只 print 不抛。
final class PendingWriter: Sendable {
    private let pendingDir: URL
    private let apiKey: String

    private static func makeTimestampFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"  // 真分钟（mm），避免月份字段混淆
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }

    init(pendingDir: URL = AppPaths.recordsPendingDir, apiKey: String = "") {
        self.pendingDir = pendingDir
        self.apiKey = apiKey
        do {
            try FileManager.default.createDirectory(at: pendingDir, withIntermediateDirectories: true)
        } catch {
            print("PendingWriter: 创建目录失败 \(pendingDir.path): \(error)")
        }
    }

    // MARK: - 公开 API

    /// 完整记录落盘。返回写入路径（失败返回 nil）。
    @discardableResult
    func saveFull(_ record: JSONValue) -> URL? {
        let path = pendingDir.appendingPathComponent(Self.buildBasename(record) + ".json")
        writeJSON(record, to: path)
        return path
    }

    /// 部分记录落盘，注入 _partial_reason；exception 存在时同步 partial_reason。
    @discardableResult
    func savePartial(_ record: JSONValue, reason: String) -> URL? {
        var data = record
        data["_partial_reason"] = .string(reason)
        if var exc = data["exception"].objectValue {
            exc["partial_reason"] = .string(reason)
            data["exception"] = .object(exc)
        }
        let path = pendingDir.appendingPathComponent(Self.buildBasename(record) + ".json")
        writeJSON(data, to: path)
        return path
    }

    /// 追问轮次 append 到同名 .followups.jsonl。
    func appendFollowup(basename: String, turn: JSONValue) {
        let path = pendingDir.appendingPathComponent(basename + ".followups.jsonl")
        let line = MaskSecret.sanitize(turn.serialized(), apiKey: apiKey) + "\n"
        do {
            if FileManager.default.fileExists(atPath: path.path) {
                let handle = try FileHandle(forWritingTo: path)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: Data(line.utf8))
            } else {
                try line.write(to: path, atomically: true, encoding: .utf8)
            }
        } catch {
            print("PendingWriter: 追问写盘失败 \(path.path): \(error)")
        }
    }

    /// 记录文件名主干：{yyyy-MM-dd_HH-mm-ss}_{symbol}_{tf}。
    static func buildBasename(_ record: JSONValue) -> String {
        let ms = record["meta"]["timestamp_local_ms"].doubleValue ?? Date().timeIntervalSince1970 * 1000
        let symbol = record["meta"]["symbol"].stringValue ?? "UNKNOWN"
        let timeframe = record["meta"]["timeframe"].stringValue ?? "tf"
        let ts = makeTimestampFormatter().string(from: Date(timeIntervalSince1970: ms / 1000))
        return "\(ts)_\(symbol)_\(timeframe)"
    }

    // MARK: - 内部

    private func writeJSON(_ data: JSONValue, to path: URL) {
        let text = MaskSecret.sanitize(data.serialized(pretty: true), apiKey: apiKey)
        do {
            try text.write(to: path, atomically: true, encoding: .utf8)
        } catch {
            print("PendingWriter: 写盘失败 \(path.path): \(error)")
        }
    }
}
