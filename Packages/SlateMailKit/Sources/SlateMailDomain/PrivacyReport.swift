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

    public init(account: ConnectedAccount?, aiProvider: SelectedAIProvider?, storesEmailLocally: Bool,
                cloudFallback: CloudFallbackPolicy = .never) {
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
                title: "AI is off",
                detail: "No AI provider is selected, so no email content is sent to any AI model, local or cloud.",
                status: .good))
        case let provider? where provider.kind.locality == .onDevice:
            let route = provider.endpoint.map { " through its local server at \($0)" } ?? ", inside SlateMail"
            statements.append(.init(
                id: "ai",
                title: "AI runs on this Mac",
                detail: "When you use AI features, \(provider.kind.displayName) (\(provider.modelID)) processes the email content "
                    + "they need on this Mac\(route). SlateMail only allows on-device providers to use addresses on this Mac.",
                status: .good))
        case let provider?:
            let zdr = provider.requiresZeroDataRetention ? " and only zero-data-retention endpoints" : ""
            statements.append(.init(
                id: "ai",
                title: "Cloud AI selected",
                detail: "When you use AI features, the email content they need is sent to \(provider.kind.displayName), which passes it "
                    + "to the company running \(provider.modelID). SlateMail asks \(provider.kind.displayName) to use only providers "
                    + "that don't collect your data\(zdr). Retention policies differ between providers; see Settings → AI.",
                status: .attention))
        }

        if aiProvider?.kind.locality != .cloud {
            switch cloudFallback {
            case .never:
                statements.append(.init(
                    id: "cloudFallback",
                    title: "Cloud AI is never used automatically",
                    detail: "If AI on this Mac fails, SlateMail shows the error. It doesn't switch to a cloud provider or another model.",
                    status: .good))
            case .askEachTime:
                statements.append(.init(
                    id: "cloudFallback",
                    title: "Cloud AI may be offered when local AI fails",
                    detail: "If AI on this Mac fails and a cloud provider is set up, SlateMail can offer to send that one request "
                        + "to the cloud. It shows what would be sent and does nothing without your approval.",
                    status: .neutral))
            }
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
