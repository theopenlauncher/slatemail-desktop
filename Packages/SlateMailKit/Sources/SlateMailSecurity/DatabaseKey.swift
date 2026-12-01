import CryptoKit
import Foundation
import Security

/// A 256-bit key protecting all local SlateMail data.
///
/// The database uses it as a raw SQLCipher key. Attachment encryption derives a separate subkey from it with HKDF,
/// so the raw key is never used for two purposes.
public struct DatabaseKey: Sendable {
    public static let byteCount = 32

    public let rawValue: Data

    public init(rawValue: Data) throws {
        guard rawValue.count == Self.byteCount else { throw DatabaseKeyError.invalidLength(rawValue.count) }
        self.rawValue = rawValue
    }

    public static func generate() throws -> DatabaseKey {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        guard status == errSecSuccess else { throw DatabaseKeyError.randomGenerationFailed(status) }
        return try DatabaseKey(rawValue: Data(bytes))
    }

    /// SQLCipher raw-key syntax (`x'…'`): the key is used directly, without PBKDF2 derivation.
    public var sqlCipherPassphrase: String {
        "x'" + rawValue.map { String(format: "%02X", $0) }.joined() + "'"
    }

    /// Key for sealing attachment files, derived with HKDF-SHA256.
    public var attachmentKey: SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: rawValue),
            info: Data("SlateMail attachment encryption v1".utf8),
            outputByteCount: 32)
    }
}

public enum DatabaseKeyError: Error, Equatable, LocalizedError {
    case invalidLength(Int)
    case randomGenerationFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidLength(let length): "The stored encryption key is invalid (\(length) bytes)."
        case .randomGenerationFailed(let status): "Couldn't generate an encryption key (OSStatus \(status))."
        }
    }
}

/// Loads the database key from secret storage, creating it on first use.
public struct DatabaseKeyProvider: Sendable {
    public static let keychainKey = "database-key.v1"

    private let store: any SecretStore

    public init(store: any SecretStore) {
        self.store = store
    }

    /// Whether a key already exists. If a database file exists but the key doesn't, the data is unrecoverable.
    public func hasKey() throws -> Bool {
        try store.data(for: Self.keychainKey) != nil
    }

    public func existingOrNewKey() throws -> DatabaseKey {
        if let data = try store.data(for: Self.keychainKey) {
            return try DatabaseKey(rawValue: data)
        }
        let key = try DatabaseKey.generate()
        try store.set(key.rawValue, for: Self.keychainKey)
        return key
    }

    /// Permanently destroys the key. Any data encrypted with it becomes unreadable.
    public func destroyKey() throws {
        try store.delete(Self.keychainKey)
    }
}
