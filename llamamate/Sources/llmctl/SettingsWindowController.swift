import AppKit
import Foundation
import Security

final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    var window: NSPanel!

    var profilePopup: NSPopUpButton!
    var nglSlider: NSSlider!
    var nglLabel: NSTextField!
    var contextPopup: NSPopUpButton!
    var faCheckbox: NSButton!
    var cachePopup: NSPopUpButton!
    var cacheHint: NSTextField!
    var threadsField: NSTextField!
    var batchField: NSTextField!
    var portField: NSTextField!
    var lanCheckbox: NSButton!
    var lanWarning: NSTextField!
    var apiKeyField: NSTextField!
    var cacheReuseCheckbox: NSButton!
    var mlockCheckbox: NSButton!
    var threadsBatchField: NSTextField!
    var effortPopup: NSPopUpButton!
    var effortHint: NSTextField!
    var budgetPopup: NSPopUpButton!
    var parallelPopup: NSPopUpButton!
    var mtpPopup: NSPopUpButton!
    var mtpDraftPopup: NSPopUpButton!
    var mtpHint: NSTextField!
    var extraArgsField: NSTextField!
    var tabView: NSTabView!
    var networkTab: NSTabViewItem?
    static let selectedTabKey = "settingsSelectedTab"
    var ramLabel: NSTextField!
    var diagnosticsLabel: NSTextField!
    var usageLabel: NSTextField!
    var applyButton: NSButton!
    private var usageTimer: Timer?
    private let usageMonitor = UsageMonitor()
    private let usageQueue = DispatchQueue(label: "com.llamamate.usage", qos: .utility)
    private var previousContextValue = "8192"
    private var originalHost = "127.0.0.1"

    /// Reasoning effort: (menu title, server.conf value).
    static let effortOptions: [(title: String, value: String)] = [
        ("Default (model decides)", "default"),
        ("Low", "low"),
        ("Medium", "medium"),
        ("High", "high"),
        ("Extra high", "xhigh"),
    ]

    /// Thinking token limit: (menu title, server.conf value). "" = unlimited.
    static let budgetOptions: [(title: String, value: String)] = [
        ("Unlimited", ""),
        ("Off (no thinking)", "0"),
        ("512 tokens", "512"),
        ("1024 tokens", "1024"),
        ("2048 tokens", "2048"),
        ("4096 tokens", "4096"),
        ("8192 tokens", "8192"),
    ]

    /// Parallel request slots: (menu title, server.conf value).
    /// Empty in server.conf means 1 (the default); "0" = llama.cpp auto.
    static let parallelOptions: [(title: String, value: String)] = [
        ("1 — single user (default)", "1"),
        ("Auto (llama.cpp decides)", "0"),
        ("2", "2"),
        ("4", "4"),
    ]

    /// MTP speculative decoding: (menu title, server.conf value).
    static let mtpOptions: [(title: String, value: String)] = [
        ("Auto (if model supports it)", "auto"),
        ("Off", "off"),
    ]

    static let mtpDraftValues = ["2", "3", "4", "5", "6"]

    static let standardContextValues = [
        "2048",
        "4096",
        "8192",
        "16384",
        "32768",
        "65536",
        "131072",
        "262144"
    ]

    private override init() { super.init() }

    func showWindow() {
        if window == nil { buildWindow() }
        show(ServerManager.shared.config)
        extraArgsField.stringValue = ConfigManager.shared.readExtraArgs()
        updateUsage()
        usageTimer?.invalidate()
        usageTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateUsage()
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: Settings ⇄ controls

    /// Shows `c` in the controls.
    func show(_ c: ServerConfig) {
        profilePopup.selectValue(c.profile, customTitle: nil, fallback: "balanced")

        // Model
        let ngl = Int(c.ngl) ?? 99
        nglSlider.doubleValue = Double(ngl)
        nglLabel.stringValue = ngl >= 99 ? "99 (All)" : c.ngl
        selectContext(c.context)
        faCheckbox.state = c.fa == "1" ? .on : .off
        if cachePopup.itemTitles.contains(c.ctk) { cachePopup.selectItem(withTitle: c.ctk) }
        applyFaCacheGuard()

        // Performance
        threadsField.stringValue = c.threads == "0" ? "" : c.threads
        batchField.stringValue = c.batchSize == "2048" ? "" : c.batchSize
        threadsBatchField.stringValue = c.threadsBatch
        cacheReuseCheckbox.state = c.cacheReuse != "0" ? .on : .off
        mlockCheckbox.state = c.mlock == "1" ? .on : .off
        parallelPopup.selectValue(c.parallel.isEmpty ? "1" : c.parallel, customTitle: numeric(c.parallel), fallback: "1")
        mtpPopup.selectValue(c.mtp, customTitle: nil, fallback: "auto")
        mtpDraftPopup.selectValue(c.mtpDraft, customTitle: numeric(c.mtpDraft), fallback: "4")
        updateMtpControls()

        // Network
        portField.stringValue = c.port
        showHost(c.host)
        apiKeyField.stringValue = c.apiKey
        updateLanWarning()

        // Advanced
        effortPopup.selectValue(c.reasoningEffort,
                                customTitle: ["minimal", "max"].contains(c.reasoningEffort) ? c.reasoningEffort.capitalized : nil,
                                fallback: "default")
        updateEffortControls()
        budgetPopup.selectValue(c.reasoningBudget, customTitle: numeric(c.reasoningBudget).map { "\($0) tokens" }, fallback: "")

        updateRamEstimate()
    }

    /// The saved settings with everything that has a control taken from it.
    private func formConfig() -> ServerConfig {
        var c = ConfigManager.shared.read()
        c.profile = profilePopup.selectedValue ?? "balanced"

        c.ngl = String(Int(nglSlider.doubleValue))
        c.context = currentContext()
        c.fa = faCheckbox.state == .on ? "1" : "0"
        // A quantized KV cache requires flash attention on Metal.
        c.ctk = c.fa == "1" ? currentCtk() : "f16"
        c.ctv = c.ctk

        c.threads = text(threadsField, ifEmpty: "0")
        c.batchSize = text(batchField, ifEmpty: "2048")
        c.threadsBatch = text(threadsBatchField)
        c.cacheReuse = cacheReuseCheckbox.state == .on ? "256" : "0"
        c.mlock = mlockCheckbox.state == .on ? "1" : "0"
        c.parallel = parallelPopup.selectedValue ?? ""
        c.mtp = mtpPopup.selectedValue ?? "auto"
        c.mtpDraft = mtpDraftPopup.selectedValue ?? "4"

        c.port = text(portField, ifEmpty: "8080")
        c.host = currentHost()
        c.apiKey = text(apiKeyField)

        c.reasoningEffort = effortPopup.selectedValue ?? "default"
        c.reasoningBudget = budgetPopup.selectedValue ?? ""
        return c
    }

    func text(_ field: NSTextField, ifEmpty fallback: String = "") -> String {
        let t = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? fallback : t
    }

    /// `value` if it is a whole number, else nil.
    private func numeric(_ value: String) -> String? {
        !value.isEmpty && value.allSatisfy { $0.isNumber } ? value : nil
    }

    /// Selects a context size, adding it to the list if it is not a standard one.
    private func selectContext(_ value: String) {
        guard !value.isEmpty else { return }
        if !contextPopup.itemTitles.contains(value) {
            let customIdx = contextPopup.indexOfItem(withTitle: "Custom…")
            let insertIdx = customIdx > 0 ? customIdx - 1 : max(0, contextPopup.numberOfItems - 2)
            contextPopup.insertItem(withTitle: value, at: insertIdx)
        }
        contextPopup.selectItem(withTitle: value)
        previousContextValue = value
    }

    /// Shows the bind address without changing it.
    private func showHost(_ host: String) {
        originalHost = host
        // A custom host: don't offer to flip it; Apply keeps it.
        let isCustom = !["0.0.0.0", "127.0.0.1", "localhost", ""].contains(host)
        lanCheckbox.state = host == "0.0.0.0" ? .on : .off
        lanCheckbox.isEnabled = !isCustom
        lanCheckbox.title = isCustom ? "Custom host: \(host)" : "Allow access from local network"
        lanCheckbox.toolTip = isCustom
            ? "server.conf sets a custom host (\(host)); it is left unchanged."
            : "Off: the server binds 127.0.0.1 (this Mac only). On: it binds 0.0.0.0 and is reachable from other devices on your network."
    }

    private func currentCtk() -> String {
        cachePopup.titleOfSelectedItem ?? "f16"
    }

    private func currentContext() -> String {
        guard let title = contextPopup.titleOfSelectedItem, title != "Custom…" else {
            return previousContextValue
        }
        return title
    }

    // MARK: Profile presets & controls

    @objc func profileChanged(_ sender: NSPopUpButton) {
        // Other edits in the window are kept; nothing is saved until Apply.
        var c = formConfig()
        c.applyProfile(sender.selectedValue ?? "balanced",
                       appleSilicon: ServerManager.isAppleSilicon(),
                       performanceCores: ServerManager.perfLevelCores())
        show(c)
    }

    @objc func nglChanged(_ sender: NSSlider) {
        let v = Int(sender.doubleValue)
        nglLabel.stringValue = (v >= 99) ? "99 (All)" : String(v)
        updateRamEstimate()
    }

    @objc func checkboxChanged(_ sender: NSButton) {
        applyFaCacheGuard()
        updateRamEstimate()
    }

    /// Enforces the Metal constraint that a quantized KV cache (q8_0/q4_0)
    /// requires Flash Attention. When FA is off, the quantized options are
    /// disabled and the selection is forced to f16.
    private func applyFaCacheGuard() {
        let faOn = faCheckbox.state == .on
        for item in cachePopup.itemArray where item.title == "q8_0" || item.title == "q4_0" {
            item.isEnabled = faOn
        }
        if !faOn {
            if cachePopup.titleOfSelectedItem != "f16" {
                cachePopup.selectItem(withTitle: "f16")
            }
            cacheHint.stringValue = "Quantized KV cache requires Flash Attention"
            cacheHint.textColor = .systemOrange
        } else {
            cacheHint.stringValue = "quant type (saves RAM)"
            cacheHint.textColor = .secondaryLabelColor
        }
    }

    @objc func contextChanged(_ sender: NSPopUpButton) {
        if sender.titleOfSelectedItem == "Custom…" {
            promptCustomContext()
        } else if let title = sender.titleOfSelectedItem {
            previousContextValue = title
        }
        updateRamEstimate()
    }

    @objc func cacheChanged(_ sender: NSPopUpButton) {
        updateRamEstimate()
    }

    // MARK: Network / API key

    @objc func lanChanged(_ sender: NSButton) {
        updateLanWarning()
    }

    @objc func apiKeyEdited(_ sender: NSTextField) {
        updateLanWarning()
    }

    @objc func generateApiKey(_ sender: NSButton) {
        var bytes = [UInt8](repeating: 0, count: 16)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess {
            apiKeyField.stringValue = bytes.map { String(format: "%02x", $0) }.joined()
            updateLanWarning()
        }
    }

    private func currentHost() -> String {
        // A disabled checkbox means the config holds a custom host we preserve.
        if !lanCheckbox.isEnabled { return originalHost }
        return lanCheckbox.state == .on ? "0.0.0.0" : "127.0.0.1"
    }

    @objc func mtpChanged(_ sender: NSPopUpButton) {
        updateMtpControls()
    }

    /// Shows whether the active model has MTP heads and enables the draft
    /// selector only when MTP will actually be used.
    private func updateMtpControls() {
        let hasMTP = GGUFInfo.read(path: ServerManager.shared.config.modelPath)?.supportsMTP == true
        mtpHint.stringValue = hasMTP ? "✓ model has MTP" : "no MTP heads"
        mtpHint.textColor = hasMTP ? .systemGreen : .secondaryLabelColor
        mtpDraftPopup.isEnabled = hasMTP && mtpPopup.selectedValue != "off"
    }

    /// Greys out effort levels the active model rejects. A saved level that
    /// isn't accepted stays selected; the start script uses the nearest one.
    func updateEffortControls() {
        let accepted = GGUFInfo.read(path: ServerManager.shared.config.modelPath)?.reasoningEfforts ?? []
        for item in effortPopup.itemArray {
            let value = item.representedObject as? String ?? ""
            item.isEnabled = accepted.isEmpty || value == "default" || accepted.contains(value)
        }
        let shown = accepted.filter { $0 != "off" && $0 != "none" }
        effortHint.stringValue = shown.isEmpty ? "models with effort levels" : "model: " + shown.joined(separator: ", ")
    }

    private func updateLanWarning() {
        let warn = lanCheckbox.state == .on && text(apiKeyField).isEmpty
        lanWarning.stringValue = warn
            ? "⚠️  LAN access is on without an API key — anyone on your network can use the server. Click Generate."
            : ""
        // Visible from the other tabs too.
        networkTab?.label = warn ? "Network ⚠︎" : "Network"
    }

    private func promptCustomContext() {
        let alert = NSAlert()
        alert.messageText = "Custom Context Size"
        alert.informativeText = "Enter context length in tokens (e.g. 65536, 131072, 262144):"
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        input.placeholderString = "e.g. 262144"
        input.stringValue = previousContextValue
        alert.accessoryView = input
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = input

        if alert.runModal() == .alertFirstButtonReturn {
            let trimmed = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if let num = Int(trimmed), num >= 512 {
                selectContext(String(num))
                updateRamEstimate()
                return
            }
        }
        contextPopup.selectItem(withTitle: previousContextValue)
        updateRamEstimate()
    }

    // MARK: RAM estimate

    private func updateRamEstimate() {
        let context = Int(currentContext()) ?? 8192
        guard let e = RamEstimate(modelPath: ServerManager.shared.config.modelPath,
                                  context: context, cacheType: currentCtk()) else {
            ramLabel.stringValue = "No active model detected. Set a model in the Models window first."
            ramLabel.textColor = .secondaryLabelColor
            return
        }
        let neededGB = e.neededGB
        let availGB = RamEstimate.availableGB
        let suffix = e.isApproximate ? " (approx.)" : ""
        var ctxWarn = ""
        if let mc = e.modelContext, context > mc {
            ctxWarn = String(format: "\n⚠︎ Context %d is above this model's trained limit (%d) — answers may get worse.", context, mc)
        }

        var notes: [String] = []
        if e.onDiskGB > 0 { notes.append(String(format: "%.1f GB more stays on disk.", e.onDiskGB)) }
        if let roomier = RamEstimate.roomierContext(than: context, options: Self.standardContextValues.compactMap { Int($0) },
                                                    modelPath: ServerManager.shared.config.modelPath,
                                                    cacheType: currentCtk(), availableGB: availGB) {
            notes.append("There is room for a longer context: up to \(roomier).")
        }
        let hint = notes.isEmpty ? "" : "\n" + notes.joined(separator: " ")

        if neededGB > availGB {
            ramLabel.stringValue = String(format: "⚠️  ~%.1f GB needed, %.0f GB available — may crash or swap!%@%@", neededGB, availGB, suffix, ctxWarn)
            ramLabel.textColor = .systemRed
        } else if neededGB > availGB * 0.8 {
            ramLabel.stringValue = String(format: "⚠️  ~%.1f GB needed, %.0f GB available — close other apps%@%@", neededGB, availGB, suffix, ctxWarn)
            ramLabel.textColor = .systemOrange
        } else {
            ramLabel.stringValue = String(format: "%.1f GB model + %.1f GB ctx ≈ %.1f GB needed, %.0f GB available ✓%@%@%@", e.modelGB, e.contextGB, neededGB, availGB, suffix, ctxWarn, hint)
            ramLabel.textColor = ctxWarn.isEmpty ? .secondaryLabelColor : .systemOrange
        }
    }

    // MARK: Actions

    /// Field must be empty (→ caller's default/auto) or all digits.
    private func validateNumericField(_ value: String, name: String, range: ClosedRange<Int>? = nil) -> Bool {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.isEmpty { return true }
        guard v.allSatisfy({ $0.isNumber }), let n = Int(v) else {
            showInvalid(name, "must be a whole number.")
            return false
        }
        if let range = range, !range.contains(n) {
            showInvalid(name, "must be between \(range.lowerBound) and \(range.upperBound).")
            return false
        }
        return true
    }

    private func showInvalid(_ name: String, _ why: String) {
        let alert = NSAlert()
        alert.messageText = "Invalid \(name)"
        alert.informativeText = "\(name) \(why) The settings were not saved."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    @objc func applyClicked() {
        // Validate numeric fields before writing anything (server.conf is
        // sourced, so only digits are allowed through).
        guard validateNumericField(threadsField.stringValue, name: "Threads"),
              validateNumericField(batchField.stringValue, name: "Batch"),
              validateNumericField(threadsBatchField.stringValue, name: "Batch threads"),
              validateNumericField(portField.stringValue, name: "Port", range: 1024...65535),
              validateNumericField(currentContext(), name: "Context")
        else { return }

        // Extra flags must start with a flag ("-x" / "--xyz"); values follow.
        let extraArgs = extraArgsField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extraArgs.isEmpty && !extraArgs.hasPrefix("-") {
            showInvalid("Extra flags", "must start with a llama-server flag, for example \"-np 1\".")
            return
        }

        do {
            // Written first so the restart below picks the new flags up.
            let extraChanged = try ConfigManager.shared.writeExtraArgs(extraArgs)
            try ConfigManager.shared.apply(formConfig(), forceRestart: extraChanged)
            window.close()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not save settings"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    @objc func cancelClicked() {
        window.close()
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        usageTimer?.invalidate()
        usageTimer = nil
        if let item = tabView?.selectedTabViewItem {
            UserDefaults.standard.set(tabView.indexOfTabViewItem(item), forKey: SettingsWindowController.selectedTabKey)
        }
    }

    private func updateUsage() {
        usageQueue.async { [weak self] in
            guard let text = self?.usageMonitor.summary() else { return }
            DispatchQueue.main.async { self?.usageLabel.stringValue = text }
        }
    }
}
