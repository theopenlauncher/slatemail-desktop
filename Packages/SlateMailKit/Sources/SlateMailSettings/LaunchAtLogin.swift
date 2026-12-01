import Foundation
import Observation
import OSLog
#if os(macOS)
import ServiceManagement
#endif

/// The system's view of whether SlateMail opens at login.
public enum LaunchAtLoginStatus: Equatable, Sendable {
    case enabled
    case disabled
    /// Registered, but the user must approve it in System Settings → General → Login Items.
    case requiresApproval
    case unavailable
}

/// Abstraction over the system login-item API so the UI can be tested.
@MainActor
public protocol LaunchAtLoginControlling: AnyObject {
    var status: LaunchAtLoginStatus { get }
    func setEnabled(_ enabled: Bool) throws
    func openSystemLoginItemsSettings()
}

#if os(macOS)
/// `SMAppService.mainApp`-backed implementation. The system is the source of truth, not stored state.
@MainActor
public final class SystemLaunchAtLogin: LaunchAtLoginControlling {
    private let logger = Logger(subsystem: "xyz.elipseday.slatemail", category: "LaunchAtLogin")

    public init() {}

    public var status: LaunchAtLoginStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .notRegistered: .disabled
        case .requiresApproval: .requiresApproval
        case .notFound: .unavailable
        @unknown default: .unavailable
        }
    }

    public func setEnabled(_ enabled: Bool) throws {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            logger.error("Launch at login change failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    public func openSystemLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
#endif

/// Observable façade used by Settings: reflects the live status and the last error.
@MainActor
@Observable
public final class LaunchAtLoginModel {
    public private(set) var status: LaunchAtLoginStatus
    public private(set) var lastErrorMessage: String?

    @ObservationIgnored private let controller: any LaunchAtLoginControlling

    public init(controller: any LaunchAtLoginControlling) {
        self.controller = controller
        self.status = controller.status
    }

    public var isEnabled: Bool {
        status == .enabled || status == .requiresApproval
    }

    public func setEnabled(_ enabled: Bool) {
        do {
            try controller.setEnabled(enabled)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        refresh()
    }

    public func refresh() {
        status = controller.status
    }

    public func openSystemSettings() {
        controller.openSystemLoginItemsSettings()
    }
}
