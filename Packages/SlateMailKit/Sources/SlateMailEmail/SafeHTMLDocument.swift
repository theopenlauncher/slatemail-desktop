import Foundation

/// Wraps an email's HTML body in a document whose Content Security Policy blocks everything except inline styles and
/// embedded (`data:`) images. Remote images, fonts, stylesheets, frames, scripts and form submissions are blocked unless
/// the user chooses to load remote images for that message.
///
/// This is one of two layers: the app also disables JavaScript and installs a WebKit content rule list that blocks
/// network loads, and refuses in-page navigation.
public enum SafeHTMLDocument {
    public static func contentSecurityPolicy(allowRemoteImages: Bool) -> String {
        let images = allowRemoteImages ? "data: cid: https: http:" : "data: cid:"
        return [
            "default-src 'none'",
            "style-src 'unsafe-inline'",
            "img-src \(images)",
            "font-src data:",
            "media-src 'none'",
            "frame-src 'none'",
            "form-action 'none'",
            "base-uri 'none'",
        ].joined(separator: "; ")
    }

    /// The full document to hand to the web view.
    ///
    /// The policy `<meta>` is the first element of `<head>`: a CSP in `<head>` applies to everything that follows, and
    /// policies the email itself declares (which the parser moves into `<body>`) are ignored by WebKit, so an email
    /// cannot loosen it. Emails are designed for light backgrounds, so the document opts out of dark mode.
    public static func make(html: String, allowRemoteImages: Bool) -> String {
        let policy = contentSecurityPolicy(allowRemoteImages: allowRemoteImages)
        return """
        <!DOCTYPE html>
        <html><head>
        <meta http-equiv="Content-Security-Policy" content="\(policy)">
        <meta charset="utf-8">
        <meta name="color-scheme" content="light only">
        <meta name="referrer" content="no-referrer">
        <style>
        html { background: #FFFFFF; color: #000000; }
        body { margin: 0; padding: 16px 24px; font: -apple-system-body; word-wrap: break-word; overflow-wrap: anywhere; }
        img { max-width: 100%; height: auto; }
        table { max-width: 100%; }
        pre { white-space: pre-wrap; }
        </style>
        </head><body>
        \(html)
        </body></html>
        """
    }

    /// Whether the HTML references remote resources a recipient would normally load (images, stylesheets, backgrounds).
    /// Used to tell the user that content was blocked and offer to load it.
    public static func referencesRemoteContent(_ html: String) -> Bool {
        // Plain links (`<a href>`) aren't loaded, so they don't count; stylesheets (`<link href>`) do.
        html.contains(/(?i)\b(src|background|poster|srcset)\s*=\s*["']?\s*(https?:)?\/\//)
            || html.contains(/(?i)<link\b[^>]*\bhref\s*=\s*["']?\s*(https?:)?\/\//)
            || html.contains(/(?i)url\(\s*["']?\s*(https?:)?\/\//)
    }
}
