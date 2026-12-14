import AppKit
import Foundation

final class FilePickerController: NSObject, NSWindowDelegate {
    private let repo: String
    private let files: [HFRepoFile]
    private let suggestedFile: String?
    private let parentWindow: NSWindow
    private let onPick: (HFRepoFile, String) -> Void
    private let onDismiss: () -> Void
    private var panel: NSPanel!
    private var table: NSTableView!

    init(repo: String, files: [HFRepoFile], suggestedFile: String? = nil, parentWindow: NSWindow, onPick: @escaping (HFRepoFile, String) -> Void, onDismiss: @escaping () -> Void) {
        self.repo = repo
        self.files = files
        self.suggestedFile = suggestedFile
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

        // Preselect the file the shortlist picked for this Mac's memory.
        if let row = files.firstIndex(where: { $0.path == suggestedFile }) {
            t.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            DispatchQueue.main.async { t.scrollRowToVisible(row) }
            let note = NSTextField(labelWithString: "Selected: the best fit for this Mac's memory.")
            note.font = NSFont.systemFont(ofSize: 11)
            note.textColor = .secondaryLabelColor
            note.frame = NSRect(x: 14, y: 20, width: 380, height: 16)
            content.addSubview(note)
        }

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
