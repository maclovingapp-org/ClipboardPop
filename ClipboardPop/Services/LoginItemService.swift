import Observation
import ServiceManagement

/// Launch at login via `SMAppService.mainApp`, always reflecting the system's reported status.
@Observable
final class LoginItemService {
    enum Status: Equatable {
        case enabled
        case disabled
        case requiresApproval
        case unavailable
    }

    private(set) var status: Status = .disabled
    private(set) var lastError: String?

    func refresh() {
        status = switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .notRegistered: .disabled
        case .requiresApproval: .requiresApproval
        case .notFound: .unavailable
        @unknown default: .unavailable
        }
    }

    /// User-initiated only.
    func setEnabled(_ enabled: Bool) {
        lastError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            lastError = enabled
                ? "macOS didn't allow ClipboardPop to open at login. You can approve it in System Settings › General › Login Items."
                : "macOS couldn't remove the login item. You can turn it off in System Settings › General › Login Items."
            Log.app.error("Login item change failed: \(error.localizedDescription, privacy: .public)")
        }
        refresh()
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
