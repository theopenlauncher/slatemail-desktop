import AppKit
import OSLog
import SlateMailGmail

/// Opens Google sign-in in the user's default browser and waits for Google to redirect back to SlateMail through the
/// reversed-client-ID URL scheme registered in Info.plist (`Config/SlateMail-Info.plist`).
///
/// The browser, not SlateMail, handles the password and any passkeys or saved sign-ins. The redirect carries only a
/// one-time authorization code, which is useless without the PKCE verifier held in memory here, and its `state` is checked.
struct BrowserWebAuthenticator: WebAuthenticator {
    let router: OAuthRedirectRouter

    nonisolated func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        try await router.awaitRedirect(opening: url, scheme: callbackScheme)
    }
}

/// Receives `com.googleusercontent.apps.…:` URLs from macOS and hands them to the sign-in that is waiting for one.
@MainActor
final class OAuthRedirectRouter {
    /// One router per app: macOS delivers URL events to the app as a whole (see `AppDelegate`).
    static let shared = OAuthRedirectRouter()

    private var pending: (id: UUID, scheme: String, continuation: CheckedContinuation<URL, any Error>)?
    private let logger = Logger(subsystem: "xyz.elipseday.slatemail", category: "OAuthRedirect")

    /// Opens `url` in the default browser and suspends until the matching redirect arrives or the task is cancelled.
    nonisolated func awaitRedirect(opening url: URL, scheme: String) async throws -> URL {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Task { @MainActor in self.begin(id: id, url: url, scheme: scheme, continuation: continuation) }
            }
        } onCancel: {
            Task { @MainActor in self.finish(id: id, with: .failure(GoogleAuthError.cancelled)) }
        }
    }

    private func begin(id: UUID, url: URL, scheme: String, continuation: CheckedContinuation<URL, any Error>) {
        // A newer sign-in supersedes an abandoned one.
        if let previous = pending {
            pending = nil
            previous.continuation.resume(throwing: GoogleAuthError.cancelled)
        }
        guard Self.isRegistered(scheme: scheme) else {
            continuation.resume(throwing: GoogleAuthError.authorizationFailed(
                "this build can't receive Google's redirect. Set GOOGLE_OAUTH_REVERSED_CLIENT_ID in Config/Secrets.xcconfig to \(scheme), then rebuild"))
            return
        }
        pending = (id, scheme, continuation)
        guard NSWorkspace.shared.open(url) else {
            finish(id: id, with: .failure(GoogleAuthError.authorizationFailed("your default browser couldn't be opened")))
            return
        }
    }

    private func finish(id: UUID, with result: Result<URL, any Error>) {
        guard let pending, pending.id == id else { return }
        self.pending = nil
        pending.continuation.resume(with: result)
    }

    /// Called for every URL macOS opens with SlateMail. Returns whether it was a sign-in redirect.
    @discardableResult
    func handle(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme.hasPrefix("com.googleusercontent.apps.") else { return false }
        guard let pending, pending.scheme.lowercased() == scheme else {
            logger.notice("Ignored a Google sign-in redirect with no sign-in in progress.")
            return true
        }
        finish(id: pending.id, with: .success(url))
        NSApp.activate()  // Bring SlateMail back in front of the browser.
        return true
    }

    private static func isRegistered(scheme: String) -> Bool {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        return types.contains { type in
            (type["CFBundleURLSchemes"] as? [String] ?? []).contains { $0.caseInsensitiveCompare(scheme) == .orderedSame }
        }
    }
}

/// Installs SlateMail's handler for URLs opened by other apps (the browser's sign-in redirect).
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Installed after SwiftUI's own setup so this handler is the one that receives kAEGetURL.
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleGetURL(_:replyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, replyEvent: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: string) else { return }
        OAuthRedirectRouter.shared.handle(url)
    }
}
