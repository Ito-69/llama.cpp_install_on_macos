import AppKit
import Foundation

enum Uninstaller {
    /// Asks what to remove, removes it and quits. `willStart` runs once the
    /// user has confirmed.
    static func run(willStart: () -> Void) {
        let alert = NSAlert()
        alert.messageText = "Uninstall llama.cpp"
        alert.informativeText = "This will remove:\n  • llama.cpp binaries and libraries\n  • LaunchAgent\n  • Configuration files\n  • App support data\n\nRemove downloaded models too?"
        alert.addButton(withTitle: "Remove Everything")
        alert.addButton(withTitle: "Keep Models")
        alert.addButton(withTitle: "Cancel")

        let choice = alert.runModal()
        guard choice != .alertThirdButtonReturn else { return }
        let removeModels = choice == .alertFirstButtonReturn

        willStart()

        let fm = FileManager.default
        let home = NSHomeDirectory()

        // Stop server and remove LaunchAgent
        ServerManager.shared.stopServer()
        let uninstallAgent = Process()
        uninstallAgent.executableURL = URL(fileURLWithPath: "/bin/bash")
        uninstallAgent.arguments = [INSTALL_SCRIPT_PATH, "--uninstall-agent"]
        try? uninstallAgent.run()
        uninstallAgent.waitUntilExit()

        // Remove binaries
        if let items = try? fm.contentsOfDirectory(atPath: home + "/.local/bin") {
            for name in items where name.hasPrefix("llama-") || name == "rpc-server" || name == "ggml-rpc-server" {
                try? fm.removeItem(atPath: home + "/.local/bin/" + name)
            }
        }

        // Remove libraries
        if let items = try? fm.contentsOfDirectory(atPath: home + "/.local/lib") {
            for name in items where name.hasPrefix("libggml") || name.hasPrefix("libllama") || name.hasPrefix("libmtmd") {
                try? fm.removeItem(atPath: home + "/.local/lib/" + name)
            }
        }

        // Remove config
        try? fm.removeItem(atPath: home + "/.config/llama")

        // Remove app support
        try? fm.removeItem(atPath: APP_SUPPORT_DIR)

        // Remove models — only GGUF files we may have downloaded, never the
        // whole directory (the user may keep their own files there).
        if removeModels {
            let modelsDir = home + "/models"
            if let items = try? fm.contentsOfDirectory(atPath: modelsDir) {
                for name in items where name.hasSuffix(".gguf") || name.hasSuffix(".gguf.download") {
                    try? fm.removeItem(atPath: modelsDir + "/" + name)
                }
                if let remaining = try? fm.contentsOfDirectory(atPath: modelsDir), remaining.isEmpty {
                    try? fm.removeItem(atPath: modelsDir)
                }
            }
        }

        // Remove shell RC entries
        for name in [".zshrc", ".bash_profile", ".profile"] {
            // Follow symlinks (dotfiles repos) so the link itself is kept.
            let rcFile = URL(fileURLWithPath: home + "/" + name).resolvingSymlinksInPath().path
            guard let content = try? String(contentsOfFile: rcFile, encoding: .utf8) else { continue }
            let cleaned = ShellProfile.removingInstallerBlock(from: content)
            if cleaned != content {
                try? cleaned.write(toFile: rcFile, atomically: true, encoding: .utf8)
            }
        }

        // Show completion
        let done = NSAlert()
        done.messageText = "Uninstall Complete"
        if AppUpdateManager.shared.isInstalledViaHomebrew() {
            // Never delete a Homebrew-managed app bundle — that corrupts the
            // Caskroom. Point the user at the correct command instead.
            let command = "brew uninstall --cask llamamate"
            done.informativeText = "llama.cpp and its data have been removed.\n\nLlamaMate was installed with Homebrew, so finish removing the app from Terminal:\n\n\(command)\n\nThe app will now quit."
            done.addButton(withTitle: "Copy Command")
            done.addButton(withTitle: "OK")
            if done.runModal() == .alertFirstButtonReturn {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
        } else {
            done.informativeText = "llama.cpp and all related files have been removed.\n\nThe app will now quit and remove itself from /Applications."
            done.addButton(withTitle: "OK")
            done.runModal()

            // Self-destruct: remove the .app bundle after quitting (non-Homebrew only).
            let bundlePath = Bundle.main.bundlePath
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/sh")
            task.arguments = ["-c", "(sleep 1; rm -rf \"\(bundlePath)\") &"]
            try? task.run()
        }

        NSApplication.shared.terminate(nil)
    }
}
