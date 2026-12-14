import AppKit
import Foundation

extension ModelsWindowController {
    // MARK: File picker

    func showFilePicker(forRepo repo: String, suggestedLabel: String, suggestedFile: String? = nil, sourceStatus: NSTextField? = nil) {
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
                let files = files.filter { !ModelManager.isHelperFile($0.path) }
                guard !files.isEmpty else {
                    let msg = "No GGUF quantizations found in this repo."
                    if let sourceStatus = sourceStatus { sourceStatus.stringValue = msg }
                    else { self.searchStatus.stringValue = msg }
                    return
                }
                self.presentFilePicker(repo: repo, files: files, suggestedLabel: suggestedLabel, suggestedFile: suggestedFile)
            case .failure(let err):
                let msg = err.errorDescription ?? "Could not load repo."
                if let sourceStatus = sourceStatus { sourceStatus.stringValue = msg }
                else { self.searchStatus.stringValue = msg }
                self.handleHFError(err, repo: repo)
            }
        }
    }

    private func presentFilePicker(repo: String, files: [HFRepoFile], suggestedLabel: String, suggestedFile: String?) {
        guard let parent = window else { return }
        // Collapse split sets into a single row (first part, summed size) for
        // display, but keep the full list to resolve the parts on pick.
        let display = Self.groupedForDisplay(files)
        let picker = FilePickerController(
            repo: repo,
            files: display,
            suggestedFile: suggestedFile,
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

    func startDownload(repo: String, firstFile: String, parts: [HFRepoFile], label: String) {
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

    @objc func cancelDownload() {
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
            ModelRequirements.ensure(modelPath: path) { [weak self] in
                do {
                    try ModelManager.shared.activateModel(at: path, label: label, repo: repo)
                    self?.refreshActive()
                    self?.refreshInstalled()
                } catch {
                    let a = NSAlert()
                    a.messageText = "Could not activate"
                    a.informativeText = error.localizedDescription
                    a.addButton(withTitle: "OK")
                    a.runModal()
                }
            }
        }
    }
}
