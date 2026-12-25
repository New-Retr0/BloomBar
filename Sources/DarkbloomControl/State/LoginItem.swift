import Foundation
import ServiceManagement

/// BloomBar's own "open at login" registration. Registering once isn't enough: macOS drops the entry when the signed app changes
/// (every install re-signs it) or when the bundle moves, and the menu-bar app then silently stops coming back after a restart.
/// So the choice is kept in Preferences and re-applied on every launch.
@MainActor
enum LoginItem {
    enum State: Equatable {
        case on
        case off
        /// Registered, but macOS is waiting for the user to allow it in System Settings → General → Login Items.
        case needsApproval
        /// Not running from an .app bundle (a debug build), so there is nothing to register.
        case unavailable
    }

    static var isBundled: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    /// A hand-installed KeepAlive LaunchAgent already opens the app at login; a second login item would only fight it for the single-instance lock.
    static var agentInstalled: Bool {
        FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Library/LaunchAgents/io.darkbloom.control.plist")
    }

    static var state: State {
        guard isBundled else { return .unavailable }
        switch SMAppService.mainApp.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        default: return .off
        }
    }

    /// Makes the system match `wanted`. Returns the error text if macOS refused.
    @discardableResult
    static func apply(_ wanted: Bool) -> String? {
        guard isBundled, !agentInstalled else { return nil }
        let service = SMAppService.mainApp
        do {
            if wanted {
                if service.status != .enabled { try service.register() }
            } else if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
