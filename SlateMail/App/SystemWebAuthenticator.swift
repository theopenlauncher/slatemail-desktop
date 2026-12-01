import AppKit
import AuthenticationServices
import SlateMailGmail

/// Presents Google sign-in with `ASWebAuthenticationSession`: the system's browser sheet, not an embedded web view,
/// so SlateMail never sees the password. The session intercepts the reversed-client-ID redirect scheme itself, so no
/// URL scheme needs registering in Info.plist.
struct SystemWebAuthenticator: WebAuthenticator {
    nonisolated func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        try await Self.present(url: url, callbackScheme: callbackScheme)
    }

    @MainActor
    private static func present(url: URL, callbackScheme: String) async throws -> URL {
        let anchor = PresentationAnchor()
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callbackURL, error in
                if let callbackURL {
                    continuation.resume(returning: callbackURL)
                } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    continuation.resume(throwing: GoogleAuthError.cancelled)
                } else {
                    continuation.resume(throwing: GoogleAuthError.authorizationFailed(error?.localizedDescription ?? "no response"))
                }
                _ = anchor  // Keep the anchor alive for the session's lifetime.
            }
            session.presentationContextProvider = anchor
            if !session.start() {
                continuation.resume(throwing: GoogleAuthError.authorizationFailed("the sign-in window couldn't be opened"))
            }
        }
    }

    private final class PresentationAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
        }
    }
}
