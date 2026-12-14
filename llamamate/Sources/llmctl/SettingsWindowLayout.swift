import AppKit

/// Builds the settings window. Values are filled in by `show(_:)`.
extension SettingsWindowController {
    private var rowStep: CGFloat { 36 }
    private var cx: CGFloat { 124 }   // controls column inside a tab

    // MARK: Window

    func buildWindow() {
        let width: CGFloat = 540
        let height: CGFloat = 600
        let w = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable],
            backing: .buffered, defer: false
        )
        w.title = "Server Settings"
        w.isFloatingPanel = true
        w.hidesOnDeactivate = false
        w.delegate = self
        w.center()

        let content = NSView(frame: w.contentView!.bounds)
        content.autoresizingMask = [.width, .height]

        // ── Header + profile (the preset spans several tabs) ──
        var y: CGFloat = height - 36
        let header = NSTextField(labelWithString: "Server Configuration")
        header.font = NSFont.boldSystemFont(ofSize: 13)
        header.frame = NSRect(x: 16, y: y, width: width - 32, height: 18)
        content.addSubview(header)
        y -= 34

        addLabel("Profile:", x: 16, y: y - 2, width: 110, to: content)
        profilePopup = NSPopUpButton(frame: NSRect(x: 130, y: y, width: 200, height: 24))
        profilePopup.setOptions(ServerConfig.profiles.map { ($0.capitalized, $0) })
        profilePopup.toolTip = "Preset combinations of GPU layers, flash attention and KV cache quantization."
        profilePopup.target = self
        profilePopup.action = #selector(profileChanged(_:))
        content.addSubview(profilePopup)
        addHint("GPU layers, flash attn, KV cache", x: 340, y: y, to: content)

        // ── Tabs ──
        let bottomPanelTop: CGFloat = 168
        let tabTop = y - 10
        tabView = NSTabView(frame: NSRect(x: 12, y: bottomPanelTop, width: width - 24, height: tabTop - bottomPanelTop))
        tabView.autoresizingMask = [.width, .height]
        content.addSubview(tabView)

        for (label, view) in [("Model", makeModelTab()), ("Performance", makePerformanceTab()), ("Network", makeNetworkTab()), ("Advanced", makeAdvancedTab())] {
            let item = NSTabViewItem(identifier: label)
            item.label = label
            item.view = view
            tabView.addTabViewItem(item)
            if label == "Network" { networkTab = item }
        }
        let savedTab = UserDefaults.standard.integer(forKey: SettingsWindowController.selectedTabKey)
        if savedTab >= 0 && savedTab < tabView.numberOfTabViewItems {
            tabView.selectTabViewItem(at: savedTab)
        }

        // ── Bottom panel: visible from every tab ──
        let sep = separator(frame: NSRect(x: 16, y: bottomPanelTop - 8, width: width - 32, height: 1))
        content.addSubview(sep)

        ramLabel = NSTextField(wrappingLabelWithString: "")
        // Two lines: the estimate, plus an optional context warning below it.
        ramLabel.frame = NSRect(x: 16, y: 114, width: width - 32, height: 40)
        ramLabel.font = NSFont.systemFont(ofSize: 11)
        content.addSubview(ramLabel)

        diagnosticsLabel = NSTextField(wrappingLabelWithString: UsageMonitor.systemDescription())
        diagnosticsLabel.frame = NSRect(x: 16, y: 90, width: width - 32, height: 18)
        diagnosticsLabel.font = NSFont.systemFont(ofSize: 11)
        diagnosticsLabel.textColor = .secondaryLabelColor
        content.addSubview(diagnosticsLabel)

        usageLabel = NSTextField(wrappingLabelWithString: "Gathering usage…")
        usageLabel.frame = NSRect(x: 16, y: 52, width: width - 32, height: 34)
        usageLabel.font = NSFont.systemFont(ofSize: 11)
        usageLabel.textColor = .secondaryLabelColor
        content.addSubview(usageLabel)

        // ── Buttons ──
        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancelClicked))
        cancelButton.bezelStyle = .rounded
        cancelButton.frame = NSRect(x: width - 16 - 130 - 8 - 80, y: 14, width: 80, height: 24)
        cancelButton.autoresizingMask = [.minXMargin, .maxYMargin]
        cancelButton.toolTip = "Close without saving changes."
        content.addSubview(cancelButton)

        applyButton = NSButton(title: "Apply & Restart", target: self, action: #selector(applyClicked))
        applyButton.bezelStyle = .rounded
        applyButton.keyEquivalent = "\r"
        applyButton.frame = NSRect(x: width - 16 - 130, y: 14, width: 130, height: 24)
        applyButton.autoresizingMask = [.minXMargin, .maxYMargin]
        applyButton.toolTip = "Save settings and restart the server if anything changed."
        content.addSubview(applyButton)

        w.contentView = content
        window = w
    }

    // MARK: Tabs

    private func makeModelTab() -> NSView {
        let view = FlippedView()
        var ty: CGFloat = 16
        rowLabel("GPU layers:", y: ty, in: view)
        nglSlider = NSSlider(frame: NSRect(x: cx, y: ty, width: 250, height: 24))
        nglSlider.minValue = 0
        nglSlider.maxValue = 99
        nglSlider.numberOfTickMarks = 100
        nglSlider.allowsTickMarkValuesOnly = false
        nglSlider.toolTip = "Number of transformer layers offloaded to the GPU. 99 = maximum GPU acceleration (all layers on Metal). 0 = CPU only."
        nglSlider.target = self
        nglSlider.action = #selector(nglChanged(_:))
        view.addSubview(nglSlider)
        nglLabel = NSTextField(labelWithString: "99")
        nglLabel.frame = NSRect(x: cx + 258, y: ty + 3, width: 90, height: 18)
        nglLabel.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        nglLabel.alignment = .left
        nglLabel.toolTip = "Current GPU layers value (99 = all layers on Metal GPU)."
        view.addSubview(nglLabel)
        ty += rowStep

        rowLabel("Context:", y: ty, in: view)
        contextPopup = NSPopUpButton(frame: NSRect(x: cx, y: ty, width: 150, height: 24))
        contextPopup.addItems(withTitles: SettingsWindowController.standardContextValues)
        contextPopup.menu?.addItem(NSMenuItem.separator())
        contextPopup.addItem(withTitle: "Custom…")
        contextPopup.target = self
        contextPopup.action = #selector(contextChanged(_:))
        contextPopup.toolTip = "Maximum number of tokens the model can keep in memory. Larger context uses more RAM."
        view.addSubview(contextPopup)
        rowHint("tokens", x: cx + 160, y: ty, in: view)
        ty += rowStep

        rowLabel("Flash attn:", y: ty, in: view)
        faCheckbox = NSButton(checkboxWithTitle: "Enabled (faster inference)", target: self, action: #selector(checkboxChanged(_:)))
        faCheckbox.frame = NSRect(x: cx, y: ty + 1, width: 260, height: 22)
        faCheckbox.toolTip = "Flash Attention speeds up inference on most models. Leave enabled unless the model crashes."
        view.addSubview(faCheckbox)
        ty += rowStep

        rowLabel("KV cache:", y: ty, in: view)
        cachePopup = NSPopUpButton(frame: NSRect(x: cx, y: ty, width: 150, height: 24))
        cachePopup.addItems(withTitles: ["f16", "q8_0", "q4_0"])
        cachePopup.autoenablesItems = false
        cachePopup.target = self
        cachePopup.action = #selector(cacheChanged(_:))
        cachePopup.toolTip = "Quantization of the key/value cache. Lower precision = less RAM, but may reduce quality. Quantized types require Flash Attention."
        view.addSubview(cachePopup)
        cacheHint = rowHint("quant type (saves RAM)", x: cx + 160, y: ty, in: view, width: 230)
        return view
    }

    private func makePerformanceTab() -> NSView {
        let view = FlippedView()
        var ty: CGFloat = 16
        rowLabel("Threads:", y: ty, in: view)
        threadsField = NSTextField(frame: NSRect(x: cx, y: ty + 1, width: 80, height: 22))
        threadsField.placeholderString = "0"
        threadsField.toolTip = "CPU threads used for generation. 0 = auto: llama.cpp picks the performance cores."
        view.addSubview(threadsField)
        let pcores = ServerManager.perfLevelCores()
        rowHint(pcores > 0 ? "0 = auto (\(pcores) P-cores detected)" : "0 = auto", x: cx + 90, y: ty, in: view, width: 260)
        ty += rowStep

        rowLabel("Batch:", y: ty, in: view)
        batchField = NSTextField(frame: NSRect(x: cx, y: ty + 1, width: 80, height: 22))
        batchField.placeholderString = "2048"
        batchField.toolTip = "Number of tokens processed per logical batch. 2048 is recommended for Apple Silicon Metal."
        view.addSubview(batchField)
        rowHint("tokens (2048 rec. for Metal)", x: cx + 90, y: ty, in: view, width: 260)
        ty += rowStep

        rowLabel("Batch threads:", y: ty, in: view)
        threadsBatchField = NSTextField(frame: NSRect(x: cx, y: ty + 1, width: 80, height: 22))
        threadsBatchField.placeholderString = "auto"
        threadsBatchField.toolTip = "Threads for prompt/batch processing (-tb). Empty = auto. Modest effect with full GPU offload."
        view.addSubview(threadsBatchField)
        rowHint("empty = auto", x: cx + 90, y: ty, in: view)
        ty += rowStep

        rowLabel("Speed:", y: ty, in: view)
        cacheReuseCheckbox = NSButton(checkboxWithTitle: "Faster regenerate / chat (cache reuse)", target: nil, action: nil)
        cacheReuseCheckbox.frame = NSRect(x: cx, y: ty + 1, width: 340, height: 22)
        cacheReuseCheckbox.toolTip = "Reuse the KV cache across requests with a common prefix (--cache-reuse 256). Speeds up multi-turn chat and regenerate."
        view.addSubview(cacheReuseCheckbox)
        ty += 28
        mlockCheckbox = NSButton(checkboxWithTitle: "Keep model in RAM (mlock)", target: nil, action: nil)
        mlockCheckbox.frame = NSRect(x: cx, y: ty + 1, width: 340, height: 22)
        mlockCheckbox.toolTip = "Keeps the model in RAM (no swapping). Only if you have free RAM for the whole model; limited effect with full GPU offload."
        view.addSubview(mlockCheckbox)
        ty += rowStep

        rowLabel("Parallel:", y: ty, in: view)
        parallelPopup = NSPopUpButton(frame: NSRect(x: cx, y: ty, width: 200, height: 24))
        parallelPopup.setOptions(Self.parallelOptions)
        parallelPopup.toolTip = "How many requests the server handles at once (-np). 1 (default) is fastest for a single user and uses the least memory, especially with MTP; extra requests wait their turn. Choose more, or Auto (llama.cpp decides, usually 4), if several apps or people use the server at the same time (e.g. Open WebUI generates titles in parallel)."
        view.addSubview(parallelPopup)
        rowHint("requests at once", x: cx + 210, y: ty, in: view, width: 150)
        ty += rowStep

        rowLabel("MTP:", y: ty, in: view)
        mtpPopup = NSPopUpButton(frame: NSRect(x: cx, y: ty, width: 200, height: 24))
        mtpPopup.setOptions(Self.mtpOptions)
        mtpPopup.target = self
        mtpPopup.action = #selector(mtpChanged(_:))
        mtpPopup.toolTip = "Multi-token prediction: models that ship MTP heads can draft several tokens per step (--spec-type draft-mtp), often ~2x faster generation. The main model checks every draft, so output quality is unchanged."
        view.addSubview(mtpPopup)
        mtpDraftPopup = NSPopUpButton(frame: NSRect(x: cx + 208, y: ty, width: 60, height: 24))
        mtpDraftPopup.setOptions(Self.mtpDraftValues.map { ($0, $0) })
        mtpDraftPopup.toolTip = "Draft tokens per step (--spec-draft-n-max). 4 is a good default; more can be slower when drafts get rejected."
        view.addSubview(mtpDraftPopup)
        mtpHint = rowHint("", x: cx + 274, y: ty, in: view, width: 110)
        return view
    }

    private func makeNetworkTab() -> NSView {
        let view = FlippedView()
        var ty: CGFloat = 16
        rowLabel("Port:", y: ty, in: view)
        portField = NSTextField(frame: NSRect(x: cx, y: ty + 1, width: 100, height: 22))
        portField.placeholderString = "8080"
        portField.toolTip = "TCP port for the llama-server HTTP API and WebUI."
        view.addSubview(portField)
        ty += rowStep

        rowLabel("Network:", y: ty, in: view)
        lanCheckbox = NSButton(checkboxWithTitle: "Allow access from local network",
                               target: self, action: #selector(lanChanged(_:)))
        lanCheckbox.frame = NSRect(x: cx, y: ty + 1, width: 340, height: 22)
        lanCheckbox.toolTip = "Off: the server binds 127.0.0.1 (this Mac only). On: it binds 0.0.0.0 and is reachable from other devices on your network."
        view.addSubview(lanCheckbox)
        ty += 26
        lanWarning = NSTextField(wrappingLabelWithString: "")
        lanWarning.frame = NSRect(x: cx, y: ty, width: 370, height: 30)
        lanWarning.font = NSFont.systemFont(ofSize: 10)
        lanWarning.textColor = .systemOrange
        view.addSubview(lanWarning)
        ty += 40

        rowLabel("API key:", y: ty, in: view)
        apiKeyField = NSTextField(frame: NSRect(x: cx, y: ty + 1, width: 250, height: 22))
        apiKeyField.placeholderString = "none (open access)"
        apiKeyField.toolTip = "Optional bearer token required for API requests. The /health endpoint stays open so status checks keep working."
        apiKeyField.target = self
        apiKeyField.action = #selector(apiKeyEdited)
        view.addSubview(apiKeyField)
        let genBtn = NSButton(title: "Generate", target: self, action: #selector(generateApiKey))
        genBtn.bezelStyle = .rounded
        genBtn.frame = NSRect(x: cx + 258, y: ty, width: 100, height: 24)
        genBtn.toolTip = "Generate a random 32-character key."
        view.addSubview(genBtn)
        ty += 28
        rowHint("Clients send it as:  Authorization: Bearer <key>", x: cx, y: ty, in: view, width: 370)
        return view
    }

    private func makeAdvancedTab() -> NSView {
        let view = FlippedView()
        var ty: CGFloat = 16
        rowLabel("Reasoning:", y: ty, in: view)
        effortPopup = NSPopUpButton(frame: NSRect(x: cx, y: ty, width: 200, height: 24))
        effortPopup.setOptions(Self.effortOptions)
        effortPopup.toolTip = "Reasoning effort passed to the model's chat template (--reasoning-effort). Only models trained with effort levels use it (e.g. gpt-oss, Qwen 4); others ignore it — use Thinking limit for those. Levels the active model does not accept are greyed out."
        view.addSubview(effortPopup)
        effortPopup.autoenablesItems = false   // see updateEffortControls()
        effortHint = rowHint("models with effort levels", x: cx + 210, y: ty, in: view, width: 170)
        ty += rowStep

        rowLabel("Thinking limit:", y: ty, in: view)
        budgetPopup = NSPopUpButton(frame: NSRect(x: cx, y: ty, width: 200, height: 24))
        budgetPopup.setOptions(Self.budgetOptions)
        budgetPopup.toolTip = "Maximum tokens a thinking model may spend reasoning before it must answer (--reasoning-budget). Works for Qwen3, DeepSeek-R1 and other thinking models. Off = answer without thinking."
        view.addSubview(budgetPopup)
        rowHint("any thinking model", x: cx + 210, y: ty, in: view, width: 170)
        ty += rowStep

        rowLabel("Extra flags:", y: ty, in: view)
        extraArgsField = NSTextField(frame: NSRect(x: cx, y: ty + 1, width: 370, height: 22))
        extraArgsField.placeholderString = "e.g. -np 1 --spec-type draft-mtp"
        extraArgsField.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        extraArgsField.toolTip = "Additional llama-server flags, appended last (EXTRA_ARGS). Space-separated; values with spaces are not supported. Saved in ~/.config/llama/server.local.conf, which LlamaMate never overwrites, so they survive updates. An unknown flag stops the server — check View Server Logs…"
        view.addSubview(extraArgsField)
        ty += 26
        rowHint("Kept across updates (server.local.conf). Unknown flags stop the server.", x: cx, y: ty, in: view, width: 370)
        return view
    }

    // MARK: Tab layout helpers (tab views are flipped: y grows downwards)

    private func rowLabel(_ text: String, y: CGFloat, in view: NSView) {
        let lbl = NSTextField(labelWithString: text)
        lbl.frame = NSRect(x: 4, y: y + 3, width: 112, height: 18)
        lbl.font = NSFont.systemFont(ofSize: 12)
        lbl.alignment = .right
        view.addSubview(lbl)
    }

    @discardableResult
    private func rowHint(_ text: String, x: CGFloat, y: CGFloat, in view: NSView, width: CGFloat = 200) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.frame = NSRect(x: x, y: y + 4, width: width, height: 18)
        lbl.font = NSFont.systemFont(ofSize: 11)
        lbl.textColor = .secondaryLabelColor
        lbl.lineBreakMode = .byTruncatingTail
        view.addSubview(lbl)
        return lbl
    }

    // MARK: Helpers

    private func addLabel(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, to view: NSView) {
        let lbl = NSTextField(labelWithString: text)
        lbl.frame = NSRect(x: x, y: y, width: width, height: 18)
        lbl.font = NSFont.systemFont(ofSize: 12)
        lbl.alignment = .right
        view.addSubview(lbl)
    }

    private func addHint(_ text: String, x: CGFloat, y: CGFloat, to view: NSView) {
        let lbl = NSTextField(labelWithString: text)
        lbl.frame = NSRect(x: x, y: y + 2, width: 200, height: 18)
        lbl.font = NSFont.systemFont(ofSize: 11)
        lbl.textColor = .secondaryLabelColor
        view.addSubview(lbl)
    }

    func separator(frame: NSRect) -> NSView {
        let v = NSView(frame: frame)
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.separatorColor.cgColor
        return v
    }
}

/// Plain view with a top-left origin, so tab rows can be laid out from the top.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

extension NSPopUpButton {
    /// Replaces the items. Each item remembers the server.conf value it stands for.
    func setOptions(_ options: [(title: String, value: String)]) {
        removeAllItems()
        for option in options {
            addItem(withTitle: option.title)
            lastItem?.representedObject = option.value
        }
    }

    var selectedValue: String? { selectedItem?.representedObject as? String }

    /// Selects the item for `value`. A value that is not in the list (set by
    /// hand in server.conf) gets its own item titled `customTitle`, so Apply
    /// never changes it silently; with no title, `fallback` is selected.
    func selectValue(_ value: String, customTitle: String?, fallback: String) {
        for item in itemArray where item.tag == Self.customItemTag { menu?.removeItem(item) }
        func item(for value: String) -> NSMenuItem? {
            itemArray.first { $0.representedObject as? String == value }
        }
        if let match = item(for: value) {
            select(match)
        } else if let title = customTitle {
            addItem(withTitle: title)
            lastItem?.representedObject = value
            lastItem?.tag = Self.customItemTag
            select(lastItem)
        } else {
            select(item(for: fallback))
        }
    }

    private static let customItemTag = 1
}
