import Foundation
import ServiceManagement

public enum LaunchAtLoginState: Equatable, Sendable {
    case enabled
    case requiresApproval
    case disabled
}

@MainActor
public enum LaunchAtLoginManager {
    public nonisolated static var status: LaunchAtLoginState {
        switch SMAppService.mainApp.status {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered, .notFound:
            return .disabled
        @unknown default:
            return .disabled
        }
    }

    public static var isEnabled: Bool {
        status == .enabled
    }

    @discardableResult
    public static func setEnabled(_ enabled: Bool) -> Result<LaunchAtLoginState, Error> {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return .success(status)
        } catch {
            return .failure(error)
        }
    }

    public static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
