import CryptoKit
import Foundation

/// Stores files (downloaded attachments) sealed with AES-GCM. Tampered files fail to open.
public struct EncryptedFileStore: Sendable {
    public let directory: URL
    private let key: SymmetricKey

    public init(directory: URL, key: SymmetricKey) {
        self.directory = directory
        self.key = key
    }

    public func url(for identifier: String) throws -> URL {
        // Identifiers are app-generated; reject anything that could escape the directory.
        guard !identifier.isEmpty,
              identifier.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            throw EncryptedFileStoreError.invalidIdentifier
        }
        return directory.appendingPathComponent(identifier).appendingPathExtension("sealed")
    }

    public func write(_ data: Data, identifier: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sealed = try AES.GCM.seal(data, using: key)
        guard let combined = sealed.combined else { throw EncryptedFileStoreError.sealingFailed }
        try combined.write(to: url(for: identifier), options: [.atomic])
    }

    public func read(identifier: String) throws -> Data {
        let combined = try Data(contentsOf: url(for: identifier))
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: combined), using: key)
        } catch {
            throw EncryptedFileStoreError.authenticationFailed
        }
    }

    public func exists(identifier: String) -> Bool {
        guard let url = try? url(for: identifier) else { return false }  // Invalid identifiers never exist.
        return FileManager.default.fileExists(atPath: url.path)
    }

    public func delete(identifier: String) throws {
        let url = try url(for: identifier)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    public func deleteAll() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }
}

public enum EncryptedFileStoreError: Error, Equatable, LocalizedError {
    case invalidIdentifier
    case sealingFailed
    case authenticationFailed

    public var errorDescription: String? {
        switch self {
        case .invalidIdentifier: "Invalid file identifier."
        case .sealingFailed: "The file couldn't be encrypted."
        case .authenticationFailed: "The stored file is damaged or was encrypted with a different key."
        }
    }
}
