import Foundation
import GRDB
import OSLog
import SlateMailSecurity

/// The encrypted SlateMail database (SQLCipher) and its on-disk location.
///
/// All email, the full-text index and AI-derived data live here, encrypted with a key held in the Keychain.
public final class AppDatabase: Sendable {
    public let writer: any DatabaseWriter
    public let location: Location

    /// Where SlateMail keeps local data.
    public struct Location: Sendable {
        public let directory: URL

        public init(directory: URL) {
            self.directory = directory
        }

        public var databaseURL: URL { directory.appendingPathComponent("slatemail.sqlite") }
        public var attachmentsDirectory: URL { directory.appendingPathComponent("Attachments", isDirectory: true) }

        /// `~/Library/Application Support/SlateMail` (inside the app's sandbox container).
        public static func applicationSupport() throws -> Location {
            let base = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            return Location(directory: base.appendingPathComponent("SlateMail", isDirectory: true))
        }

        var databaseExists: Bool { FileManager.default.fileExists(atPath: databaseURL.path) }
    }

    private static let logger = Logger(subsystem: "xyz.elipseday.slatemail", category: "Database")

    /// Opens (creating if needed) the encrypted database and applies pending migrations.
    public static func open(at location: Location, keyProvider: DatabaseKeyProvider) throws(AppDatabaseError) -> AppDatabase {
        let key: DatabaseKey
        do {
            if location.databaseExists, try !keyProvider.hasKey() {
                throw AppDatabaseError.keyMissingForExistingDatabase
            }
            key = try keyProvider.existingOrNewKey()
        } catch let error as AppDatabaseError {
            throw error
        } catch {
            throw .keychain(error.localizedDescription)
        }

        do {
            try prepareDirectory(location.directory)
        } catch {
            throw .fileSystem(error.localizedDescription)
        }

        var configuration = Configuration()
        let passphrase = key.sqlCipherPassphrase
        configuration.prepareDatabase { db in
            try db.usePassphrase(passphrase)
            // Overwrite deleted content with zeros so removed mail doesn't linger in free pages.
            try db.execute(sql: "PRAGMA secure_delete = ON")
        }
        #if DEBUG
        configuration.publicStatementArguments = false  // Never log statement arguments (email content).
        #endif

        let pool: DatabasePool
        do {
            pool = try DatabasePool(path: location.databaseURL.path, configuration: configuration)
            // Fails with SQLITE_NOTADB if the key doesn't match.
            _ = try pool.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM sqlite_master") }
        } catch let error as DatabaseError where error.resultCode == .SQLITE_NOTADB {
            throw .cannotDecrypt
        } catch {
            throw .openFailed(String(describing: error))
        }

        do {
            try Schema.migrator().migrate(pool)
        } catch {
            throw .migrationFailed(String(describing: error))
        }

        logger.info("Encrypted database opened.")
        return AppDatabase(writer: pool, location: location)
    }

    /// An unencrypted in-memory database with the full schema, for tests and previews.
    public static func inMemory() throws -> AppDatabase {
        let queue = try DatabaseQueue()
        try Schema.migrator().migrate(queue)
        return AppDatabase(writer: queue, location: Location(directory: FileManager.default.temporaryDirectory))
    }

    private init(writer: any DatabaseWriter, location: Location) {
        self.writer = writer
        self.location = location
    }

    private static func prepareDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // The database is a re-downloadable cache plus derived data, encrypted with a key that never leaves this Mac.
        // Keep it out of Time Machine so backups don't accumulate copies of email.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = directory
        try url.setResourceValues(values)
    }
}

public enum AppDatabaseError: Error, Equatable, LocalizedError {
    /// A database file exists but its key is gone from the Keychain. The data cannot be recovered.
    case keyMissingForExistingDatabase
    /// The key in the Keychain doesn't decrypt the database.
    case cannotDecrypt
    case keychain(String)
    case fileSystem(String)
    case openFailed(String)
    case migrationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .keyMissingForExistingDatabase:
            "SlateMail's encryption key is missing from your Keychain, so the existing local data can't be read."
        case .cannotDecrypt:
            "SlateMail's local data couldn't be decrypted with the key in your Keychain."
        case .keychain(let detail):
            "SlateMail couldn't access its encryption key. \(detail)"
        case .fileSystem(let detail):
            "SlateMail couldn't create its data folder. \(detail)"
        case .openFailed:
            "SlateMail couldn't open its local database."
        case .migrationFailed:
            "SlateMail couldn't update its local database to the current version."
        }
    }

    /// Whether erasing local data (and re-syncing) is the only way forward.
    public var isUnrecoverable: Bool {
        self == .keyMissingForExistingDatabase || self == .cannotDecrypt
    }
}
