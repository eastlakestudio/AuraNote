import Foundation
import Security

/// Keychain 读写工具，用于安全存储敏感信息（如 API Token、模型 API-Key）
enum KeychainHelper {

    private static let service = "com.eastlakestudio.auranote"
    static let defaultTokenKey = "llm_token"

    private static let lock = NSLock()
    private static var inMemoryCache: [String: String] = [:]
    private static let legacyPrefix = "auranote_keychain_fallback_"

    private static func itemQuery(for key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }

    private static func store(_ value: String, forKey key: String) -> OSStatus {
        let query = itemQuery(for: key)
        let data = Data(value.utf8)
        var item = query
        item[kSecValueData as String] = data
        // On macOS retain the login keychain used by earlier releases.
        #if !os(macOS)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        #endif
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecDuplicateItem else { return status }
        let attributes = [kSecValueData as String: data]
        return SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }

    /// 供单元测试清除内存缓存，模拟进程完全退出重启
    static func clearInMemoryCacheForTesting() {
        lock.withLock { inMemoryCache.removeAll() }
    }

    /// 迁移升级前留下的配置副本，钥匙串暂不可用时留待下次重试。
    static func migrateLegacyEntries() {
        for entry in UserDefaults.standard.dictionaryRepresentation().keys where entry.hasPrefix(legacyPrefix) {
            _ = read(forKey: String(entry.dropFirst(legacyPrefix.count)))
        }
    }

    @discardableResult
    static func save(_ value: String, forKey key: String) -> Bool {
        guard !value.isEmpty else { return delete(forKey: key) }
        return lock.withLock {
            let status = store(value, forKey: key)
            guard status == errSecSuccess else {
                AppLog.warn("[KeychainHelper] Keychain write failed (\(status))")
                return false
            }
            inMemoryCache[key] = value
            UserDefaults.standard.removeObject(forKey: legacyPrefix + key)
            return true
        }
    }

    static func read(forKey key: String) -> String? {
        lock.withLock {
            var query = itemQuery(for: key)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne

            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            let defaults = UserDefaults.standard
            let legacyKey = legacyPrefix + key

            if status == errSecSuccess,
               let data = result as? Data,
               let value = String(data: data, encoding: .utf8), !value.isEmpty {
                inMemoryCache[key] = value
                defaults.removeObject(forKey: legacyKey)
                return value
            }

            if let encoded = defaults.string(forKey: legacyKey),
               let data = Data(base64Encoded: encoded),
               let value = String(data: data, encoding: .utf8), !value.isEmpty {
                let migrationStatus = store(value, forKey: key)
                guard migrationStatus == errSecSuccess else {
                    AppLog.warn("[KeychainHelper] Legacy key migration pending (\(migrationStatus))")
                    return inMemoryCache[key]
                }
                inMemoryCache[key] = value
                defaults.removeObject(forKey: legacyKey)
                return value
            }

            return status == errSecItemNotFound ? nil : inMemoryCache[key]
        }
    }

    @discardableResult
    static func delete(forKey key: String) -> Bool {
        lock.withLock {
            let status = SecItemDelete(itemQuery(for: key) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                AppLog.warn("[KeychainHelper] Keychain deletion failed (\(status))")
                return false
            }
            inMemoryCache.removeValue(forKey: key)
            UserDefaults.standard.removeObject(forKey: legacyPrefix + key)
            return true
        }
    }

    // MARK: - 云端模型 API-Key 安全存取

    /// 模型专属 Keychain Account 标识
    static func keychainKey(forModelId modelId: String) -> String {
        let cleanId = modelId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "cloud_model_api_key_\(cleanId)"
    }

    /// 安全保存指定云端模型的 API Key
    @discardableResult
    static func saveAPIKey(_ value: String, forModelId modelId: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = keychainKey(forModelId: modelId)
        if trimmed.isEmpty {
            return delete(forKey: key)
        }
        return save(trimmed, forKey: key)
    }

    /// 从 Keychain 读取指定模型的专属 API Key
    static func readAPIKey(forModelId modelId: String) -> String? {
        read(forKey: keychainKey(forModelId: modelId))
    }

    /// 从 Keychain 删除指定云端模型的 API Key
    @discardableResult
    static func deleteAPIKey(forModelId modelId: String) -> Bool {
        let key = keychainKey(forModelId: modelId)
        return delete(forKey: key)
    }

    /// 脱敏输出 API Key（用于安全展示或调试日志，防止全量泄露）
    static func maskedKey(_ key: String) -> String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.count <= 6 {
            return "******"
        }
        let prefixCount = min(3, max(1, trimmed.count / 3))
        let suffixCount = min(4, max(1, trimmed.count / 3))
        let prefix = trimmed.prefix(prefixCount)
        let suffix = trimmed.suffix(suffixCount)
        return "\(prefix)***\(suffix)"
    }
}
