import Foundation
import Observation
import SlateMailDomain
import SlateMailEmail
import SlateMailPersistence

/// Loads one mailbox (or search results) from the local store, and pages older mail in from the provider.
@MainActor
@Observable
final class MailboxModel {
    enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    let kind: MailboxKind
    private(set) var messages: [MessageSummary] = []
    private(set) var state: LoadState = .loading
    var searchText = ""
    private(set) var isSearching = false
    private(set) var isLoadingOlder = false
    private(set) var reachedEnd = false
    private(set) var olderError: String?

    init(kind: MailboxKind) {
        self.kind = kind
    }

    var trimmedQuery: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    func reload(using mail: MailAccountController) {
        guard let store = mail.mailStoreForReading else {
            messages = []
            state = .failed("Local storage is unavailable.")
            return
        }
        do {
            if trimmedQuery.isEmpty {
                isSearching = false
                messages = try store.messageSummaries(inAnyOf: mail.localFolderIDs(for: kind))
            } else {
                isSearching = true
                // Searches every message stored on this Mac, not just this mailbox.
                messages = try store.search(trimmedQuery, limit: 200)
            }
            state = .loaded
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func loadOlder(using mail: MailAccountController) async {
        guard !isLoadingOlder else { return }
        isLoadingOlder = true
        olderError = nil
        defer { isLoadingOlder = false }
        do {
            let result = try await mail.fetchOlder(in: kind)
            reachedEnd = result.reachedEnd
            reload(using: mail)
        } catch {
            olderError = error.localizedDescription
        }
    }
}
