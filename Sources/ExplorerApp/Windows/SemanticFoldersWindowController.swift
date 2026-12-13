import AppKit
import ExplorerCore

/// The window behind the "Folders…" button in the bar of a search by meaning: the folders Semantic Search
/// reads, with buttons to add one and to take the selected ones away (`SemanticSearchFolders`), and
/// nothing else.
/// Explorer's own settings are in its Settings window (`SettingsWindowController`), not here.
final class SemanticFoldersWindowController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    /// The one such window of the app.
    private(set) static var shared: SemanticFoldersWindowController?

    private let services: AppServices
    private(set) var window: ExplorerWindow?
    let table = NSTableView()
    let scroll = NSScrollView()
    /// Add a folder (the first), and stop reading the selected ones (the second).
    let buttons = NSSegmentedControl()
    private(set) var folders: [URL] = []

    init(services: AppServices) {
        self.services = services
        super.init()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("folder"))
        table.addTableColumn(column)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.rowHeight = 22
        table.setAccessibilityLabel("Folders Semantic Search reads")
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        buttons.segmentCount = 2
        buttons.trackingMode = .momentary
        buttons.setImage(NSImage(named: NSImage.addTemplateName), forSegment: 0)
        buttons.setImage(NSImage(named: NSImage.removeTemplateName), forSegment: 1)
        buttons.setToolTip("Add a folder", forSegment: 0)
        buttons.setToolTip("Stop reading the selected folders", forSegment: 1)
        buttons.target = self
        buttons.action = #selector(buttonPressed(_:))
    }

    /// Shows the app's window of these folders, making it the first time.
    static func show(services: AppServices) {
        // (One per set of settings: the app has one; each test has its own.)
        if let current = shared, current.services.settings !== services.settings {
            current.window?.close()
            shared = nil
        }
        let controller = shared ?? SemanticFoldersWindowController(services: services)
        shared = controller
        controller.show()
    }

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        refresh()
        services.windows.show(window)
    }

    /// The list says which folders are read now.
    func refresh() {
        folders = services.semanticSearch?.folders ?? []
        table.reloadData()
        buttons.setEnabled(!table.selectedRowIndexes.isEmpty, forSegment: 1)
    }

    @objc func buttonPressed(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 { addFolders() } else { removeSelectedFolders() }
    }

    /// Asks for folders in the folder dialog and adds them.
    func addFolders() {
        Task { @MainActor in
            let picked = await services.windows.chooseFolders(message: "Choose the folders Semantic Search reads.", in: window, services: services)
            guard !picked.isEmpty else { return }
            SemanticSearchFolders.choose(folders + picked, services: services)
            refresh()
        }
    }

    func removeSelectedFolders() {
        let selected = table.selectedRowIndexes
        guard !selected.isEmpty else { return }
        SemanticSearchFolders.choose(folders.enumerated().filter { !selected.contains($0.offset) }.map(\.element), services: services)
        table.deselectAll(nil)
        refresh()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { folders.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let icon = DisplayImageView(image: NSImage(systemSymbolName: "folder", accessibilityDescription: nil) ?? NSImage())
        let name = NSTextField(labelWithString: (folders[row].path as NSString).abbreviatingWithTildeInPath)
        name.lineBreakMode = .byTruncatingMiddle
        for view in [icon, name] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        cell.imageView = icon
        cell.textField = name
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            name.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
            name.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        buttons.setEnabled(!table.selectedRowIndexes.isEmpty, forSegment: 1)
    }

    private func makeWindow() -> ExplorerWindow {
        let window = ExplorerWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 220), styleMask: [.titled, .closable],
                                    backing: .buffered, defer: true)
        window.title = "Semantic Search Folders"
        window.isReleasedWhenClosed = false
        let stack = NSStackView(views: [scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: 420),
            scroll.heightAnchor.constraint(equalToConstant: 154),
        ])
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 460),
        ])
        window.contentView = content
        window.setContentSize(content.fittingSize)
        window.center()
        return window
    }
}
