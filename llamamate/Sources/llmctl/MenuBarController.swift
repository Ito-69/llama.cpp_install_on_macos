import AppKit
import Foundation

final class MenuBarController: NSObject, NSMenuDelegate {
    static let shared = MenuBarController()

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let server = ServerManager.shared
    private let menu = NSMenu()
    private var pollTimer: Timer?

    override init() {
        super.init()

        menu.delegate = self
        statusItem.menu = menu
        updateIcon()

        // Status changes only repaint the icon; the menu is rebuilt lazily when
        // it is about to open (menuNeedsUpdate), not on every poll.
        server.onStatusChange = { [weak self] in
            DispatchQueue.main.async { self?.updateIcon() }
        }

        server.checkStatus()

        pollTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.server.checkStatus()
        }
    }

    // MARK: Icon

    private let llamaImage: NSImage = {
        guard let url = Bundle.main.url(forResource: "llama", withExtension: "png"),
              let img = NSImage(contentsOf: url)
        else {
            return NSImage(size: NSSize(width: 20, height: 20))
        }
        img.size = NSSize(width: 20, height: 20)
        return img
    }()

    private var updateAvailable = false

    func setUpdateAvailable(_ available: Bool) {
        updateAvailable = available
        updateIcon()
    }

    private func updateIcon() {
        statusItem.button?.image = icon(state: server.state, updateAvailable: updateAvailable)
    }

    private func icon(state: ServerState, updateAvailable: Bool) -> NSImage {
        let fraction: CGFloat
        switch state {
        case .running: fraction = 1.0
        case .loading: fraction = 0.6
        case .stopped: fraction = 0.35
        }
        let img = NSImage(size: NSSize(width: 20, height: 20))
        img.lockFocusFlipped(false)
        llamaImage.draw(in: NSRect(x: 0, y: 0, width: 20, height: 20),
                        from: .zero,
                        operation: .sourceOver,
                        fraction: fraction)
        if updateAvailable {
            let badgeRect = NSRect(x: 14, y: 14, width: 6, height: 6)
            let path = NSBezierPath(ovalIn: badgeRect)
            NSColor.systemRed.setFill()
            path.fill()
        }
        img.unlockFocus()
        return img
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        updateIcon()
        menu.removeAllItems()

        // Title
        let titleText: String
        if server.portBusy {
            titleText = "Port \(server.config.port) is used by another app"
        } else {
            switch server.state {
            case .running: titleText = "llama.cpp — running"
            case .loading: titleText = "llama.cpp — loading model…"
            case .stopped: titleText = "llama.cpp — stopped"
            }
        }
        let title = NSMenuItem(title: titleText, action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)

        // Model
        if !server.config.modelLabel.isEmpty {
            let model = NSMenuItem(title: server.config.modelLabel, action: nil, keyEquivalent: "")
            model.isEnabled = false
            menu.addItem(model)
        }

        menu.addItem(.separator())

        // Open WebUI
        let web = NSMenuItem(title: "Open WebUI", action: #selector(openWebUI), keyEquivalent: "o")
        web.target = self
        web.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        menu.addItem(web)

        // Start / Stop / Restart — treat "loading" like an active server.
        if server.state != .stopped {
            let restart = NSMenuItem(title: "Restart Server", action: #selector(restartServer), keyEquivalent: "r")
            restart.target = self
            restart.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
            menu.addItem(restart)

            let stop = NSMenuItem(title: "Stop Server", action: #selector(stopServer), keyEquivalent: "")
            stop.target = self
            stop.image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: nil)
            menu.addItem(stop)
        } else {
            let start = NSMenuItem(title: "Start Server", action: #selector(startServer), keyEquivalent: "s")
            start.target = self
            start.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
            menu.addItem(start)
        }

        menu.addItem(.separator())

        // Models window
        let models = NSMenuItem(title: "Models…", action: #selector(openModels), keyEquivalent: "m")
        models.target = self
        models.image = NSImage(systemSymbolName: "tray.full", accessibilityDescription: nil)
        menu.addItem(models)

        // Server Settings
        let settings = NSMenuItem(title: "Server Settings…", action: #selector(openSettings), keyEquivalent: "")
        settings.target = self
        settings.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        menu.addItem(settings)

        // View Server Logs
        let logs = NSMenuItem(title: "View Server Logs…", action: #selector(openLogs), keyEquivalent: "")
        logs.target = self
        logs.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
        menu.addItem(logs)

        // App Update
        let appUpdate = NSMenuItem(title: "Check for App Update...", action: #selector(checkAppUpdate), keyEquivalent: "")
        appUpdate.target = self
        appUpdate.image = NSImage(systemSymbolName: "arrow.up.circle", accessibilityDescription: nil)
        menu.addItem(appUpdate)

        // llama.cpp Update
        if UpdateManager.shared.isAvailable() {
            let checkLlama = NSMenuItem(title: "Check for llama.cpp Update...", action: #selector(checkLlamaUpdate), keyEquivalent: "")
            checkLlama.target = self
            checkLlama.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
            menu.addItem(checkLlama)
        }

        menu.addItem(.separator())

        // Launch at Login
        let login = NSMenuItem(title: "Launch at Login",
                               action: #selector(toggleLaunchAtLogin),
                               keyEquivalent: "")
        login.target = self
        login.state = LaunchAtLoginManager.shared.isEnabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())

        // Uninstall
        let uninstall = NSMenuItem(title: "Uninstall...", action: #selector(uninstallAll), keyEquivalent: "")
        uninstall.target = self
        menu.addItem(uninstall)

        menu.addItem(.separator())

        // About
        let about = NSMenuItem(title: "About LlamaMate", action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        menu.addItem(about)

        // Quit
        let quit = NSMenuItem(title: "Quit", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    // MARK: Actions

    @objc private func openWebUI() {
        guard let url = URL(string: server.webUIURL) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func openModels() {
        ModelsWindowController.shared.showWindow()
    }

    @objc private func openSettings() {
        SettingsWindowController.shared.showWindow()
    }

    @objc private func openLogs() {
        LogViewerController.shared.showWindow()
    }

    @objc private func startServer() {
        server.startServer()
        queueRefresh()
    }

    @objc private func stopServer() {
        server.stopServer()
        queueRefresh()
    }

    @objc private func restartServer() {
        server.restartServer()
        queueRefresh()
    }

    @objc private func checkAppUpdate() {
        AppUpdateManager.shared.showResult()
    }

    @objc private func checkLlamaUpdate() {
        UpdateManager.shared.checkUpdate()
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        let manager = LaunchAtLoginManager.shared
        let newState = !manager.isEnabled

        if newState && !manager.isInApplicationsFolder {
            let alert = NSAlert()
            alert.messageText = "Move app to /Applications first"
            alert.informativeText = "Launch at Login requires the app to live in /Applications so it can be found reliably on boot."
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }

        if !manager.setEnabled(newState) {
            let alert = NSAlert()
            alert.messageText = "Could not change Launch at Login"
            alert.informativeText = "Check System Settings → General → Login Items for the current status."
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
        // The Launch-at-Login checkmark is rebuilt the next time the menu opens.
    }

    @objc private func uninstallAll() {
        Uninstaller.run(willStart: { pollTimer?.invalidate() })
    }

    @objc private func showAbout() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let alert = NSAlert()
        alert.messageText = "LlamaMate"
        alert.informativeText = "Version \(version)\n\nA macOS menu bar app for llama.cpp.\n\nhttps://github.com/Ito-69/llama.cpp_install_on_macos"
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    @objc private func quitApp() {
        pollTimer?.invalidate()
        NSApplication.shared.terminate(nil)
    }

    private func queueRefresh() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.server.checkStatus()
        }
    }
}
