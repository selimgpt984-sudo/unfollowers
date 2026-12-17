import Foundation
import Security

/// Keeps the bridge token in the Keychain (not in plain preferences). URL is not secret and lives in UserDefaults.
public enum TokenStore {
    static let service = "wa.bridge.token"

    public static func save(_ token: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(token.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    public static func load() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    public static func clear() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
    }

    public static func loadConfig(defaults: UserDefaults = .standard) -> BridgeConfig? {
        guard let url = defaults.string(forKey: "bridgeURL"), let token = load() else { return nil }
        return BridgeConfig.make(url: url, token: token)
    }
    public static func saveConfig(_ c: BridgeConfig, defaults: UserDefaults = .standard) {
        defaults.set(c.baseURL.absoluteString, forKey: "bridgeURL")
        save(c.token)
    }
}
