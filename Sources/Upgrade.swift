import Foundation
import ServiceManagement

/// Mieze used to be called "Screen Pet". Brings settings, notes and German progress across from it, once.
enum Upgrade {
    static func fromScreenPet() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "upgradedFromScreenPet") else { return }
        defaults.set(true, forKey: "upgradedFromScreenPet")
        guard let old = defaults.persistentDomain(forName: "local.screen-pet"), !old.isEmpty else { return }
        for (key, value) in old where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
        // It started at login before (through a launch agent), so keep doing that, the standard way.
        let agent = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/local.screen-pet.plist")
        if FileManager.default.fileExists(atPath: agent.path) {
            try? SMAppService.mainApp.register()
        }
    }
}
