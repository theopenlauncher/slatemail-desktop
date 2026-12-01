import CryptoKit
import Foundation
import Testing
@testable import SlateMailSecurity

@Suite("DatabaseKey")
struct DatabaseKeyTests {
    @Test func generatesDistinct256BitKeys() throws {
        let a = try DatabaseKey.generate()
        let b = try DatabaseKey.generate()
        #expect(a.rawValue.count == 32)
        #expect(a.rawValue != b.rawValue)
    }

    @Test func rejectsWrongLength() {
        #expect(throws: DatabaseKeyError.invalidLength(16)) { try DatabaseKey(rawValue: Data(count: 16)) }
    }

    @Test func formatsSQLCipherRawKey() throws {
        let key = try DatabaseKey(rawValue: Data(repeating: 0xAB, count: 32))
        #expect(key.sqlCipherPassphrase == "x'" + String(repeating: "AB", count: 32) + "'")
    }

    @Test func attachmentKeyIsDerivedNotRaw() throws {
        let key = try DatabaseKey.generate()
        let derived = key.attachmentKey.withUnsafeBytes { Data($0) }
        #expect(derived.count == 32)
        #expect(derived != key.rawValue)
    }

    @Test func providerCreatesOnceThenReuses() throws {
        let store = InMemorySecretStore()
        let provider = DatabaseKeyProvider(store: store)
        #expect(try !provider.hasKey())
        let first = try provider.existingOrNewKey()
        let second = try provider.existingOrNewKey()
        #expect(first.rawValue == second.rawValue)
        try provider.destroyKey()
        #expect(try !provider.hasKey())
    }
}

@Suite("KeychainSecretStore")
struct KeychainTests {
    /// Exercises the real Keychain with a test-only service name, then cleans up.
    @Test func roundTripsAndDeletes() throws {
        let store = KeychainSecretStore(service: "xyz.elipseday.slatemail.tests.\(UUID().uuidString)")
        let key = "item"
        #expect(try store.data(for: key) == nil)
        try store.set(Data("one".utf8), for: key)
        #expect(try store.data(for: key) == Data("one".utf8))
        try store.set(Data("two".utf8), for: key)
        #expect(try store.data(for: key) == Data("two".utf8))
        try store.delete(key)
        #expect(try store.data(for: key) == nil)
        try store.delete(key)  // Deleting a missing item is not an error.
    }
}

@Suite("EncryptedFileStore")
struct EncryptedFileStoreTests {
    private func makeStore(key: SymmetricKey = SymmetricKey(size: .bits256)) -> EncryptedFileStore {
        EncryptedFileStore(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("slatemail-tests-\(UUID().uuidString)"),
            key: key)
    }

    @Test func roundTripsAndStoresCiphertext() throws {
        let store = makeStore()
        defer { try? store.deleteAll() }  // Best-effort cleanup of a temp directory.
        let plaintext = Data("Quarterly report attached".utf8)
        try store.write(plaintext, identifier: "att-1")
        let onDisk = try Data(contentsOf: store.url(for: "att-1"))
        #expect(onDisk.range(of: plaintext) == nil)
        #expect(try store.read(identifier: "att-1") == plaintext)
    }

    @Test func detectsTampering() throws {
        let store = makeStore()
        defer { try? store.deleteAll() }
        try store.write(Data("hello".utf8), identifier: "x")
        let url = try store.url(for: "x")
        var bytes = try Data(contentsOf: url)
        bytes[bytes.count - 1] ^= 0xFF
        try bytes.write(to: url)
        #expect(throws: EncryptedFileStoreError.authenticationFailed) { try store.read(identifier: "x") }
    }

    @Test func wrongKeyCannotRead() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("slatemail-tests-\(UUID().uuidString)")
        let writer = EncryptedFileStore(directory: directory, key: SymmetricKey(size: .bits256))
        defer { try? writer.deleteAll() }
        try writer.write(Data("secret".utf8), identifier: "x")
        let reader = EncryptedFileStore(directory: directory, key: SymmetricKey(size: .bits256))
        #expect(throws: EncryptedFileStoreError.authenticationFailed) { try reader.read(identifier: "x") }
    }

    @Test func rejectsPathTraversal() {
        let store = makeStore()
        #expect(throws: EncryptedFileStoreError.invalidIdentifier) { try store.url(for: "../etc/passwd") }
        #expect(throws: EncryptedFileStoreError.invalidIdentifier) { try store.url(for: "") }
    }
}
