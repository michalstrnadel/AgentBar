import Foundation
import Security

/// One secret of AgentBar's own: a Keychain item for this device only, readable after
/// the first unlock. With `file` it is that file instead (0600), which is what a sandbox
/// copy (`AgentBarHome.isSandbox`) uses: it is signed differently, and would ask for the
/// person's password to read the real one.
struct SecretItem {
    let service: String
    let account: String
    var file: URL?

    func read() -> Data? {
        if let file { return try? Data(contentsOf: file) }
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    func write(_ data: Data) -> Bool {
        if let file {
            return FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600])
        }
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    /// True when it is gone, also when it never was.
    func delete() -> Bool {
        if let file { return (try? FileManager.default.removeItem(at: file)) != nil || !FileManager.default.fileExists(atPath: file.path) }
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}
