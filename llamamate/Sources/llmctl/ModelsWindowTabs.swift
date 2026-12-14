import AppKit
import Foundation

extension ModelsWindowController {
    // MARK: Browse tab

    func buildBrowseTab() -> NSView {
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
    static func shortlist() -> [CuratedModel] {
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
        showFilePicker(forRepo: m.id, suggestedLabel: m.displayName, suggestedFile: m.file)
    }

    @objc private func searchRowDoubleClicked() {
        let row = searchTable.clickedRow
        guard row >= 0 && row < searchData.count else { return }
        let m = searchData[row]
        showFilePicker(forRepo: m.id, suggestedLabel: m.id)
    }

    // MARK: Installed tab

    func buildInstalledTab() -> NSView {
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

    func buildURLTab() -> NSView {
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
}
