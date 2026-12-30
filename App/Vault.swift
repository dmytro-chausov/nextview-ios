import Foundation
import Security

/// Passwords the person lets the app remember (sign-in of their own server, passwords of rooms): in the iOS Keychain only,
/// on this device, never in the app's plain settings, logs or statistics.
enum Vault {
    private static let service = "app.nextview.ios.cred"

    static func save(key: String, user: String, pass: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: ["u": user, "p": pass]) else { return }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
        var a = q
        a[kSecValueData as String] = data
        a[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(a as CFDictionary, nil)
    }

    static func load(key: String) -> (user: String, pass: String)? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data,
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: String], let u = o["u"], let p = o["p"] else { return nil }
        return (u, p)
    }

    static func delete(key: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key] as CFDictionary)
    }

    /// Everything the app remembered (sign out / remove the server).
    static func deleteAll() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
    }

    /// Self-test helper: does the Keychain work in this build?
    static func selfCheck() -> Bool {
        save(key: "selftest", user: "u", pass: "p")
        let ok = load(key: "selftest")?.pass == "p"
        delete(key: "selftest")
        return ok
    }
}
