import Foundation

/// A factual description of what SlateMail is doing with the user's data right now.
///
/// Built only from real application state, so the Privacy screen can never overstate a guarantee.
public struct PrivacyReport: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case good
        case attention
        case neutral
    }

    public struct Statement: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let detail: String
        public let status: Status

        public init(id: String, title: String, detail: String, status: Status) {
            self.id = id
            self.title = title
            self.detail = detail
            self.status = status
        }
    }

    public let account: ConnectedAccount?
    public let aiProvider: SelectedAIProvider?
    public let statements: [Statement]

    public init(account: ConnectedAccount?, aiProvider: SelectedAIProvider?, storesEmailLocally: Bool) {
        self.account = account
        self.aiProvider = aiProvider

        var statements: [Statement] = []

        if let account {
            statements.append(.init(
                id: "account",
                title: "Connected to \(account.provider.displayName)",
                detail: "SlateMail signs in to and syncs with \(account.emailAddress) directly. "
                    + "\(account.provider.displayName) still processes authentication and sync requests, as it does for any mail app.",
                status: .neutral))
        } else {
            statements.append(.init(
                id: "account",
                title: "No email account connected",
                detail: "SlateMail is not communicating with any email provider.",
                status: .neutral))
        }

        switch aiProvider {
        case nil:
            statements.append(.init(
                id: "ai",
                title: "No AI provider configured",
                detail: "No email content is sent to any AI model, local or cloud.",
                status: .good))
        case let provider? where provider.kind.locality == .onDevice:
            statements.append(.init(
                id: "ai",
                title: "AI runs on this Mac",
                detail: "\(provider.kind.displayName) (\(provider.modelID)) processes email content locally. "
                    + "SlateMail does not send email content to a cloud AI provider.",
                status: .good))
        case let provider?:
            statements.append(.init(
                id: "ai",
                title: "Cloud AI enabled",
                detail: "Selected email content is sent to \(provider.kind.displayName) (\(provider.modelID)) for processing. "
                    + "Retention and training policies depend on the model's upstream provider.",
                status: .attention))
        }

        statements.append(.init(
            id: "storage",
            title: storesEmailLocally ? "Email stored on this Mac" : "No email stored",
            detail: storesEmailLocally
                ? "Cached email and AI results are stored in an encrypted database on this Mac."
                : "SlateMail has not downloaded or stored any email.",
            status: .neutral))

        statements.append(.init(
            id: "telemetry",
            title: "No analytics or telemetry",
            detail: "SlateMail contains no analytics, tracking or telemetry code and has no SlateMail server.",
            status: .good))

        self.statements = statements
    }
}
