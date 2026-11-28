import Foundation
import Security

/// The OpenAI key the filing assistant asks with, kept in the user's login Keychain (never in a file or in
/// Explorer's settings), under "Explorer filing".
public enum FilingKeychain {
    static let service = "Explorer filing"
    static let account = "OpenAI API key"

    public static func read() -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        let key = String(decoding: data, as: UTF8.self)
        return key.isEmpty ? nil : key
    }

    /// Keeps the key, or forgets it when nil. False when the Keychain refused.
    @discardableResult
    public static func save(_ key: String?) -> Bool {
        let match: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(match as CFDictionary)
        guard let key, !key.isEmpty else { return true }
        var adding = match
        adding[kSecValueData as String] = Data(key.utf8)
        adding[kSecAttrLabel as String] = "Explorer filing: OpenAI API key"
        return SecItemAdd(adding as CFDictionary, nil) == errSecSuccess
    }
}
