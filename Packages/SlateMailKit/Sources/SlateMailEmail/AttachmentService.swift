import CryptoKit
import Foundation
import SlateMailPersistence
import SlateMailSecurity

/// Downloads attachments only when the user opens them, keeps them sealed in the `EncryptedFileStore`, and hands out
/// short-lived decrypted copies that the caller deletes once the user is done with them.
public struct AttachmentService: Sendable {
    private let provider: any MailProvider
    private let mailStore: MailStore
    private let fileStore: EncryptedFileStore
    /// Parent of every decrypted copy. Each copy lives in its own random subfolder.
    public let temporaryRoot: URL
    private let now: @Sendable () -> Date

    public init(provider: any MailProvider, mailStore: MailStore, fileStore: EncryptedFileStore,
                temporaryRoot: URL = AttachmentService.defaultTemporaryRoot, now: @escaping @Sendable () -> Date = { Date() }) {
        self.provider = provider
        self.mailStore = mailStore
        self.fileStore = fileStore
        self.temporaryRoot = temporaryRoot
        self.now = now
    }

    public static var defaultTemporaryRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("SlateMail-OpenedAttachments", isDirectory: true)
    }

    /// The encrypted-store identifier for an attachment: a hash, so it's filesystem-safe and reveals nothing.
    public static func storageIdentifier(for attachmentID: String) -> String {
        SHA256.hash(data: Data(attachmentID.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Returns a decrypted copy of the attachment, downloading and sealing it first if needed.
    /// The caller must pass the URL to `discardTemporaryCopy(_:)` when the user is done with it.
    public func openTemporaryCopy(attachmentID: String) async throws -> URL {
        guard let attachment = try mailStore.attachment(id: attachmentID) else { throw AttachmentError.notFound }
        let identifier = Self.storageIdentifier(for: attachment.id)

        let data: Data
        if attachment.downloadedAt != nil, fileStore.exists(identifier: identifier) {
            data = try fileStore.read(identifier: identifier)
        } else {
            guard let message = try mailStore.message(id: attachment.messageId) else { throw AttachmentError.notFound }
            data = try await provider.fetchAttachment(messageID: message.providerMessageID,
                                                      attachmentID: attachment.providerAttachmentID)
            try fileStore.write(data, identifier: identifier)
            try mailStore.markAttachmentDownloaded(id: attachment.id, at: now())
        }

        let folder = temporaryRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(Self.safeFilename(attachment.filename))
        // Owner-only permissions; the folder is inside the app's sandbox container anyway.
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    /// Deletes a decrypted copy (and its random folder).
    public func discardTemporaryCopy(_ url: URL) throws {
        let folder = url.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().standardizedFileURL == temporaryRoot.standardizedFileURL else {
            throw AttachmentError.notATemporaryCopy
        }
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    /// Deletes every decrypted copy, e.g. at launch in case the app quit while one was open.
    public static func purgeTemporaryCopies(root: URL = defaultTemporaryRoot) throws {
        if FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
    }

    /// A filename that can't escape its folder or hide as a dotfile.
    public static func safeFilename(_ name: String) -> String {
        var cleaned = name.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.isEmpty { cleaned = "attachment" }
        return String(cleaned.prefix(200))
    }
}

public enum AttachmentError: Error, Equatable, LocalizedError {
    case notFound
    case notATemporaryCopy

    public var errorDescription: String? {
        switch self {
        case .notFound: "This attachment is no longer available on this Mac. Get new mail and try again."
        case .notATemporaryCopy: "That file isn't a temporary attachment copy."
        }
    }
}
