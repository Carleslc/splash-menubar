import Foundation
import ServiceManagement
import SwiftUI

/// Opening at login, as a login item of this app (System Settings → General → Login Items).
@MainActor
final class LoginItem: ObservableObject {
    @Published private(set) var enabled = SMAppService.mainApp.status == .enabled
    @Published private(set) var error: String?

    func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        enabled = SMAppService.mainApp.status == .enabled
    }

    /// `SplashMenuBar --login-item on|off|status`, run from the app bundle's executable.
    static func command(_ argument: String) -> Int32 {
        do {
            switch argument {
            case "on": try SMAppService.mainApp.register()
            case "off": try SMAppService.mainApp.unregister()
            default: break
            }
        } catch {
            print("Error: \(error.localizedDescription)")
            return 1
        }
        let names: [SMAppService.Status: String] = [.enabled: "enabled", .notRegistered: "not registered",
                                                    .requiresApproval: "requires approval", .notFound: "not found"]
        print("Login item: \(names[SMAppService.mainApp.status] ?? "unknown")")
        return 0
    }
}
