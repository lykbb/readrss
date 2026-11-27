import Foundation
import Security

/// 模型接口与名称存在偏好设置；API Key 只写入钥匙串，不进 UserDefaults，也不写日志。
@MainActor
@Observable
final class ModelCredentialStore {
    static let shared = ModelCredentialStore()

    private static let endpointKey = "modelEndpoint"
    private static let modelNameKey = "modelName"
    private static let keychainService = "dev.local.Reader.model"
    private static let keychainAccount = "apiKey"

    var endpoint: String
    var modelName: String
    private(set) var hasKey: Bool

    private init() {
        endpoint = UserDefaults.standard.string(forKey: Self.endpointKey) ?? ""
        modelName = UserDefaults.standard.string(forKey: Self.modelNameKey) ?? ""
        hasKey = (try? Self.readKey())?.isEmpty == false
    }

    var isConfigured: Bool {
        hasKey && normalizedEndpoint() != nil && !modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func saveEndpointAndModel() {
        UserDefaults.standard.set(endpoint.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.endpointKey)
        UserDefaults.standard.set(modelName.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.modelNameKey)
    }

    func saveKey(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try deleteKey()
            return
        }
        try Self.writeKey(trimmed)
        hasKey = true
    }

    func deleteKey() throws {
        try Self.removeKey()
        hasKey = false
    }

    func apiKey() -> String? {
        try? Self.readKey()
    }

    func normalizedEndpoint() -> URL? {
        var raw = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.hasSuffix("/") { raw.removeLast() }
        if raw.hasSuffix("/chat/completions") {
            return URL(string: raw)
        }
        if raw.hasSuffix("/v1") {
            return URL(string: raw + "/chat/completions")
        }
        return URL(string: raw + "/v1/chat/completions")
    }

    private static func writeKey(_ key: String) throws {
        try removeKey()
        let data = Data(key.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: data
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "无法把密钥写入钥匙串。"])
        }
    }

    private static func readKey() throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "无法读取钥匙串中的密钥。"])
        }
        return String(data: data, encoding: .utf8)
    }

    private static func removeKey() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "无法删除钥匙串中的密钥。"])
        }
    }
}
