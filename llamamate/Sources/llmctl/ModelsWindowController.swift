import AppKit
import Foundation

// Curated shortlist: see ModelCatalog.swift (catalog/models.json).

// MARK: - Models Window Controller

final class ModelsWindowController: NSObject, NSWindowDelegate {
    static let shared = ModelsWindowController()

    var window: NSPanel!
    private var headerLabel: NSTextField!
    private var hfStatusLabel: NSTextField!
    private var hfButton: NSButton!
    var tabView: NSTabView!
    var descriptionLabel: NSTextField!
    var progressBar: NSProgressIndicator!
    var progressLabel: NSTextField!
    var logTextView: NSTextView!
    var logScroll: NSScrollView!
    var cancelButton: NSButton!
    var closeButton: NSButton!

    var browseTable: NSTableView!
    var browseData: [CuratedModel] = ModelsWindowController.shortlist()
    var searchField: NSSearchField!
    var communityCheckbox: NSButton!
    static let showCommunityKey = "showCommunityModels"
    static let communityAcknowledgedKey = "communityModelsAcknowledged"
    var searchTable: NSTableView!
    var searchData: [HFModelSummary] = []
    var searchStatus: NSTextField!

    var installedTable: NSTableView!
    var installedStatus: NSTextField!

    var urlField: NSTextField!
    var urlStatus: NSTextField!

    var activeDownloadTask: ModelDownloadSession?
    var isDownloading = false

    var browseContainerView: NSView!
    var searchContainerView: NSView!
    var activeFilePicker: FilePickerController?

    private override init() { super.init() }

    // MARK: Public

    func showWindow() {
        if window == nil { buildWindow() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        descriptionLabel.isHidden = true
        adjustLayout()
        refreshActive()
        refreshInstalled()
        refreshHFStatus()
        ModelCatalog.shared.refreshIfStale { [weak self] changed in
            guard let self = self, changed else { return }
            self.browseData = ModelsWindowController.shortlist()
            self.browseTable?.reloadData()
        }
    }

    // MARK: Hugging Face account

    @objc private func editHFToken() {
        HFToken.presentEditor(parent: window)
    }

    @objc private func hfTokenChanged() {
        refreshHFStatus()
    }

    private func refreshHFStatus() {
        guard hfStatusLabel != nil else { return }
        guard let current = HFToken.current else {
            hfStatusLabel.stringValue = "Hugging Face: not signed in"
            hfStatusLabel.textColor = .secondaryLabelColor
            hfButton.title = "Set Token…"
            return
        }
        let via = current.source == .cli ? " (CLI login)" : ""
        hfStatusLabel.stringValue = "Hugging Face: checking…"
        hfButton.title = "Change…"
        HFToken.whoami(current.token) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let name):
                self.hfStatusLabel.stringValue = "Hugging Face: ✓ \(name)\(via)"
                self.hfStatusLabel.textColor = .secondaryLabelColor
            case .failure(let error):
                if (error as? HFToken.TokenError) == .rejected {
                    self.hfStatusLabel.stringValue = "Hugging Face: token rejected"
                    self.hfStatusLabel.textColor = .systemOrange
                } else {
                    // Offline or Hugging Face unreachable: the token may still be fine.
                    self.hfStatusLabel.stringValue = "Hugging Face: token set\(via)"
                    self.hfStatusLabel.textColor = .secondaryLabelColor
                }
            }
        }
    }

    /// Rate-limit and login/licence errors get an explanation with the next step.
    func handleHFError(_ err: HFError, repo: String?) {
        switch err {
        case .rateLimited:            HFToken.handleAccessError(status: 429, repo: repo, parent: window)
        case .unauthorized(let code): HFToken.handleAccessError(status: code, repo: repo, parent: window)
        default: break
        }
    }

    // MARK: Window construction

    private func buildWindow() {
        let w = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 740, height: 480),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false
        )
        w.title = "Models"
        w.isFloatingPanel = true
        w.hidesOnDeactivate = false
        w.minSize = NSSize(width: 660, height: 400)
        w.delegate = self
        w.center()

        let content = NSView(frame: w.contentView!.bounds)
        content.autoresizingMask = [.width, .height]

        // Header
        headerLabel = NSTextField(labelWithString: "Active: —")
        headerLabel.frame = NSRect(x: 16, y: 444, width: 708, height: 20)
        headerLabel.font = NSFont.boldSystemFont(ofSize: 12)
        headerLabel.autoresizingMask = [.width, .minYMargin]

        // Hugging Face account (top right): only needed for gated models or
        // higher download limits, so it lives here instead of an install prompt.
        hfStatusLabel = NSTextField(labelWithString: "")
        hfStatusLabel.font = NSFont.systemFont(ofSize: 11)
        hfStatusLabel.textColor = .secondaryLabelColor
        hfStatusLabel.alignment = .right
        hfStatusLabel.lineBreakMode = .byTruncatingTail
        hfStatusLabel.autoresizingMask = [.minXMargin, .minYMargin]
        hfButton = NSButton(title: "Set Token…", target: self, action: #selector(editHFToken))
        hfButton.bezelStyle = .rounded
        hfButton.controlSize = .small
        hfButton.font = NSFont.systemFont(ofSize: 11)
        hfButton.autoresizingMask = [.minXMargin, .minYMargin]
        hfButton.toolTip = "Hugging Face token — optional. Raises download limits and lets you use gated models."
        NotificationCenter.default.addObserver(self, selector: #selector(hfTokenChanged),
                                               name: .hfTokenChanged, object: nil)

        // Tab view (takes all space between header and footer)
        tabView = NSTabView(frame: NSRect(x: 16, y: 36, width: 708, height: 400))
        tabView.autoresizingMask = [.width, .height]
        tabView.delegate = self

        addTab("Active", view: buildActiveTab())
        addTab("Browse", view: buildBrowseTab())
        addTab("Installed", view: buildInstalledTab())
        addTab("Install from URL", view: buildURLTab())
        tabView.selectTabViewItem(at: 0)

        // Description / status panel (pinned to bottom, strictly below tabView)
        descriptionLabel = NSTextField(labelWithString: "")
        descriptionLabel.frame = NSRect(x: 16, y: 8, width: 708, height: 20)
        descriptionLabel.font = NSFont.systemFont(ofSize: 11)
        descriptionLabel.textColor = .secondaryLabelColor
        descriptionLabel.lineBreakMode = .byTruncatingTail
        descriptionLabel.isHidden = true
        descriptionLabel.autoresizingMask = [.width, .maxYMargin]

        // Footer download controls (pinned to bottom)
        progressBar = NSProgressIndicator(frame: NSRect(x: 16, y: 86, width: 612, height: 14))
        progressBar.autoresizingMask = [.width, .maxYMargin]
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 1
        progressBar.doubleValue = 0
        progressBar.isHidden = true

        progressLabel = NSTextField(labelWithString: "")
        progressLabel.frame = NSRect(x: 16, y: 64, width: 612, height: 18)
        progressLabel.font = NSFont.systemFont(ofSize: 11)
        progressLabel.textColor = .secondaryLabelColor
        progressLabel.autoresizingMask = [.width, .maxYMargin]
        progressLabel.isHidden = true

        let logScroll = NSScrollView(frame: NSRect(x: 16, y: 12, width: 612, height: 46))
        logScroll.autoresizingMask = [.width, .maxYMargin]
        logScroll.hasVerticalScroller = true
        logScroll.borderType = .bezelBorder
        logScroll.isHidden = true
        let tv = NSTextView(frame: logScroll.bounds)
        tv.autoresizingMask = [.width, .height]
        tv.isEditable = false
        tv.isSelectable = true
        tv.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = true
        logScroll.documentView = tv
        self.logScroll = logScroll
        logTextView = tv

        cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancelDownload))
        cancelButton.bezelStyle = .rounded
        cancelButton.frame = NSRect(x: 644, y: 20, width: 80, height: 24)
        cancelButton.autoresizingMask = [.minXMargin, .maxYMargin]
        cancelButton.isHidden = true

        closeButton = NSButton(title: "Close", target: self, action: #selector(closeWindow))
        closeButton.bezelStyle = .rounded
        closeButton.frame = NSRect(x: 644, y: 20, width: 80, height: 24)
        closeButton.autoresizingMask = [.minXMargin, .maxYMargin]
        closeButton.isHidden = true

        content.addSubview(headerLabel)
        content.addSubview(hfStatusLabel)
        content.addSubview(hfButton)
        content.addSubview(tabView)
        content.addSubview(descriptionLabel)
        content.addSubview(progressBar)
        content.addSubview(progressLabel)
        content.addSubview(logScroll)
        content.addSubview(cancelButton)
        content.addSubview(closeButton)

        w.contentView = content
        window = w
    }

    private func addTab(_ label: String, view: NSView) {
        let item = NSTabViewItem()
        item.label = label
        item.view = view
        tabView.addTabViewItem(item)
    }

    private func buildActiveTab() -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 688, height: 320))
        let lbl = NSTextField(labelWithString: "Current active model is shown in the header above.\n\nTo change it:\n  • Click Browse to pick a new model from Hugging Face\n  • Click Installed to switch to a model you already downloaded\n  • Click Install from URL if you have a specific repo URL")
        lbl.frame = NSRect(x: 16, y: 16, width: 656, height: 248)
        lbl.font = NSFont.systemFont(ofSize: 12)
        lbl.usesSingleLineMode = false
        lbl.maximumNumberOfLines = 0
        lbl.autoresizingMask = [.width, .height]
        v.addSubview(lbl)
        return v
    }

    // MARK: Refresh

    func refreshActive() {
        if !isInstalled() {
            headerLabel.stringValue = "Active: (llama.cpp not installed yet)"
            return
        }
        ServerManager.shared.checkStatus()
        let s = ServerManager.shared.config
        // Strip trailing "(~X.X GB)" from label so we don't double-print size
        var label = s.modelLabel
        if let r = label.range(of: #"\s*\(~[\d.]+ GB\)$"#, options: .regularExpression) {
            label.removeSubrange(r)
        }
        let sizeStr: String
        let path = s.modelPath
        if !path.isEmpty, FileManager.default.fileExists(atPath: path) {
            sizeStr = " — \(Self.formatSize(GGUFInfo.totalSize(of: path)))"
        } else {
            sizeStr = ""
        }
        let status = ServerManager.shared.isRunning ? "running" : "stopped"
        headerLabel.stringValue = "Active: \(label.isEmpty ? "—" : label)\(sizeStr) — \(status)"
    }

    func refreshInstalled() {
        let models = ModelManager.shared.listInstalled()
        installedTable.reloadData()
        // Helper files still take disk space, so say that they are there.
        let helpers = ModelManager.shared.helperFileCount()
        let note = helpers == 0 ? "" : " · \(helpers) helper file\(helpers == 1 ? "" : "s") (mmproj / draft) in ~/models not listed"
        if models.isEmpty {
            installedStatus.stringValue = "(none — use Browse or Install from URL)" + note
        } else {
            let active = models.filter { $0.isActive }.count
            installedStatus.stringValue = "\(models.count) installed, \(active) active" + note
        }
    }

    // MARK: Activate

    func activateModel(_ m: InstalledModel) {
        ModelRequirements.ensure(modelPath: m.path) { [weak self] in self?.activateNow(m) }
    }

    private func activateNow(_ m: InstalledModel) {
        do {
            try ModelManager.shared.activateModel(at: m.path, label: m.filename, repo: m.filename)
            refreshActive()
            refreshInstalled()
            tabView.selectTabViewItem(at: 0)
            let a = NSAlert()
            a.messageText = "Model activated"
            a.informativeText = "\(m.filename) is now active. Server has been restarted."
            a.addButton(withTitle: "OK")
            a.runModal()
        } catch {
            let a = NSAlert()
            a.messageText = "Could not activate"
            a.informativeText = error.localizedDescription
            a.addButton(withTitle: "OK")
            a.runModal()
        }
    }

    // MARK: Layout

    @objc private func closeWindow() {
        closeButton.isHidden = true
        adjustLayout()
        window.close()
    }

    func adjustLayout() {
        guard let w = window, let content = w.contentView else { return }
        let bounds = content.bounds
        let headerH: CGFloat = 34
        let topY = bounds.height - headerH

        let hfButtonW: CGFloat = 96
        let hfLabelW: CGFloat = 220
        hfButton.frame = NSRect(x: bounds.width - 16 - hfButtonW, y: topY - 2, width: hfButtonW, height: 22)
        hfStatusLabel.frame = NSRect(x: hfButton.frame.minX - 6 - hfLabelW, y: topY + 1, width: hfLabelW, height: 16)
        headerLabel.frame = NSRect(x: 16, y: topY, width: max(120, hfStatusLabel.frame.minX - 8 - 16), height: 20)

        if isDownloading || !closeButton.isHidden {
            descriptionLabel.isHidden = true
            let footerH: CGFloat = 114
            tabView.frame = NSRect(
                x: 16,
                y: footerH,
                width: bounds.width - 32,
                height: max(160, bounds.height - footerH - headerH - 8)
            )
        } else {
            let footerH: CGFloat = 34
            tabView.frame = NSRect(
                x: 16,
                y: footerH,
                width: bounds.width - 32,
                height: max(200, bounds.height - footerH - headerH - 8)
            )
            descriptionLabel.frame = NSRect(x: 16, y: 8, width: bounds.width - 32, height: 20)
        }
    }

    func windowDidResize(_ notification: Notification) {
        adjustLayout()
    }

    // MARK: Helpers

    static func formatSize(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1_000_000_000.0
        if gb >= 1.0 { return String(format: "%.1f GB", gb) }
        let mb = Double(bytes) / 1_000_000.0
        return String(format: "%.0f MB", mb)
    }
}
