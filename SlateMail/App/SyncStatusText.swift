import SwiftUI
import SlateMailDesignSystem
import SlateMailEmail

/// User-facing wording for sync status, shared by the sidebar footer and Settings → Accounts.
enum SyncStatusText {
    static func short(_ status: MailAccountController.SyncStatus) -> String {
        switch status {
        case .idle: "Waiting to sync"
        case .syncing(let progress?): "Syncing \(progress.completed) of \(progress.total)…"
        case .syncing(nil): "Syncing…"
        case .upToDate(let date): "Updated \(date.formatted(date: .omitted, time: .shortened))"
        case .offline: "Offline"
        case .failed: "Sync failed"
        case .needsReauthentication: "Sign-in expired"
        }
    }

    static func detail(_ status: MailAccountController.SyncStatus) -> String {
        switch status {
        case .offline(let date?), .failed(_, let date?):
            "\(short(status)) · last updated \(date.formatted(date: .abbreviated, time: .shortened))"
        case .failed(let message, nil):
            message
        default:
            short(status)
        }
    }

    static func symbol(_ status: MailAccountController.SyncStatus) -> String {
        switch status {
        case .idle, .syncing: "arrow.triangle.2.circlepath"
        case .upToDate: "checkmark.circle"
        case .offline: "wifi.slash"
        case .failed, .needsReauthentication: "exclamationmark.triangle"
        }
    }

    static func tint(_ status: MailAccountController.SyncStatus) -> Color {
        switch status {
        case .idle, .syncing: SlateColor.textSecondary
        case .upToDate: SlateColor.success
        case .offline: SlateColor.warning
        case .failed, .needsReauthentication: SlateColor.danger
        }
    }
}
