import Foundation
import os

/// 统一加载策略提示词（Resources/prompts）与内部提取常量（Resources/prompts_internal）。
/// 带进程级缓存；找不到文件时返回 "[ERROR: could not load X]"，不崩溃。
final class PromptLibrary: Sendable {
    static let shared = PromptLibrary()

    private let cache = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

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
        if let cached = cache.withLock({ $0[key] }) {
            return cached
        }

        let content: String
        if let base = FinanceAgentResourceBundle.current.resourceURL,
           let text = try? String(
               contentsOf: base.appendingPathComponent(subdirectory).appendingPathComponent(filename),
               encoding: .utf8
           ) {
            content = text
        } else {
            content = "[ERROR: could not load \(filename)]"
        }
        cache.withLock { $0[key] = content }
        return content
    }
}
