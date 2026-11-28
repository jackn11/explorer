import AppKit
import ExplorerCore

/// View > Show Preview Options: Finder's small window of the lines the preview shows for the kind of file
/// previewed, each with a box. A line switched off is left out of the preview's Information for every file
/// of that kind, in every window; the choice is Explorer's own (Finder keeps its own, which is not read).
///
/// The window follows the front browser window and what is previewed there.
final class PreviewOptionsController: NSObject {
    /// The one window of Preview Options in the app.
    private(set) static var shared: PreviewOptionsController?

    private let services: AppServices
    private(set) var panel: ExplorerPanel?
    private(set) weak var window: BrowserWindowController?
    /// The boxes shown now, by the line's caption (for tests).
    private(set) var boxes: [String: NSButton] = [:]
    /// The kind the boxes are for; nil while there is nothing to choose.
    private(set) var kind: String?
    let note = NSTextField(wrappingLabelWithString: "")

    init(services: AppServices) {
        self.services = services
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(previewChanged(_:)), name: .previewOptionsDidChange, object: nil)
    }

    /// Shows the window for `window`, or hides it when it is up.
    static func toggle(for window: BrowserWindowController, services: AppServices) {
        if let current = shared, current.services.settings !== services.settings {
            current.panel?.close()
            shared = nil
        }
        let controller = shared ?? PreviewOptionsController(services: services)
        shared = controller
        if controller.isShown {
            controller.hide()
        } else {
            controller.show(for: window)
        }
    }

    var isShown: Bool { panel != nil && !isHidden }
    private var isHidden = true

    func show(for window: BrowserWindowController) {
        self.window = window
        let panel = self.panel ?? makePanel()
        self.panel = panel
        fill()
        isHidden = false
        services.windows.show(panel)
    }

    func hide() {
        isHidden = true
        panel?.orderOut(nil)
    }

    /// The front window changed: the window shows what is previewed there.
    func follow(_ window: BrowserWindowController) {
        guard !isHidden, window !== self.window else { return }
        self.window = window
        fill()
    }

    @objc private func previewChanged(_ notification: Notification) {
        guard !isHidden, let window, (notification.object as AnyObject?) === window.preview.viewController else { return }
        fill()
    }

    private func makePanel() -> ExplorerPanel {
        let panel = ExplorerPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 200), styleMask: [.titled, .closable, .utilityWindow],
                                  backing: .buffered, defer: true)
        panel.title = "Preview Options"
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        panel.becomesKeyOnlyIfNeeded = true
        NotificationCenter.default.addObserver(self, selector: #selector(panelClosed(_:)), name: NSWindow.willCloseNotification, object: panel)
        return panel
    }

    @objc private func panelClosed(_ notification: Notification) {
        isHidden = true
    }

    /// The boxes for the kind of file previewed in the window followed.
    func fill() {
        guard let panel else { return }
        boxes = [:]
        var rows: [NSView] = []
        let offered = window?.preview.previewOptions
        kind = offered?.kind
        if let offered {
            let heading = NSTextField(labelWithString: "Show for “\(offered.kind)”:")
            heading.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
            rows.append(heading)
            let hidden = Set(services.settings.current.previewHiddenLines[offered.kind] ?? [])
            for caption in offered.captions {
                let box = NSButton(checkboxWithTitle: caption, target: self, action: #selector(boxChanged(_:)))
                box.state = hidden.contains(caption) ? .off : .on
                boxes[caption] = box
                rows.append(box)
            }
        } else {
            note.stringValue = "Select a file while the preview is showing to choose what the preview says about files of its kind."
            note.textColor = .secondaryLabelColor
            rows.append(note)
        }
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 18, bottom: 16, right: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 260),
        ])
        panel.contentView = content
        panel.setContentSize(content.fittingSize)
    }

    /// A box was ticked or unticked: the line is shown or left out for every file of the kind.
    @objc func boxChanged(_ sender: NSButton) {
        guard let kind, let caption = boxes.first(where: { $0.value === sender })?.key else { return }
        let shows = sender.state == .on
        services.settings.update { settings in
            var hidden = settings.previewHiddenLines[kind] ?? []
            hidden.removeAll { $0 == caption }
            if !shows { hidden.append(caption) }
            settings.previewHiddenLines[kind] = hidden.isEmpty ? nil : hidden
        }
    }
}
