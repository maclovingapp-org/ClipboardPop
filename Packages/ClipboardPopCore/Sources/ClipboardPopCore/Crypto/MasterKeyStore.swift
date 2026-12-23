import CryptoKit
import Foundation
import Security

public enum KeyStoreError: Error, Equatable, Sendable {
    /// The user denied access in the Keychain prompt, or the item's access list rejects this build.
    case accessDenied
    /// The keychain is locked or cannot show its prompt right now.
    case interactionNotAllowed
    /// Any other Keychain failure (OSStatus kept for diagnostics).
    case unavailable(OSStatus)
    /// The stored item is not a valid key.
    case malformed
}

/// Where the per-install master key lives. Implementations may block (the Keychain can show a
/// prompt), so callers must never use them on the main actor.
public protocol MasterKeyStore: Sendable {
    /// Returns `nil` when no key exists yet.
    func loadKey() throws(KeyStoreError) -> SymmetricKey?
    /// Stores a new key. Fails rather than overwrite an existing one.
    func storeNewKey(_ key: SymmetricKey) throws(KeyStoreError)
    /// Removes the key. Only called from an explicit, confirmed reset.
    func deleteKey() throws(KeyStoreError)
}

/// The login-keychain implementation.
///
/// Note for ad-hoc signed builds: the keychain access list trusts the exact code signature that
/// created the item, so after replacing the app with a differently signed build macOS asks once
/// whether the new build may use the key ("Always Allow"). Denying leaves history locked — never
/// replaced or downgraded to plaintext — until access is allowed or the user resets history.
public struct KeychainMasterKeyStore: MasterKeyStore {
    public let service: String
    public let account: String

    public init(service: String, account: String = "history-encryption-key") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
    }

    public func loadKey() throws(KeyStoreError) -> SymmetricKey? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, data.count == 32 else { throw .malformed }
            return SymmetricKey(data: data)
        case errSecItemNotFound:
            return nil
        default:
            throw Self.map(status)
        }
    }

    public func storeNewKey(_ key: SymmetricKey) throws(KeyStoreError) {
        var query = baseQuery
        query[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        query[kSecAttrLabel as String] = "ClipboardPop history encryption key"
        query[kSecAttrDescription as String] = "Encrypts ClipboardPop's local clipboard history"
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw Self.map(status) }
    }

    public func deleteKey() throws(KeyStoreError) {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.map(status) }
    }

    static func map(_ status: OSStatus) -> KeyStoreError {
        switch status {
        case errSecAuthFailed, errSecUserCanceled:
            .accessDenied
        case errSecInteractionNotAllowed, errSecNotAvailable, errSecNoSuchKeychain:
            .interactionNotAllowed
        default:
            .unavailable(status)
        }
    }
}

/// A key store that never touches the Keychain. Used by tests and the benchmark harness.
public final class InMemoryKeyStore: MasterKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var key: SymmetricKey?
    private var failure: KeyStoreError?

    public init(key: SymmetricKey? = nil) {
        self.key = key
    }

    /// Makes subsequent loads fail, simulating a locked or denied Keychain.
    public func simulateFailure(_ failure: KeyStoreError?) {
        lock.withLock { self.failure = failure }
    }

    public func loadKey() throws(KeyStoreError) -> SymmetricKey? {
        let (key, failure) = lock.withLock { (self.key, self.failure) }
        if let failure { throw failure }
        return key
    }

    public func storeNewKey(_ key: SymmetricKey) throws(KeyStoreError) {
        let failure = lock.withLock { self.failure }
        if let failure { throw failure }
        lock.withLock { self.key = key }
    }

    public func deleteKey() throws(KeyStoreError) {
        lock.withLock { self.key = nil }
    }
}
