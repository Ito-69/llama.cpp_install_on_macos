import Foundation
import ServiceManagement

final class LaunchAtLoginManager {
    static let shared = LaunchAtLoginManager()

    private let service = SMAppService.mainApp

    var isEnabled: Bool { service.status == .enabled }

    var isInApplicationsFolder: Bool {
        Bundle.main.bundlePath.hasPrefix("/Applications/")
    }

    @discardableResult
    func setEnabled(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                if !isInApplicationsFolder { return false }
                try service.register()
            } else {
                try service.unregister()
            }
            return true
        } catch {
            return false
        }
    }
}
