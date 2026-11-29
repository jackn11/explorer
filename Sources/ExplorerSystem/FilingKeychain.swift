import Foundation
import Security

/// What the filing assistant keeps secret, in the user's login Keychain (never in a file or in Explorer's
/// settings), under "Explorer filing".
public enum FilingKeychain {
    public enum Item: String, Sendable, CaseIterable {
        /// The key the user brought for a server of their choice.
        case ownKey = "Own key"
        /// The token that names this user's account with the credit service.
        case creditAccount = "Credit account"
        /// The key the credit service gave that account for asking the model.
        case creditKey = "Credit key"
    }

    static let service = "Explorer filing"

    public static func read(_ item: Item) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: item.rawValue, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        let value = String(decoding: data, as: UTF8.self)
        return value.isEmpty ? nil : value
    }

    /// Keeps the value, or forgets it when nil. False when the Keychain refused.
    @discardableResult
    public static func save(_ value: String?, as item: Item) -> Bool {
        let match: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: item.rawValue]
        SecItemDelete(match as CFDictionary)
        guard let value, !value.isEmpty else { return true }
        var adding = match
        adding[kSecValueData as String] = Data(value.utf8)
        adding[kSecAttrLabel as String] = "Explorer filing: " + item.rawValue
        return SecItemAdd(adding as CFDictionary, nil) == errSecSuccess
    }
}
