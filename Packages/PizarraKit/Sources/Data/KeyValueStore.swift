import Foundation
import Domain

/// Prefs simples (rol elegido, "recordar sesión"). Tokens reales: Keychain (F7).
public protocol KeyValueStore: Sendable {
    func set(_ value: String?, forKey key: String) async
    func get(_ key: String) async -> String?
    func setBool(_ value: Bool?, forKey key: String) async
    func bool(_ key: String) async -> Bool?
}

public actor UserDefaultsStore: KeyValueStore {
    private let defaults: UserDefaults
    public init(suite: String = "pizarra.kv") {
        defaults = UserDefaults(suiteName: suite) ?? .standard
    }
    public func set(_ value: String?, forKey key: String) { defaults.set(value, forKey: key) }
    public func get(_ key: String) -> String? { defaults.string(forKey: key) }
    public func setBool(_ value: Bool?, forKey key: String) { defaults.set(value, forKey: key) }
    public func bool(_ key: String) -> Bool? {
        defaults.object(forKey: key) == nil ? nil : defaults.bool(forKey: key)
    }
}
