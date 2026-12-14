import AppKit
import Foundation

/// Makes sure llama.cpp is new enough for a model. Without this the server just
/// exits with "unknown model architecture" and is restarted over and over.
enum ModelRequirements {
    /// Build number of the installed llama-server, or nil if it can't be told.
    static func installedBuild() -> Int? {
        let server = NSHomeDirectory() + "/.local/bin/llama-server"
        guard FileManager.default.isExecutableFile(atPath: server) else { return nil }
        return parseBuild(runProcess(executable: server, arguments: ["--version"], withHFToken: false).fullOutput)
    }

    /// Understands "version: 13269 (467be7e)" and
    /// "version: 1.1.1-dev (build 13269, commit 467be7e)".
    static func parseBuild(_ output: String) -> Int? {
        for pattern in [#"version:.*build (\d+)"#, #"version: (\d+) "#] {
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)),
                  let r = Range(m.range(at: 1), in: output), let build = Int(output[r]), build > 0 else { continue }
            return build
        }
        return nil
    }

    /// The build the model needs and the installed one, if that is too old.
    private static func shortfall(modelPath: String) -> (needed: Int, installed: Int)? {
        guard let needed = GGUFInfo.read(path: modelPath)?.minimumBuild,
              let installed = installedBuild(), installed < needed else { return nil }
        return (needed, installed)
    }

    /// Calls `activate` when llama.cpp can run the model. If it is too old,
    /// offers the update first and activates only once it is installed, so the
    /// current model keeps working until then.
    static func ensure(modelPath: String, activate: @escaping () -> Void) {
        guard let s = shortfall(modelPath: modelPath) else { return activate() }
        offerUpdate(s, note: "Your current model stays active until the update is installed.") {
            if let still = shortfall(modelPath: modelPath) {
                let alert = NSAlert()
                alert.messageText = "llama.cpp was not updated"
                alert.informativeText = "Build \(still.installed) is installed and this model needs \(still.needed) or newer. Your previous model is still active."
                alert.runModal()
            } else {
                activate()
            }
        }
    }

    /// At launch: the active model may have been chosen before this check existed.
    static func checkActiveModel() {
        let path = ConfigManager.shared.read().modelPath
        guard !path.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            guard let s = shortfall(modelPath: path) else { return }
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                offerUpdate(s, note: "The server can't start with this model until then.") {}
            }
        }
    }

    private static func offerUpdate(_ s: (needed: Int, installed: Int), note: String, then done: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = "This model needs a newer llama.cpp"
        alert.informativeText = "It works with llama.cpp build \(s.needed) or newer; you have build \(s.installed). \(note)"
        alert.addButton(withTitle: "Update llama.cpp")
        alert.addButton(withTitle: "Not Now")
        if alert.runModal() == .alertFirstButtonReturn {
            UpdateManager.shared.applyUpdate(completion: done)
        }
    }
}
