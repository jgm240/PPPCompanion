// The printer's token is a secret key, so it lives in the login keychain, not in preferences.
import Foundation
import Security

enum Keychain {
    // Kept under the original name so a token saved before the app was renamed still loads.
    private static let service = "MiPrinter printer token"

    static func token(for address: String) -> String {
        let q: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: address,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return "" }
        return String(decoding: d, as: UTF8.self)
    }

    @discardableResult
    static func setToken(_ token: String, for address: String) -> Bool {
        let base: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: address]
        SecItemDelete(base as CFDictionary)
        guard !token.isEmpty else { return true }
        var add = base
        add[kSecValueData] = Data(token.utf8)
        add[kSecAttrLabel] = "PPPCompanion token"
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
