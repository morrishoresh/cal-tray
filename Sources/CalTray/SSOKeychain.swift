import Foundation
import Security

/// The Microsoft SSO user name and password: a generic-password item in the login keychain, named in
/// Outlook settings. An existing item is used whoever saved it, so another app can share it; with none,
/// `store` creates it. Saving updates an existing item in place, so the apps allowed to read it keep
/// their access. A rebuilt app gets a Keychain prompt on its first read: answer Always Allow.
enum SSOKeychain {
    struct Credentials: Equatable {
        let account: String
        let password: String
    }

    static let itemNameKey = "ssoKeychainItem"
    /// Description (the "Kind" in Keychain Access) of items created by CalTray.
    private static let kind = "CalTray password"

    /// The item's name; nil when none is set.
    static var itemName: String? {
        let name = UserDefaults.standard.string(forKey: itemNameKey)?.trimmingCharacters(in: .whitespaces)
        return name?.isEmpty == false ? name : nil
    }

    private static func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: name]
    }

    /// The saved account; reads attributes only, so there is no Keychain prompt.
    static func account() -> String? {
        guard let itemName else { return nil }
        var query = query(itemName)
        query[kSecReturnAttributes] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let item = result as? [String: Any] else { return nil }
        return item[kSecAttrAccount as String] as? String
    }

    static func read() -> Credentials? {
        guard let itemName else { return nil }
        var query = query(itemName)
        query[kSecReturnAttributes] = true
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let item = result as? [String: Any],
              let account = item[kSecAttrAccount as String] as? String,
              let data = item[kSecValueData as String] as? Data,
              let password = String(data: data, encoding: .utf8), !password.isEmpty else { return nil }
        return Credentials(account: account, password: password)
    }

    /// Updates the item, or creates it when there is none. False when no name is set or saving failed.
    @discardableResult
    static func store(_ credentials: Credentials) -> Bool {
        guard let itemName else { return false }
        let changes: [CFString: Any] = [kSecAttrAccount: credentials.account, kSecValueData: Data(credentials.password.utf8)]
        let status = SecItemUpdate(query(itemName) as CFDictionary, changes as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var item = query(itemName).merging(changes) { $1 }
        item[kSecAttrLabel] = itemName
        item[kSecAttrDescription] = kind
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
