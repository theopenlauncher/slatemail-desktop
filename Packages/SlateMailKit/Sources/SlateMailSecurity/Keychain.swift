import Foundation
import Security

/// Errors from Keychain operations, carrying the underlying `OSStatus`.
public struct KeychainError: Error, Equatable, LocalizedError {
    public let status: OSStatus
    public let operation: String

    public init(status: OSStatus, operation: String) {
        self.status = status
        self.operation = operation
    }

    public var errorDescription: String? {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
        return "Keychain \(operation) failed: \(message)"
    }
}

/// Minimal secret storage. Implementations must never log secret values.
public protocol SecretStore: Sendable {
    func data(for key: String) throws -> Data?
    func set(_ data: Data, for key: String) throws
    func delete(_ key: String) throws
}

/// Generic-password Keychain storage scoped to one service name.
///
/// Items are `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`: available to background sync after the
/// first unlock, never synchronised to iCloud and never restored onto another device from a backup.
public struct KeychainSecretStore: SecretStore {
    public let service: String

    public init(service: String = "xyz.elipseday.slatemail") {
        self.service = service
    }

    private func baseQuery(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }

    public func data(for key: String) throws -> Data? {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound: return nil
        default: throw KeychainError(status: status, operation: "read")
        }
    }

    public func set(_ data: Data, for key: String) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(baseQuery(key) as CFDictionary, attributes as CFDictionary)
        switch updateStatus {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            let addQuery = baseQuery(key).merging(attributes) { _, new in new }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError(status: addStatus, operation: "add") }
        default:
            throw KeychainError(status: updateStatus, operation: "update")
        }
    }

    public func delete(_ key: String) throws {
        let status = SecItemDelete(baseQuery(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status, operation: "delete")
        }
    }
}

/// In-memory store for tests and previews. Never used by the running app.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    public init() {}

    public func data(for key: String) throws -> Data? {
        lock.withLock { storage[key] }
    }

    public func set(_ data: Data, for key: String) throws {
        lock.withLock { storage[key] = data }
    }

    public func delete(_ key: String) throws {
        _ = lock.withLock { storage.removeValue(forKey: key) }
    }
}
