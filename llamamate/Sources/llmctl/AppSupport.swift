import AppKit
import Foundation

let APP_SUPPORT_DIR = NSHomeDirectory() + "/Library/Application Support/LlamaMate"
let INSTALL_SCRIPT_PATH = APP_SUPPORT_DIR + "/install-llama.sh"
let START_SCRIPT_RESOURCE = APP_SUPPORT_DIR + "/llama-server-start.sh"
let CONFIG_PATH = "\(NSHomeDirectory())/.config/llama/server.conf"

@discardableResult
func ensureSupportDir() -> Bool {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    if fm.fileExists(atPath: APP_SUPPORT_DIR, isDirectory: &isDir), isDir.boolValue {
        return true
    }
    do {
        try fm.createDirectory(atPath: APP_SUPPORT_DIR, withIntermediateDirectories: true)
        return true
    } catch {
        return false
    }
}

@discardableResult
func copyBundledScript() -> Bool {
    guard let resPath = Bundle.main.resourcePath else { return false }
    let fm = FileManager.default

    // install-llama.sh (required)
    let bundledInstaller = resPath + "/install-llama.sh"
    guard fm.fileExists(atPath: bundledInstaller) else { return false }

    // Copy the canonical start script next to install-llama.sh so that the
    // installer's write_start_script() can reuse it instead of its embedded
    // fallback — keeping a single source of truth.
    let bundledStart = resPath + "/llama-server-start.sh"
    if fm.fileExists(atPath: bundledStart) {
        try? fm.removeItem(atPath: START_SCRIPT_RESOURCE)
        if (try? fm.copyItem(atPath: bundledStart, toPath: START_SCRIPT_RESOURCE)) != nil {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: START_SCRIPT_RESOURCE)
        }
    }

    try? fm.removeItem(atPath: INSTALL_SCRIPT_PATH)
    do {
        try fm.copyItem(atPath: bundledInstaller, toPath: INSTALL_SCRIPT_PATH)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: INSTALL_SCRIPT_PATH)
        return true
    } catch {
        return false
    }
}

func isInstalled() -> Bool {
    FileManager.default.fileExists(atPath: CONFIG_PATH)
}

let INSTALLED_START_SCRIPT = NSHomeDirectory() + "/.local/bin/llama-server-start.sh"

/// After an app update, an existing install still has the old
/// ~/.local/bin/llama-server-start.sh until the user next presses Apply.
/// If an installed start script exists and differs from the bundled canonical
/// one, refresh it in place. The new script only takes effect on the next
/// server start — we deliberately do not restart a running server here. If no
/// start script exists (llama.cpp not installed), we do nothing.
func migrateStartScriptIfOutdated() {
    let fm = FileManager.default
    guard fm.fileExists(atPath: INSTALLED_START_SCRIPT) else { return }
    guard let resPath = Bundle.main.resourcePath else { return }
    let bundled = resPath + "/llama-server-start.sh"
    guard let bundledData = fm.contents(atPath: bundled),
          let installedData = fm.contents(atPath: INSTALLED_START_SCRIPT) else { return }
    if bundledData != installedData,
       let backup = (try? ConfigManager.shared.writeStartScript()) ?? nil {
        notifyStartScriptBackup(backup)
    }
}

/// Tells the user that their hand-edited start script was replaced and where
/// the copy is, and how to keep custom flags across updates.
func notifyStartScriptBackup(_ path: String) {
    DispatchQueue.main.async {
        let alert = NSAlert()
        alert.messageText = "Your edited start script was saved"
        alert.informativeText = "LlamaMate updated ~/.local/bin/llama-server-start.sh. Your edited copy was saved as:\n\n\(path)\n\nTo keep custom llama-server flags across updates, put them in ~/.config/llama/server.local.conf, for example:\n\nEXTRA_ARGS=\"-np 1\"\n\nLlamaMate never overwrites that file."
        alert.addButton(withTitle: "Show in Finder")
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }
}
