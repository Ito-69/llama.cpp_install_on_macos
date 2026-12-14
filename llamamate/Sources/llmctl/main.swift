import AppKit
import Foundation

// MARK: - App Delegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        ensureSupportDir()
        KeychainStore.migrateHFTokenFromDefaultsIfNeeded()
        copyBundledScript()
        migrateStartScriptIfOutdated()
        if isInstalled() {
            ConfigManager.shared.writeLocalConfigTemplateIfMissing()
            ConfigManager.shared.refreshModelCapabilities()
            ModelRequirements.checkActiveModel()
        }
        // brew upgrade deletes the LaunchAgent plist; put it back (file only —
        // the server is not started here).
        ServerManager.shared.ensureLaunchAgentPlist()
        _ = MenuBarController.shared
    }
}

// MARK: - Entry Point

let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
_ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
