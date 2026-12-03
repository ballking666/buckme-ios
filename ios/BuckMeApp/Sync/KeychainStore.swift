import Foundation
import Security

enum KeychainStore {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.ballking666.buckme.sync",
         kSecAttrAccount as String: account]
    }

    static func read(account: String) throws -> String {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let bytes = item as? Data,
              let token = String(data: bytes, encoding: .utf8) else { throw KeychainFailure() }
        return token
    }

    static func write(_ token: String, account: String) throws {
        let request = query(account)
        if token.isEmpty {
            let status = SecItemDelete(request as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainFailure() }
            return
        }
        let value = [kSecValueData as String: Data(token.utf8)]
        var status = SecItemUpdate(request as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var item = request
            item[kSecValueData as String] = Data(token.utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecDuplicateItem { status = SecItemUpdate(request as CFDictionary, value as CFDictionary) }
        }
        guard status == errSecSuccess else { throw KeychainFailure() }
    }

    struct KeychainFailure: LocalizedError {
        var errorDescription: String? { "钥匙串暂时打不开，解锁手机后再试。" }
    }
}
