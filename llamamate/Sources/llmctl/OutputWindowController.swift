import AppKit
import Foundation

final class OutputWindowController: NSObject, NSWindowDelegate {
    private let window: NSPanel
    private let textView: NSTextView
    private let applyButton: NSButton
    private let closeButton: NSButton
    private let progress: NSProgressIndicator
    private var onFinish: ((Bool) -> Void)?

    init(title: String, showApplyInitially: Bool) {
        let win = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 460),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false
        )
        win.title = title
        win.isFloatingPanel = true
        win.hidesOnDeactivate = false

        let content = NSView(frame: win.contentView!.bounds)
        content.autoresizingMask = [.width, .height]

        let scroll = NSScrollView(frame: NSRect(x: 16, y: 60, width: 608, height: 360))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = false
        scroll.borderType = .bezelBorder

        let tv = NSTextView(frame: scroll.bounds)
        tv.autoresizingMask = [.width, .height]
        tv.isEditable = false
        tv.isSelectable = true
        tv.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        tv.textContainer?.containerSize = NSSize(width: 608, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true
        tv.isVerticallyResizable = true

        scroll.documentView = tv

        let spinner = NSProgressIndicator(frame: NSRect(x: 16, y: 20, width: 16, height: 16))
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)

        let apply = NSButton(title: "Install Update", target: nil, action: nil)
        apply.bezelStyle = .rounded
        apply.isEnabled = false
        apply.setButtonType(.momentaryPushIn)
        apply.frame = NSRect(x: 640 - 16 - 110 - 8 - 80, y: 14, width: 110, height: 24)
        apply.autoresizingMask = [.minXMargin]

        let close = NSButton(title: "Close", target: nil, action: nil)
        close.bezelStyle = .rounded
        close.isEnabled = false
        close.setButtonType(.momentaryPushIn)
        close.frame = NSRect(x: 640 - 16 - 80, y: 14, width: 80, height: 24)
        close.autoresizingMask = [.minXMargin]

        content.addSubview(scroll)
        content.addSubview(spinner)
        content.addSubview(apply)
        content.addSubview(close)

        win.contentView = content

        self.window = win
        self.textView = tv
        self.applyButton = apply
        self.closeButton = close
        self.progress = spinner

        super.init()
        win.delegate = self
        apply.target = self
        apply.action = #selector(applyClicked)
        close.target = self
        close.action = #selector(closeClicked)
        apply.isHidden = !showApplyInitially
    }

    func show() {
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func appendText(_ s: String) {
        let attr = NSAttributedString(string: s, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.textColor,
        ])
        textView.textStorage?.append(attr)
        textView.scrollToEndOfDocument(nil)
    }

    func setOutput(_ text: String) {
        let attr = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.textColor,
        ])
        textView.textStorage?.setAttributedString(attr)
        textView.scrollToEndOfDocument(nil)
    }

    func finish(exitCode: Int32, applyEnabled: Bool, onFinish: @escaping (Bool) -> Void) {
        progress.stopAnimation(nil)
        progress.isHidden = true
        appendText("\n--- finished (exit \(exitCode)) ---\n")
        if applyEnabled {
            applyButton.isHidden = false
            applyButton.isEnabled = true
        }
        closeButton.isEnabled = true
        self.onFinish = onFinish
    }

    @objc private func applyClicked() {
        onFinish?(true)
        onFinish = nil
        window.close()
    }

    @objc private func closeClicked() {
        onFinish?(false)
        onFinish = nil
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        if let cb = onFinish {
            cb(false)
            onFinish = nil
        }
    }
}
