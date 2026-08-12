import Foundation

/// 统一加载策略提示词（Resources/prompts）与内部提取常量（Resources/prompts_internal）。
/// 带进程级缓存；找不到文件时返回 "[ERROR: could not load X]"，不崩溃。
final class PromptLibrary: @unchecked Sendable {
    static let shared = PromptLibrary()

    private let lock = NSLock()
    private var cache: [String: String] = [:]

    private init() {}

    /// 加载外部策略 txt（如 "二元决策.txt"）。
    func strategyText(_ filename: String) -> String {
        load(subdirectory: "prompts", filename: filename)
    }

    /// 加载提取的内部常量（传常量名，不带扩展名，如 "_STAGE1_OUTPUT_REMINDER"）。
    func internalText(_ constantName: String) -> String {
        load(subdirectory: "prompts_internal", filename: constantName + ".txt")
    }

    private func load(subdirectory: String, filename: String) -> String {
        let key = "\(subdirectory)/\(filename)"
        lock.lock()
        if let cached = cache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        var content = "[ERROR: could not load \(filename)]"
        if let base = FinanceAgentResourceBundle.current.resourceURL {
            let url = base.appendingPathComponent(subdirectory).appendingPathComponent(filename)
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                content = text
            }
        }
        lock.lock()
        cache[key] = content
        lock.unlock()
        return content
    }
}
