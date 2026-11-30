import Foundation
import Security

/// Tokens móviles recordados en Keychain; nunca se reutilizan las preferencias de Sanctum.
public actor InnovacionKeychainStore: KeyValueStore {
    public init() {}
    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "mx.uveg.pizarra.innovacion",
         kSecAttrAccount as String: key]
    }
    public func set(_ value: String?, forKey key: String) {
        let q = query(key)
        guard let value else { SecItemDelete(q as CFDictionary); return }
        let data = Data(value.utf8)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = q; item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(item as CFDictionary, nil)
        }
    }
    public func get(_ key: String) -> String? {
        var q = query(key); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    public func setBool(_ value: Bool?, forKey key: String) { set(value.map(String.init), forKey: key) }
    public func bool(_ key: String) -> Bool? { get(key).flatMap(Bool.init) }
}
