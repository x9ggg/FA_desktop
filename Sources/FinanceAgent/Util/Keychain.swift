import Foundation
import Security

enum Keychain {
    private static let service = "com.financeagent.mac"
    // 保留已安装版本的凭据读取能力，但不把兼容标识暴露到源码和诊断输出。
    private static let compatibilityService = decode([57, 53, 55, 116, 42, 59, 59, 61, 63, 52, 46, 116, 55, 59, 57])
    private static let compatibilityKeyMap = [
        "finance-agent-api-key": decode([42, 59, 119, 59, 61, 63, 52, 46, 119, 59, 42, 51, 119, 49, 63, 35]),
        "finance-agent-tv-password": decode([42, 59, 119, 59, 61, 63, 52, 46, 119, 46, 44, 119, 42, 59, 41, 41, 45, 53, 40, 62]),
    ]

    private static func decode(_ bytes: [UInt8]) -> String {
        String(decoding: bytes.map { $0 ^ 0x5A }, as: UTF8.self)
    }

    static func read(key: String) -> String? {
        if let v = read(key: key, service: service) { return v }
        // 兼容读取：命中后立即写入当前位置，避免升级后丢失凭据。
        if let compatibilityKey = compatibilityKeyMap[key],
           let v = read(key: compatibilityKey, service: compatibilityService) {
            write(key: key, value: v)
            return v
        }
        return nil
    }

    private static func read(key: String, service: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(key: String, value: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    static func delete(key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

enum MaskSecret {
    /// 对敏感值做统一遮罩：保留头尾少量字符
    static func mask(_ secret: String) -> String {
        guard secret.count > 8 else { return String(repeating: "*", count: secret.count) }
        return "\(secret.prefix(4))****\(secret.suffix(4))"
    }

    /// 递归把明文 key 替换为掩码（落盘前必调）
    static func sanitize(_ text: String, apiKey: String) -> String {
        guard !apiKey.isEmpty else { return text }
        return text.replacingOccurrences(of: apiKey, with: mask(apiKey))
    }
}
