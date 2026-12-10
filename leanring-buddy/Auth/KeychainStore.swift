//
//  KeychainStore.swift
//  leanring-buddy
//
//  Small generic-password Keychain wrapper (service `com.deskbuddy.app`).
//  If a Keychain write fails (for example an unsigned debug build whose
//  signature changed and the user dismissed the access prompt), the value
//  goes to UserDefaults instead with a warning, so sign-in still survives a
//  relaunch. Reads check the Keychain first, then that fallback.
//

import Foundation
import Security

nonisolated final class KeychainStore: Sendable {
    static let defaultServiceName = "com.deskbuddy.app"
    static let shared = KeychainStore(serviceName: defaultServiceName)

    let serviceName: String

    init(serviceName: String) {
        self.serviceName = serviceName
    }

    /// Stores `data` under `account`, replacing any previous value.
    func set(_ data: Data, account: String) {
        let deleteStatus = SecItemDelete(baseQuery(account: account) as CFDictionary)
        if deleteStatus != errSecSuccess && deleteStatus != errSecItemNotFound {
            print("⚠️ KeychainStore: delete before write failed for \(account) (OSStatus \(deleteStatus))")
        }

        var addQuery = baseQuery(account: account)
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)

        if addStatus == errSecSuccess {
            UserDefaults.standard.removeObject(forKey: userDefaultsFallbackKey(account: account))
        } else {
            print("⚠️ KeychainStore: Keychain write failed for \(account) (OSStatus \(addStatus)); falling back to UserDefaults")
            UserDefaults.standard.set(data, forKey: userDefaultsFallbackKey(account: account))
        }
    }

    /// The stored value for `account`, or nil.
    func data(account: String) -> Data? {
        var readQuery = baseQuery(account: account)
        readQuery[kSecReturnData as String] = true
        readQuery[kSecMatchLimit as String] = kSecMatchLimitOne

        var readResult: CFTypeRef?
        let readStatus = SecItemCopyMatching(readQuery as CFDictionary, &readResult)
        if readStatus == errSecSuccess, let storedData = readResult as? Data {
            return storedData
        }
        if readStatus != errSecItemNotFound {
            print("⚠️ KeychainStore: Keychain read failed for \(account) (OSStatus \(readStatus))")
        }
        return UserDefaults.standard.data(forKey: userDefaultsFallbackKey(account: account))
    }

    /// Removes `account` from both the Keychain and the UserDefaults fallback.
    func remove(account: String) {
        let deleteStatus = SecItemDelete(baseQuery(account: account) as CFDictionary)
        if deleteStatus != errSecSuccess && deleteStatus != errSecItemNotFound {
            print("⚠️ KeychainStore: Keychain delete failed for \(account) (OSStatus \(deleteStatus))")
        }
        UserDefaults.standard.removeObject(forKey: userDefaultsFallbackKey(account: account))
    }

    private func baseQuery(account: String) -> [String: Any] {
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
        ]
    }

    private func userDefaultsFallbackKey(account: String) -> String {
        return "\(serviceName).keychainFallback.\(account)"
    }
}
