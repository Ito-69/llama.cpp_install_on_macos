import AppKit
import Foundation

// MARK: - Install Manager

final class InstallManager: NSObject {
    static let shared = InstallManager()
    private var activeControllers: [OutputWindowController] = []

    func install(completion: @escaping (Bool) -> Void) {
        // No token prompt here: public models (including the default one) don't
        // need it. The Models window asks for one only when Hugging Face does.
        let controller = OutputWindowController(title: "Installing llama.cpp…", showApplyInitially: false)
        activeControllers.append(controller)
        controller.show()
        let append: (String) -> Void = { s in DispatchQueue.main.async { controller.appendText(s) } }

        DispatchQueue.global(qos: .userInitiated).async {
            append("Installing llama.cpp…\n")

            // Run main install script with LaunchAgent setup
            let scriptDir = URL(fileURLWithPath: INSTALL_SCRIPT_PATH).deletingLastPathComponent().path

            // Run main install script with LaunchAgent setup
            let (exitCode, _) = runProcess(
                executable: "/bin/bash",
                arguments: [INSTALL_SCRIPT_PATH, "--install-agent"],
                currentDirectory: scriptDir,
                outputCallback: { append($0) }
            )

            let success = exitCode == 0

            DispatchQueue.main.async {
                controller.finish(exitCode: exitCode, applyEnabled: false) { _ in
                    self.activeControllers.removeAll { $0 === controller }
                    completion(success)
                }
            }
        }
    }
}

// MARK: - Update Manager

final class UpdateManager: NSObject {
    static let shared = UpdateManager()

    private var activeControllers: [OutputWindowController] = []

    func isAvailable() -> Bool {
        FileManager.default.isExecutableFile(atPath: INSTALL_SCRIPT_PATH)
    }

    func checkUpdate() {
        runScript(args: ["--check-update"], title: "Update Check") { [weak self] applyRequested in
            if applyRequested {
                self?.applyUpdate()
            }
        }
    }

    /// `completion` runs when the user closes the result window.
    func applyUpdate(completion: @escaping () -> Void = {}) {
        runScript(args: ["--upgrade"], title: "Update Result") { [weak self] _ in
            self?.cleanupArchive(APP_SUPPORT_DIR)
            MenuBarController.shared.setUpdateAvailable(false)
            completion()
        }
    }

    private func cleanupArchive(_ dir: String) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: dir) else { return }
        for name in items {
            if name.hasPrefix("llama-b") {
                try? fm.removeItem(atPath: dir + "/" + name)
            }
        }
    }

    private func runScript(args: [String], title: String, onComplete: ((Bool) -> Void)? = nil) {
        let isCheck = args.first == "--check-update"
        let controller = OutputWindowController(title: title, showApplyInitially: isCheck)
        activeControllers.append(controller)
        controller.show()
        controller.appendText("Working…\n")
        let append: (String) -> Void = { s in DispatchQueue.main.async { controller.appendText(s) } }

        let scriptDir = URL(fileURLWithPath: INSTALL_SCRIPT_PATH).deletingLastPathComponent().path

        DispatchQueue.global(qos: .userInitiated).async {
            let (exitCode, fullOut) = runProcess(
                executable: "/bin/bash",
                arguments: [INSTALL_SCRIPT_PATH] + args,
                currentDirectory: scriptDir,
                withHFToken: false,   // only downloads from GitHub
                outputCallback: { append($0) }
            )

            let updateAvailable = isCheck && (fullOut.contains("newer version available") || fullOut.contains("(not installed)"))

            DispatchQueue.main.async {
                if isCheck {
                    MenuBarController.shared.setUpdateAvailable(updateAvailable)
                }
                controller.finish(exitCode: exitCode, applyEnabled: updateAvailable) { applyClicked in
                    self.activeControllers.removeAll { $0 === controller }
                    onComplete?(isCheck && applyClicked && updateAvailable)
                }
            }
        }
    }
}
