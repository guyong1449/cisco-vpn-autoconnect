import Foundation
import Security
import CSOConnectCore

enum KeychainError: LocalizedError {
    case operation(OSStatus)
    var errorDescription: String? { "Keychain access failed. Unlock your login keychain and try again." }
}

enum PasswordStore {
    private static let service = "org.cso-connect.macos.vpn"

    private static func query(_ profile: Profile) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: profile.credentialAccount]
    }

    static func exists(_ profile: Profile) -> Bool {
        var request = query(profile)
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        return SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess
    }

    static func read(_ profile: Profile) throws -> String? {
        var request = query(profile)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data,
              let password = String(data: bytes, encoding: .utf8) else {
            throw KeychainError.operation(status)
        }
        return password
    }

    static func write(_ password: String, for profile: Profile) throws {
        let key = query(profile)
        let data = Data(password.utf8)
        let status = SecItemUpdate(key as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw KeychainError.operation(status) }
        var item = key
        item[kSecAttrLabel as String] = "Cisco Auto Connect – \(profile.name)"
        item[kSecValueData as String] = data
        let result = SecItemAdd(item as CFDictionary, nil)
        guard result == errSecSuccess else { throw KeychainError.operation(result) }
    }

    static func delete(_ profile: Profile) throws {
        let status = SecItemDelete(query(profile) as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound { throw KeychainError.operation(status) }
    }
}
