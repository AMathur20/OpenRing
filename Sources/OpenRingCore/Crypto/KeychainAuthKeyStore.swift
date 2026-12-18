import Foundation
import Security

/// Errors raised when loading, saving, or deleting the Oura Ring AES-128 key.
public enum KeychainError: Error, Sendable, Equatable, LocalizedError {
    case invalidKeyLength(Int)
    case osStatus(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidKeyLength(let actual):
            return "Invalid AES-128 key length: expected 16 bytes, got \(actual)."
        case .osStatus(let status):
            return "Keychain operation failed with OSStatus \(status)."
        }
    }
}

/// Alias for `KeychainError` for semantic clarity across `AuthKeyStoring` implementations.
public typealias KeychainAuthKeyError = KeychainError

/// Abstraction for local storage of the 16-byte Oura Ring AES-128 authentication key.
public protocol AuthKeyStoring: Sendable {
    func loadKey() throws -> Data?
    func saveKey(_ key: Data) throws
    func deleteKey() throws
    func loadOrCreateKey() throws -> (key: Data, isNewlyGenerated: Bool)
}

/// Persistent local Keychain store for the 16-byte Oura Ring AES-128 authentication key.
public struct KeychainAuthKeyStore: AuthKeyStoring, Sendable {
    public let service: String
    public let account: String

    public init(service: String = "org.openring.auth", account: String = "ring_aes128_key") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    /// Loads the persisted 16-byte AES-128 key from Keychain, or returns `nil` if none is stored.
    public func loadKey() throws -> Data? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainError.osStatus(status)
        }
        guard let data = item as? Data else {
            throw KeychainError.invalidKeyLength(0)
        }
        guard data.count == 16 else {
            throw KeychainError.invalidKeyLength(data.count)
        }
        return data
    }

    /// Saves or updates the 16-byte AES-128 key in Keychain.
    public func saveKey(_ key: Data) throws {
        guard key.count == 16 else {
            throw KeychainError.invalidKeyLength(key.count)
        }

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = key
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return
        }

        if addStatus == errSecDuplicateItem {
            let attributesToUpdate: [String: Any] = [
                kSecValueData as String: key
            ]
            let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributesToUpdate as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw KeychainError.osStatus(updateStatus)
            }
            return
        }

        throw KeychainError.osStatus(addStatus)
    }

    /// Deletes the persisted AES-128 key from Keychain (succeeds if already absent).
    public func deleteKey() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.osStatus(status)
        }
    }

    /// Loads an existing persisted key, or generates, saves, and returns a new random 16-byte key.
    public func loadOrCreateKey() throws -> (key: Data, isNewlyGenerated: Bool) {
        if let existing = try loadKey() {
            return (existing, false)
        }
        let generated = try OuraAuthCrypto.generateRandomKey()
        try saveKey(generated)
        return (generated, true)
    }
}

/// Thread-safe, in-memory `AuthKeyStoring` implementation for hermetic unit tests without touching host Keychain.
public final class InMemoryAuthKeyStore: AuthKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storedKey: Data?

    public init(initialKey: Data? = nil) {
        if let key = initialKey, key.count == 16 {
            self.storedKey = key
        } else {
            self.storedKey = nil
        }
    }

    public func loadKey() throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return storedKey
    }

    public func saveKey(_ key: Data) throws {
        guard key.count == 16 else {
            throw KeychainAuthKeyError.invalidKeyLength(key.count)
        }
        lock.lock()
        storedKey = key
        lock.unlock()
    }

    public func deleteKey() throws {
        lock.lock()
        storedKey = nil
        lock.unlock()
    }

    public func loadOrCreateKey() throws -> (key: Data, isNewlyGenerated: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if let existing = storedKey {
            return (existing, false)
        }
        let generated = try OuraAuthCrypto.generateRandomKey()
        storedKey = generated
        return (generated, true)
    }
}
