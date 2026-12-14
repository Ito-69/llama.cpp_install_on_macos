import AppKit
import Foundation

// Curated shortlist: see ModelCatalog.swift (catalog/models.json).

// MARK: - Models Window Controller

final class ModelsWindowController: NSObject, NSWindowDelegate {
    static let shared = ModelsWindowController()

    private var window: NSPanel!
    private var headerLabel: NSTextField!
    private var hfStatusLabel: NSTextField!
    private var hfButton: NSButton!
    private var tabView: NSTabView!
    private var descriptionLabel: NSTextField!
    private var progressBar: NSProgressIndicator!
    private var progressLabel: NSTextField!
    private var logTextView: NSTextView!
    private var logScroll: NSScrollView!
    private var cancelButton: NSButton!
    private var closeButton: NSButton!

    private var browseTable: NSTableView!
    private var browseData: [CuratedModel] = ModelsWindowController.shortlist()
    private var searchField: NSSearchField!
    private var communityCheckbox: NSButton!
    private static let showCommunityKey = "showCommunityModels"
    private static let communityAcknowledgedKey = "communityModelsAcknowledged"
    private var searchTable: NSTableView!
    private var searchData: [HFModelSummary] = []
    private var searchStatus: NSTextField!

    private var installedTable: NSTableView!
    private var installedStatus: NSTextField!

    private var urlField: NSTextField!
    private var urlStatus: NSTextField!

    private var activeDownloadTask: ModelDownloadSession?
    private var isDownloading = false

    private var browseContainerView: NSView!
    private var searchContainerView: NSView!
    private var activeFilePicker: FilePickerController?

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
    private func handleHFError(_ err: HFError, repo: String?) {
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

    // MARK: Browse tab

    private func buildBrowseTab() -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 708, height: 380))
        v.autoresizingMask = [.width, .height]

        // Top toolbar: popup on left, search field on right (pinned to top)
        let modePopup = NSPopUpButton(frame: NSRect(x: 16, y: 342, width: 200, height: 24))
        modePopup.addItems(withTitles: ["Shortlist", "Search Hugging Face"])
        modePopup.target = self
        modePopup.action = #selector(browseModeChanged(_:))
        modePopup.autoresizingMask = [.minYMargin]
        v.addSubview(modePopup)

        searchField = NSSearchField(frame: NSRect(x: 232, y: 342, width: 460, height: 24))
        searchField.placeholderString = "Search GGUF models on Hugging Face"
        searchField.target = self
        searchField.action = #selector(performSearch)
        searchField.autoresizingMask = [.width, .minYMargin]
        searchField.isHidden = true
        v.addSubview(searchField)

        // Opt-in community models (shortlist mode only, where the search field isn't shown).
        communityCheckbox = NSButton(checkboxWithTitle: "Show community models (uncensored / fine-tunes)",
                                     target: self, action: #selector(communityToggled(_:)))
        communityCheckbox.frame = NSRect(x: 232, y: 344, width: 460, height: 22)
        communityCheckbox.autoresizingMask = [.minYMargin]
        communityCheckbox.toolTip = "Adds fine-tunes and uncensored (abliterated) versions published by independent authors on Hugging Face."
        communityCheckbox.state = UserDefaults.standard.bool(forKey: ModelsWindowController.showCommunityKey) ? .on : .off
        v.addSubview(communityCheckbox)

        // Search status (only shown in search mode)
        searchStatus = NSTextField(labelWithString: "Type a query and press Return.")
        searchStatus.frame = NSRect(x: 16, y: 320, width: 676, height: 18)
        searchStatus.font = NSFont.systemFont(ofSize: 11)
        searchStatus.textColor = .secondaryLabelColor
        searchStatus.autoresizingMask = [.width, .minYMargin]
        searchStatus.isHidden = true
        v.addSubview(searchStatus)

        // Table area (below toolbar, fills remaining height)
        let browseScroll = NSScrollView(frame: NSRect(x: 16, y: 12, width: 676, height: 320))
        browseTable = NSTableView(frame: browseScroll.bounds)
        browseTable.autoresizingMask = [.width, .height]
        browseTable.allowsMultipleSelection = false
        browseTable.allowsEmptySelection = true
        browseTable.rowSizeStyle = .small
        let col1 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        col1.title = "Model"
        col1.width = 190
        browseTable.addTableColumn(col1)
        let col2 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("size"))
        col2.title = "Size"
        col2.width = 70
        browseTable.addTableColumn(col2)
        let colRAM = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ram"))
        colRAM.title = "Mac RAM"
        colRAM.width = 70
        colRAM.headerToolTip = "Recommended memory. Orange = more than this Mac has."
        browseTable.addTableColumn(colRAM)
        let col3 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("desc"))
        col3.title = "Description"
        col3.width = 330
        col3.resizingMask = .autoresizingMask
        browseTable.addTableColumn(col3)
        // The description column takes whatever width is left as the window resizes.
        browseTable.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        browseTable.dataSource = self
        browseTable.delegate = self
        browseTable.tag = 100
        browseTable.target = self
        browseTable.doubleAction = #selector(browseRowDoubleClicked)
        browseScroll.documentView = browseTable
        browseScroll.hasVerticalScroller = true
        browseScroll.autoresizingMask = [.width, .height]
        browseContainerView = browseScroll
        v.addSubview(browseScroll)

        let searchScroll = NSScrollView(frame: NSRect(x: 16, y: 12, width: 676, height: 320))
        searchTable = NSTableView(frame: searchScroll.bounds)
        searchTable.autoresizingMask = [.width, .height]
        searchTable.allowsMultipleSelection = false
        searchTable.allowsEmptySelection = true
        searchTable.rowSizeStyle = .small
        let sc1 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("id"))
        sc1.title = "Repository"
        sc1.width = 330
        searchTable.addTableColumn(sc1)
        let sc2 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("dl"))
        sc2.title = "Downloads"
        sc2.width = 90
        searchTable.addTableColumn(sc2)
        let sc3 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("mod"))
        sc3.title = "Last modified"
        sc3.width = 240
        searchTable.addTableColumn(sc3)
        searchTable.dataSource = self
        searchTable.delegate = self
        searchTable.tag = 101
        searchTable.target = self
        searchTable.doubleAction = #selector(searchRowDoubleClicked)
        searchScroll.documentView = searchTable
        searchScroll.hasVerticalScroller = true
        searchScroll.autoresizingMask = [.width, .height]
        searchScroll.isHidden = true
        searchContainerView = searchScroll
        v.addSubview(searchScroll)

        return v
    }

    /// Main shortlist, plus the community list when the user opted in.
    private static func shortlist() -> [CuratedModel] {
        let catalog = ModelCatalog.shared
        let showCommunity = UserDefaults.standard.bool(forKey: showCommunityKey)
        return catalog.models + (showCommunity ? catalog.community : [])
    }

    @objc private func communityToggled(_ sender: NSButton) {
        let defaults = UserDefaults.standard
        if sender.state == .on && !defaults.bool(forKey: Self.communityAcknowledgedKey) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Show community models?"
            alert.informativeText = """
            Community models are fine-tunes and merges published by independent authors on Hugging Face — not by the companies that made the original models. Quality and maintenance vary.

            Uncensored (“abliterated”) models have had their refusal behaviour removed. They answer requests the original model declines and can produce offensive, harmful or wrong content. You are responsible for how you use them.

            LlamaMate checks that each listed model exists, its size is right and MTP models really include MTP heads — not what the model says. Read each model card for its licence and intended use.
            """
            alert.addButton(withTitle: "Show Community Models")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else {
                sender.state = .off
                return
            }
            defaults.set(true, forKey: Self.communityAcknowledgedKey)
        }
        defaults.set(sender.state == .on, forKey: Self.showCommunityKey)
        browseData = Self.shortlist()
        browseTable.reloadData()
        if sender.state == .on {
            // Make sure the latest list (with its community entries) is loaded.
            ModelCatalog.shared.refreshIfStale(force: true) { [weak self] changed in
                guard let self = self, changed else { return }
                self.browseData = Self.shortlist()
                self.browseTable.reloadData()
            }
        }
    }

    @objc private func browseModeChanged(_ popup: NSPopUpButton) {
        let isSearch = popup.indexOfSelectedItem == 1
        searchField.isHidden = !isSearch
        communityCheckbox.isHidden = isSearch
        searchStatus.isHidden = !isSearch
        searchContainerView.isHidden = !isSearch
        browseContainerView.isHidden = isSearch
    }

    @objc private func performSearch() {
        let q = searchField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        searchStatus.stringValue = "Searching…"
        searchData = []
        searchTable.reloadData()
        HuggingFaceAPI.shared.searchModels(query: q) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let models):
                self.searchData = models
                self.searchTable.reloadData()
                self.searchStatus.stringValue = models.isEmpty ? "No GGUF models found for '\(q)'." : "\(models.count) results."
            case .failure(let err):
                self.searchStatus.stringValue = err.errorDescription ?? "Search failed."
                self.handleHFError(err, repo: nil)
            }
        }
    }

    @objc private func browseRowDoubleClicked() {
        let row = browseTable.clickedRow
        guard row >= 0 && row < browseData.count else { return }
        let m = browseData[row]
        showFilePicker(forRepo: m.id, suggestedLabel: m.displayName)
    }

    @objc private func searchRowDoubleClicked() {
        let row = searchTable.clickedRow
        guard row >= 0 && row < searchData.count else { return }
        let m = searchData[row]
        showFilePicker(forRepo: m.id, suggestedLabel: m.id)
    }

    // MARK: Installed tab

    private func buildInstalledTab() -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 708, height: 380))
        v.autoresizingMask = [.width, .height]

        installedStatus = NSTextField(labelWithString: "")
        installedStatus.frame = NSRect(x: 16, y: 342, width: 460, height: 22)
        installedStatus.font = NSFont.systemFont(ofSize: 11)
        installedStatus.textColor = .secondaryLabelColor
        installedStatus.autoresizingMask = [.width, .minYMargin]
        v.addSubview(installedStatus)

        let makeActive = NSButton(title: "Make Active", target: self, action: #selector(makeActiveClicked))
        makeActive.bezelStyle = .rounded
        makeActive.frame = NSRect(x: 494, y: 342, width: 100, height: 24)
        makeActive.autoresizingMask = [.minXMargin, .minYMargin]
        let deleteBtn = NSButton(title: "Delete…", target: self, action: #selector(deleteClicked))
        deleteBtn.bezelStyle = .rounded
        deleteBtn.frame = NSRect(x: 602, y: 342, width: 90, height: 24)
        deleteBtn.autoresizingMask = [.minXMargin, .minYMargin]
        v.addSubview(makeActive)
        v.addSubview(deleteBtn)

        let scroll = NSScrollView(frame: NSRect(x: 16, y: 12, width: 676, height: 320))
        installedTable = NSTableView(frame: scroll.bounds)
        installedTable.autoresizingMask = [.width, .height]
        installedTable.allowsMultipleSelection = false
        installedTable.allowsEmptySelection = true
        installedTable.rowSizeStyle = .small
        let c1 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("active"))
        c1.title = ""
        c1.width = 24
        installedTable.addTableColumn(c1)
        let c2 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
        c2.title = "Filename"
        c2.width = 460
        installedTable.addTableColumn(c2)
        let c3 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("size"))
        c3.title = "Size"
        c3.width = 90
        installedTable.addTableColumn(c3)
        installedTable.dataSource = self
        installedTable.delegate = self
        installedTable.tag = 102
        installedTable.target = self
        installedTable.doubleAction = #selector(installedRowDoubleClicked)

        scroll.documentView = installedTable
        scroll.hasVerticalScroller = true
        scroll.autoresizingMask = [.width, .height]
        v.addSubview(scroll)

        return v
    }

    @objc private func installedRowDoubleClicked() {
        let row = installedTable.clickedRow
        guard row >= 0 else { return }
        let models = ModelManager.shared.listInstalled()
        guard row < models.count else { return }
        if !models[row].isActive {
            activateModel(models[row])
        }
    }

    @objc private func makeActiveClicked() {
        let row = installedTable.selectedRow
        guard row >= 0 else { return }
        let models = ModelManager.shared.listInstalled()
        guard row < models.count else { return }
        if models[row].isActive {
            NSSound.beep()
            return
        }
        activateModel(models[row])
    }

    @objc private func deleteClicked() {
        let row = installedTable.selectedRow
        guard row >= 0 else { return }
        let models = ModelManager.shared.listInstalled()
        guard row < models.count else { return }
        let m = models[row]
        let alert = NSAlert()
        alert.messageText = "Delete model?"
        alert.informativeText = "\(m.filename) (\(Self.formatSize(m.size))) will be removed from disk. This cannot be undone."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            do {
                try ModelManager.shared.deleteModel(at: m.path)
                refreshInstalled()
            } catch {
                let a = NSAlert()
                a.messageText = "Could not delete"
                a.informativeText = error.localizedDescription
                a.runModal()
            }
        }
    }

    // MARK: URL tab

    private func buildURLTab() -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 708, height: 380))
        v.autoresizingMask = [.width, .height]

        let help = NSTextField(labelWithString: "Paste a Hugging Face URL or repo id. Examples:")
        help.frame = NSRect(x: 16, y: 342, width: 676, height: 18)
        help.font = NSFont.systemFont(ofSize: 11)
        help.textColor = .secondaryLabelColor
        help.autoresizingMask = [.width, .minYMargin]
        v.addSubview(help)

        urlField = NSTextField(frame: NSRect(x: 16, y: 312, width: 588, height: 24))
        urlField.placeholderString = "https://huggingface.co/bartowski/Qwen2.5-7B-Instruct-GGUF"
        urlField.autoresizingMask = [.width, .minYMargin]
        v.addSubview(urlField)

        let fetchBtn = NSButton(title: "Fetch", target: self, action: #selector(fetchFromURL))
        fetchBtn.bezelStyle = .rounded
        fetchBtn.frame = NSRect(x: 612, y: 311, width: 80, height: 26)
        fetchBtn.autoresizingMask = [.minXMargin, .minYMargin]
        v.addSubview(fetchBtn)

        urlStatus = NSTextField(labelWithString: "")
        urlStatus.frame = NSRect(x: 16, y: 12, width: 676, height: 288)
        urlStatus.font = NSFont.systemFont(ofSize: 11)
        urlStatus.textColor = .secondaryLabelColor
        urlStatus.isEditable = false
        urlStatus.usesSingleLineMode = false
        urlStatus.maximumNumberOfLines = 0
        urlStatus.autoresizingMask = [.width, .height]
        v.addSubview(urlStatus)
        return v
    }

    @objc private func fetchFromURL() {
        let raw = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        let (repo, file) = Self.parseHFInput(raw)
        guard let repo = repo else {
            urlStatus.stringValue = "Could not parse a repo from: \(raw)"
            return
        }
        if let file = file {
            // Direct file: resolve its real size and any split siblings via the
            // tree API, then download (falling back to a size-unknown single file).
            urlStatus.stringValue = "Resolving \(file)…"
            HuggingFaceAPI.shared.listRepoFiles(repo: repo) { [weak self] result in
                guard let self = self else { return }
                self.urlStatus.stringValue = ""
                let fallback = HFRepoFile(path: file, size: 0, quant: HuggingFaceAPI.parseQuant(file))
                if case .success(let files) = result,
                   let picked = files.first(where: { $0.path == file || ($0.path as NSString).lastPathComponent == (file as NSString).lastPathComponent }) {
                    let parts = self.splitParts(in: files, forFirst: picked)
                    self.startDownload(repo: repo, firstFile: (picked.path as NSString).lastPathComponent, parts: parts, label: picked.path)
                } else {
                    self.startDownload(repo: repo, firstFile: (file as NSString).lastPathComponent, parts: [fallback], label: file)
                }
            }
        } else {
            showFilePicker(forRepo: repo, suggestedLabel: repo, suggestedFile: nil, sourceStatus: urlStatus)
        }
    }

    static func parseHFInput(_ raw: String) -> (repo: String?, file: String?) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // https://huggingface.co/<repo>/resolve/main/<file>
        if let range = s.range(of: "huggingface.co/") {
            let after = s[range.upperBound...]
            let parts = after.split(separator: "/").map(String.init)
            if parts.count >= 2 {
                let repo = "\(parts[0])/\(parts[1])"
                if parts.count >= 5 && parts[2] == "resolve", parts[4].hasSuffix(".gguf") {
                    return (repo, parts[4])
                }
                return (repo, nil)
            }
        }
        // bare "owner/name"
        let parts = s.split(separator: "/").map(String.init)
        if parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty {
            return ("\(parts[0])/\(parts[1])", nil)
        }
        return (nil, nil)
    }

    // MARK: Refresh

    func refreshActive() {
        if !isInstalled() {
            headerLabel.stringValue = "Active: (llama.cpp not installed yet)"
            return
        }
        ServerManager.shared.checkStatus()
        let s = ServerManager.shared
        // Strip trailing "(~X.X GB)" from label so we don't double-print size
        var label = s.modelLabel
        if let r = label.range(of: #"\s*\(~[\d.]+ GB\)$"#, options: .regularExpression) {
            label.removeSubrange(r)
        }
        let sizeStr: String
        let path = s.modelPath
        if !path.isEmpty, FileManager.default.fileExists(atPath: path) {
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
            sizeStr = " — \(Self.formatSize(size))"
        } else {
            sizeStr = ""
        }
        let status = s.isRunning ? "running" : "stopped"
        headerLabel.stringValue = "Active: \(label.isEmpty ? "—" : label)\(sizeStr) — \(status)"
    }

    func refreshInstalled() {
        let models = ModelManager.shared.listInstalled()
        installedTable.reloadData()
        if models.isEmpty {
            installedStatus.stringValue = "(none — use Browse or Install from URL)"
        } else {
            let active = models.filter { $0.isActive }.count
            installedStatus.stringValue = "\(models.count) installed, \(active) active"
        }
    }

    // MARK: Activate

    private func activateModel(_ m: InstalledModel) {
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

    // MARK: File picker

    private func showFilePicker(forRepo repo: String, suggestedLabel: String, suggestedFile: String? = nil, sourceStatus: NSTextField? = nil) {
        if let sourceStatus = sourceStatus {
            sourceStatus.stringValue = "Loading files for \(repo)…"
        } else {
            searchStatus.stringValue = "Loading files for \(repo)…"
        }
        HuggingFaceAPI.shared.listRepoFiles(repo: repo) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let files):
                if let sourceStatus = sourceStatus {
                    sourceStatus.stringValue = ""
                } else {
                    self.searchStatus.stringValue = ""
                }
                guard !files.isEmpty else {
                    let msg = "No GGUF quantizations found in this repo."
                    if let sourceStatus = sourceStatus { sourceStatus.stringValue = msg }
                    else { self.searchStatus.stringValue = msg }
                    return
                }
                self.presentFilePicker(repo: repo, files: files, suggestedLabel: suggestedLabel)
            case .failure(let err):
                let msg = err.errorDescription ?? "Could not load repo."
                if let sourceStatus = sourceStatus { sourceStatus.stringValue = msg }
                else { self.searchStatus.stringValue = msg }
                self.handleHFError(err, repo: repo)
            }
        }
    }

    private func presentFilePicker(repo: String, files: [HFRepoFile], suggestedLabel: String) {
        guard let parent = window else { return }
        // Collapse split sets into a single row (first part, summed size) for
        // display, but keep the full list to resolve the parts on pick.
        let display = Self.groupedForDisplay(files)
        let picker = FilePickerController(
            repo: repo,
            files: display,
            parentWindow: parent,
            onPick: { [weak self] picked, label in
                guard let self = self else { return }
                let parts = self.splitParts(in: files, forFirst: picked)
                let first = (picked.path as NSString).lastPathComponent
                self.startDownload(repo: repo, firstFile: first, parts: parts, label: label)
            },
            onDismiss: { [weak self] in
                self?.activeFilePicker = nil
            }
        )
        self.activeFilePicker = picker
        picker.runFloating()
    }

    /// Collapse split GGUF sets (…-00001-of-00003.gguf) to one row showing the
    /// first part and the summed size.
    static func groupedForDisplay(_ files: [HFRepoFile]) -> [HFRepoFile] {
        var groups: [String: [HFRepoFile]] = [:]
        var out: [HFRepoFile] = []
        for f in files {
            let name = (f.path as NSString).lastPathComponent
            if let base = ModelManager.splitBase(of: name) {
                groups[base, default: []].append(f)
            } else {
                out.append(f)
            }
        }
        for (_, parts) in groups {
            let sorted = parts.sorted { ($0.path as NSString).lastPathComponent < ($1.path as NSString).lastPathComponent }
            guard let first = sorted.first else { continue }
            let total = sorted.reduce(Int64(0)) { $0 + $1.size }
            out.append(HFRepoFile(path: first.path, size: total, quant: first.quant))
        }
        return out.sorted { $0.size > $1.size }
    }

    /// Resolve every part belonging to the picked (possibly split) file.
    func splitParts(in files: [HFRepoFile], forFirst first: HFRepoFile) -> [HFRepoFile] {
        let name = (first.path as NSString).lastPathComponent
        guard let base = ModelManager.splitBase(of: name) else { return [first] }
        return files
            .filter { ModelManager.splitBase(of: ($0.path as NSString).lastPathComponent) == base }
            .sorted { ($0.path as NSString).lastPathComponent < ($1.path as NSString).lastPathComponent }
    }

    // MARK: Download

    private func startDownload(repo: String, firstFile: String, parts: [HFRepoFile], label: String) {
        if isDownloading {
            NSSound.beep()
            return
        }
        tabView.selectTabViewItem(at: 0)
        logTextView.textStorage?.setAttributedString(NSAttributedString(string: ""))
        progressBar.doubleValue = 0
        progressBar.isHidden = false
        progressLabel.isHidden = false
        logScroll.isHidden = false
        descriptionLabel.isHidden = true
        cancelButton.isHidden = false
        closeButton.isHidden = true
        isDownloading = true
        adjustLayout()
        let label0 = parts.count > 1 ? "\(firstFile) (+\(parts.count - 1) parts)" : firstFile
        progressLabel.stringValue = "Downloading \(label0)…"

        let downloadParts = parts.map { DownloadPart(file: $0.path, expectedSize: $0.size, sha256: $0.sha256) }
        let model = ModelManager.shared
        let session = model.downloadModelParts(
            repo: repo,
            parts: downloadParts,
            logCallback: { [weak self] s in
                guard let self = self else { return }
                let attr = NSAttributedString(string: s, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular),
                    .foregroundColor: NSColor.textColor,
                ])
                self.logTextView.textStorage?.append(attr)
                self.logTextView.scrollToEndOfDocument(nil)
            },
            progressCallback: { [weak self] p in
                guard let self = self else { return }
                self.progressBar.doubleValue = p
                self.progressLabel.stringValue = String(format: "Downloading %@ — %.0f%%", label0, p * 100)
            },
            completion: { [weak self] success in
                guard let self = self else { return }
                let failureStatus = self.activeDownloadTask?.failureStatus
                self.isDownloading = false
                self.activeDownloadTask = nil
                self.progressBar.isHidden = true
                self.cancelButton.isHidden = true
                self.closeButton.isHidden = false
                self.logScroll.isHidden = true
                self.adjustLayout()
                if success {
                    self.progressLabel.stringValue = "Download finished."
                    self.afterDownload(repo: repo, file: firstFile, label: label)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                        guard let self = self else { return }
                        self.progressLabel.isHidden = true
                        self.closeButton.isHidden = true
                        self.adjustLayout()
                    }
                } else {
                    self.progressLabel.stringValue = "Download failed."
                    if let status = failureStatus, [401, 403, 429].contains(status) {
                        HFToken.handleAccessError(status: status, repo: repo, parent: self.window)
                    }
                }
            }
        )
        activeDownloadTask = session
    }

    @objc private func cancelDownload() {
        activeDownloadTask?.cancel()
    }

    private func afterDownload(repo: String, file: String, label: String) {
        let path = ModelManager.shared.modelsDir + "/" + file
        refreshInstalled()
        let alert = NSAlert()
        alert.messageText = "Download complete"
        alert.informativeText = "\(file) was downloaded successfully.\n\nUse this model now?"
        alert.addButton(withTitle: "Use This Model")
        alert.addButton(withTitle: "Not Now")
        if alert.runModal() == .alertFirstButtonReturn {
            do {
                try ModelManager.shared.activateModel(at: path, label: label, repo: repo)
                refreshActive()
                refreshInstalled()
            } catch {
                let a = NSAlert()
                a.messageText = "Could not activate"
                a.informativeText = error.localizedDescription
                a.addButton(withTitle: "OK")
                a.runModal()
            }
        }
    }

    @objc private func closeWindow() {
        closeButton.isHidden = true
        adjustLayout()
        window.close()
    }

    private func adjustLayout() {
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

// MARK: - NSTableView DataSource / Delegate

extension ModelsWindowController: NSTabViewDelegate {
    func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        descriptionLabel?.stringValue = ""
        descriptionLabel?.isHidden = true
    }
}

extension ModelsWindowController: NSTableViewDataSource, NSTableViewDelegate {
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let table = notification.object as? NSTableView else { return }
        let row = table.selectedRow
        if row < 0 {
            descriptionLabel.stringValue = ""
            descriptionLabel.isHidden = true
            return
        }
        switch table.tag {
        case 100:
            let m = browseData[row]
            let source = m.isCommunity ? "Community model  •  " : ""
            descriptionLabel.stringValue = "\(source)Repo: \(m.id)  •  \(m.sizeText)  •  needs \(m.ramText) RAM  •  \(m.description)"
            descriptionLabel.isHidden = false
        case 101:
            let m = searchData[row]
            descriptionLabel.stringValue = "Repo: \(m.id)  •  Downloads: \(m.downloads)"
            descriptionLabel.isHidden = false
        case 102:
            let m = ModelManager.shared.listInstalled()[row]
            descriptionLabel.stringValue = (m.isActive ? "Active  •  " : "") + "\(m.filename)  •  \(ModelsWindowController.formatSize(m.size))"
            descriptionLabel.isHidden = false
        default:
            descriptionLabel.isHidden = true
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        switch tableView.tag {
        case 100: return browseData.count
        case 101: return searchData.count
        case 102: return ModelManager.shared.listInstalled().count
        default: return 0
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = tableColumn?.identifier ?? NSUserInterfaceItemIdentifier("")
        let cellID = NSUserInterfaceItemIdentifier("cell")
        let text: String
        switch tableView.tag {
        case 100:
            let m = browseData[row]
            switch id.rawValue {
            case "name": text = m.displayName
            case "size": text = m.sizeText
            case "ram":  text = m.ramText
            case "desc": text = m.isCommunity ? "Community · \(m.description)" : m.description
            default: text = ""
            }
        case 101:
            let m = searchData[row]
            switch id.rawValue {
            case "id": text = m.id
            case "dl": text = "\(m.downloads)"
            case "mod": text = String(m.lastModified.prefix(10))
            default: text = ""
            }
        case 102:
            let m = ModelManager.shared.listInstalled()[row]
            switch id.rawValue {
            case "active": text = m.isActive ? "✓" : ""
            case "file": text = m.filename
            case "size": text = ModelsWindowController.formatSize(m.size)
            default: text = ""
            }
        default:
            text = ""
        }
        let cell = NSTableCellView()
        let tf = NSTextField(labelWithString: text)
        // Follow the column's width (it used to be a fixed 280 pt, which cut
        // off longer descriptions) and show the full text on hover.
        let colWidth = tableColumn?.width ?? 280
        tf.frame = NSRect(x: 4, y: 2, width: max(20, colWidth - 8), height: 16)
        tf.autoresizingMask = [.width]
        tf.lineBreakMode = .byTruncatingTail
        // Tooltips only where text can be cut off (short columns don't need one,
        // and a tooltip from a neighbouring cell could show up in the wrong place).
        let longColumns: Set<String> = ["name", "desc", "file", "id"]
        tf.toolTip = (longColumns.contains(id.rawValue) && !text.isEmpty) ? text : nil
        tf.font = NSFont.systemFont(ofSize: 11)
        if tableView.tag == 100 && id.rawValue == "ram" && row < browseData.count && browseData[row].exceedsThisMac {
            tf.textColor = .systemOrange
            tf.toolTip = "Needs \(browseData[row].ramText) — more memory than this Mac has."
        }
        if tableView.tag == 102 && id.rawValue == "active" {
            tf.font = NSFont.boldSystemFont(ofSize: 12)
            tf.textColor = .systemGreen
            tf.alignment = .center
        }
        cell.addSubview(tf)
        cell.identifier = cellID
        return cell
    }
}

// MARK: - File Picker

final class FilePickerController: NSObject, NSWindowDelegate {
    private let repo: String
    private let files: [HFRepoFile]
    private let parentWindow: NSWindow
    private let onPick: (HFRepoFile, String) -> Void
    private let onDismiss: () -> Void
    private var panel: NSPanel!
    private var table: NSTableView!

    init(repo: String, files: [HFRepoFile], parentWindow: NSWindow, onPick: @escaping (HFRepoFile, String) -> Void, onDismiss: @escaping () -> Void) {
        self.repo = repo
        self.files = files
        self.parentWindow = parentWindow
        self.onPick = onPick
        self.onDismiss = onDismiss
    }

    func runFloating() {
        let w = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 380),
            styleMask: [.titled, .closable],
            backing: .buffered, defer: false
        )
        w.title = "Pick a file — \(repo)"
        w.level = .floating
        w.isFloatingPanel = true
        w.hidesOnDeactivate = false
        w.center()
        let content = NSView(frame: w.contentView!.bounds)
        content.autoresizingMask = [.width, .height]

        let scroll = NSScrollView(frame: NSRect(x: 12, y: 56, width: 576, height: 280))
        scroll.hasVerticalScroller = true
        scroll.autoresizingMask = [.width, .height]
        scroll.borderType = .bezelBorder
        let t = NSTableView(frame: scroll.bounds)
        t.allowsMultipleSelection = false
        t.allowsEmptySelection = true
        t.rowSizeStyle = .small
        let c1 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
        c1.title = "File"
        c1.width = 360
        t.addTableColumn(c1)
        let c2 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("size"))
        c2.title = "Size"
        c2.width = 80
        t.addTableColumn(c2)
        let c3 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("quant"))
        c3.title = "Quant"
        c3.width = 70
        t.addTableColumn(c3)
        t.dataSource = self
        t.delegate = self
        t.target = self
        t.doubleAction = #selector(rowDoubleClicked)
        scroll.documentView = t
        table = t

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelClicked))
        cancel.bezelStyle = .rounded
        cancel.frame = NSRect(x: 412, y: 16, width: 80, height: 24)
        let download = NSButton(title: "Download", target: self, action: #selector(downloadClicked))
        download.bezelStyle = .rounded
        download.frame = NSRect(x: 500, y: 16, width: 88, height: 24)

        content.addSubview(scroll)
        content.addSubview(cancel)
        content.addSubview(download)
        w.contentView = content
        panel = w
        w.delegate = self
        w.makeKeyAndOrderFront(nil)
    }

    @objc private func cancelClicked() {
        panel?.close()
    }

    @objc private func downloadClicked() {
        let row = table.selectedRow
        guard row >= 0 else {
            NSSound.beep()
            return
        }
        let f = files[row]
        panel?.close()
        onPick(f, f.path)
    }

    @objc private func rowDoubleClicked() {
        downloadClicked()
    }

    func windowWillClose(_ notification: Notification) {
        onDismiss()
    }
}

extension FilePickerController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { files.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = tableColumn?.identifier ?? NSUserInterfaceItemIdentifier("")
        let f = files[row]
        let text: String
        switch id.rawValue {
        case "file": text = f.path
        case "size": text = ModelsWindowController.formatSize(f.size)
        case "quant": text = f.quant
        default: text = ""
        }
        let cell = NSTableCellView()
        let tf = NSTextField(labelWithString: text)
        tf.frame = NSRect(x: 4, y: 2, width: 360, height: 16)
        tf.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        cell.addSubview(tf)
        return cell
    }
}

// MARK: - Helpers

private extension NSObject {
    func also(_ block: (Self) -> Void) -> Self {
        block(self)
        return self
    }
}