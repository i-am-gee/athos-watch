import Foundation
import Security

/// 云端转写 API Key 存储：只放本机钥匙串，限定本设备且不参与 iCloud 同步。
/// 不把密钥写进 UserDefaults、日志或手表协议。
///
/// 凭据按**目标端点**（补全后的 `/audio/transcriptions` 地址）隔离：
/// 改了 Base URL 就查不到旧地址的 Key，避免把已保存的凭据发往尚未确认的新服务。
enum CloudCredentialStore {

    private static let service = "com.kakaqiang.athos.cloud-asr"

    static func account(for endpoint: String) -> String { "apiKey|" + endpoint }

    static func load(for endpoint: String) -> String {
        guard !endpoint.isEmpty else { return "" }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: endpoint),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }

    static func load(for endpoint: URL?) -> String {
        guard let endpoint else { return "" }
        return load(for: endpoint.absoluteString)
    }

    /// 原位更新（先 `SecItemUpdate`，不存在再新增）；空 Key 表示删除该端点的凭据。
    /// 更新失败时旧凭据保持不变，不会出现「先删后加失败」导致凭据丢失。
    @discardableResult
    static func save(_ key: String, for endpoint: String) -> Bool {
        guard !endpoint.isEmpty else { return false }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: endpoint)
        ]
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            let status = SecItemDelete(baseQuery as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let updates: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updates as CFDictionary)
        if updateStatus == errSecSuccess { return true }
        guard updateStatus == errSecItemNotFound else { return false }
        var addition = baseQuery
        addition[kSecValueData as String] = data
        addition[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        addition[kSecAttrSynchronizable as String] = kCFBooleanFalse as Any
        return SecItemAdd(addition as CFDictionary, nil) == errSecSuccess
    }

    static func delete(for endpoint: String) {
        guard !endpoint.isEmpty else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: endpoint)
        ]
        SecItemDelete(query as CFDictionary)
    }
}
