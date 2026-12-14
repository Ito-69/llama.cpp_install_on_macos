import AppKit
import Foundation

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
