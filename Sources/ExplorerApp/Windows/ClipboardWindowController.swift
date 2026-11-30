import AppKit
import ExplorerCore

/// Edit > Show Clipboard: Finder's small window that shows what is on the clipboard, with its line
/// "Clipboard contents: …" underneath.
///
/// The clipboard is read only while the window is up: when it is opened, and again when Explorer comes to
/// the front or the window becomes the active one. Nothing is read otherwise, and nothing is ever written.
final class ClipboardWindowController: NSObject {
    /// The one Clipboard window of the app.
    private(set) static var shared: ClipboardWindowController?

    /// What the clipboard holds, as far as the window shows it.
    nonisolated enum Contents: Equatable {
        case nothing
        case text(String)
        /// Files and folders, by name.
        case items([String])
        case picture
        case unknown

        /// Finder's word for it in "Clipboard contents: …" ("none" and "unknown" are Finder's; the others
        /// are plain words for what is shown).
        var kind: String {
            switch self {
            case .nothing: return "none"
            case .text: return "text"
            case .items(let names): return names.count == 1 ? "1 item" : "\(names.count) items"
            case .picture: return "picture"
            case .unknown: return "unknown"
            }
        }
    }

    private let services: AppServices
    private(set) var panel: ExplorerPanel?
    let textView = NSTextView()
    let imageView = DisplayImageView()
    let kindLabel = NSTextField(labelWithString: "")
    private(set) var contents: Contents = .nothing

    init(services: AppServices) {
        self.services = services
        super.init()
    }

    /// True while the window is up.
    var isShown: Bool { panel != nil && !isHidden }
    private var isHidden = true

    /// Shows the window, or hides it when it is up (the menu item reads Show Clipboard or Hide Clipboard).
    static func toggle(services: AppServices) {
        if let current = shared, current.services.pasteboard !== services.pasteboard {
            current.panel?.close()
            shared = nil
        }
        let controller = shared ?? ClipboardWindowController(services: services)
        shared = controller
        if controller.isShown {
            controller.hide()
        } else {
            controller.show()
        }
    }

    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        isHidden = false
        refresh()
        services.windows.show(panel)
    }

    func hide() {
        isHidden = true
        panel?.orderOut(nil)
    }

    /// Reads what a pasteboard holds: files first (a copied file is also on it as text), then a picture,
    /// then text. Long text is shown up to its first 20,000 characters.
    static func read(_ pasteboard: NSPasteboard) -> (contents: Contents, picture: NSImage?) {
        guard let types = pasteboard.types, !types.isEmpty else { return (.nothing, nil) }
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty { return (.items(files.map { FileNames.shown($0.lastPathComponent) }), nil) }
        if types.contains(.tiff) || types.contains(.png), let image = NSImage(pasteboard: pasteboard) { return (.picture, image) }
        if let text = pasteboard.string(forType: .string) { return (.text(String(text.prefix(20_000))), nil) }
        return (.unknown, nil)
    }

    /// Shows what the clipboard holds now.
    func refresh() {
        guard !isHidden else { return }
        let (contents, picture) = Self.read(services.pasteboard)
        self.contents = contents
        kindLabel.stringValue = "Clipboard contents: \(contents.kind)"
        imageView.image = picture
        imageView.isHidden = picture == nil
        textView.enclosingScrollView?.isHidden = picture != nil
        switch contents {
        case .text(let text): textView.string = text
        case .items(let names): textView.string = names.joined(separator: "\n")
        case .nothing, .picture, .unknown: textView.string = ""
        }
    }

    @objc private func mayHaveChanged(_ notification: Notification) {
        refresh()
    }

    @objc private func panelClosed(_ notification: Notification) {
        isHidden = true
    }

    private func makePanel() -> ExplorerPanel {
        let panel = ExplorerPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 260),
                                  styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: true)
        panel.title = "Clipboard"
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: NSFont.systemFontSize)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        imageView.imageScaling = .scaleProportionallyDown
        imageView.isHidden = true
        kindLabel.textColor = .secondaryLabelColor
        kindLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        kindLabel.alignment = .center
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 260))
        for view in [scroll, imageView, kindLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            kindLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            kindLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            kindLabel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: kindLabel.topAnchor, constant: -8),
            imageView.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            imageView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            imageView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            imageView.bottomAnchor.constraint(equalTo: kindLabel.topAnchor, constant: -8),
        ])
        panel.contentView = content
        panel.center()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(panelClosed(_:)), name: NSWindow.willCloseNotification, object: panel)
        center.addObserver(self, selector: #selector(mayHaveChanged(_:)), name: NSWindow.didBecomeKeyNotification, object: panel)
        center.addObserver(self, selector: #selector(mayHaveChanged(_:)), name: NSApplication.didBecomeActiveNotification, object: nil)
        return panel
    }
}
