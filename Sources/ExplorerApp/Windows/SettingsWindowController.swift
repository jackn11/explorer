import AppKit
import ExplorerCore

/// Explorer > Settings… (Command-comma): the few settings that are Explorer's own.
///
/// Everything Finder has a setting for (what new windows show, folders in tabs, folders on top, the
/// warnings, extensions, the favourite tags, what the sidebar lists) is followed from Finder and changed
/// in Finder's settings: Explorer never writes those. This window holds the rest, and says so.
final class SettingsWindowController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    /// The one Settings window of the app.
    private(set) static var shared: SettingsWindowController?

    private let services: AppServices
    private(set) var window: ExplorerWindow?
    let reopensWindowsBox = NSButton(checkboxWithTitle: "Reopen windows from last time", target: nil, action: nil)
    let hiddenFilesBox = NSButton(checkboxWithTitle: "Show hidden files", target: nil, action: nil)
    let returnOpensBox = NSButton(checkboxWithTitle: "Return opens the selected item (F2 renames), as in Windows", target: nil, action: nil)
    let sidebarBox = NSButton(checkboxWithTitle: "Let Explorer change Finder’s sidebar favourites", target: nil, action: nil)
    /// Explorer or Finder as the Mac's file viewer (asked once at the first launch, `FileViewerQuestion`).
    let fileViewerBox = NSButton(checkboxWithTitle: "Use Explorer as the default file viewer", target: nil, action: nil)
    let updatesBox = NSButton(checkboxWithTitle: "Check for updates automatically", target: nil, action: nil)
    let note = NSTextField(wrappingLabelWithString: "")
    /// The folders Semantic Search reads, with buttons to add and take away (`SemanticSearchFolders`).
    let foldersTitle = NSTextField(labelWithString: "Semantic Search reads these folders:")
    let foldersTable = NSTableView()
    let foldersScroll = NSScrollView()
    let foldersButtons = NSSegmentedControl()
    private(set) var folders: [URL] = []

    init(services: AppServices) {
        self.services = services
        super.init()
        fileViewerBox.toolTip = "Folders you open, and “Show in Finder” in other apps, go to Explorer. Folders follow from the next login."
        for box in [reopensWindowsBox, hiddenFilesBox, returnOpensBox, sidebarBox, fileViewerBox, updatesBox] {
            box.target = self
            box.action = #selector(boxChanged(_:))
        }
        services.settings.observe(self) { [weak self] _ in self?.refresh() }
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("folder"))
        foldersTable.addTableColumn(column)
        foldersTable.headerView = nil
        foldersTable.dataSource = self
        foldersTable.delegate = self
        foldersTable.allowsMultipleSelection = true
        foldersTable.rowHeight = 22
        foldersScroll.documentView = foldersTable
        foldersScroll.hasVerticalScroller = true
        foldersScroll.borderType = .bezelBorder
        foldersButtons.segmentCount = 2
        foldersButtons.trackingMode = .momentary
        foldersButtons.setImage(NSImage(named: NSImage.addTemplateName), forSegment: 0)
        foldersButtons.setImage(NSImage(named: NSImage.removeTemplateName), forSegment: 1)
        foldersButtons.setToolTip("Add a folder", forSegment: 0)
        foldersButtons.setToolTip("Stop reading the selected folders", forSegment: 1)
        foldersButtons.target = self
        foldersButtons.action = #selector(foldersButtonPressed(_:))
    }

    /// Shows the app's Settings window, making it the first time.
    static func show(services: AppServices) {
        // (One per set of settings: the app has one; each test has its own.)
        if let current = shared, current.services.settings !== services.settings {
            current.window?.close()
            shared = nil
        }
        let controller = shared ?? SettingsWindowController(services: services)
        shared = controller
        controller.show()
    }

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        refresh()
        services.windows.show(window)
    }

    /// The boxes say what the settings are now.
    func refresh() {
        let settings = services.settings.current
        reopensWindowsBox.state = settings.reopensWindows ? .on : .off
        hiddenFilesBox.state = settings.showsHiddenFiles ? .on : .off
        returnOpensBox.state = settings.returnOpens ? .on : .off
        // The yes given once to changing Finder's Favorites list; taking the tick away makes Explorer ask
        // again before the next change. Off where the list cannot be changed at all.
        sidebarBox.state = services.store.object(forKey: SidebarFavorites.consentKey) as? Bool == true ? .on : .off
        sidebarBox.isEnabled = services.sidebarFavorites != nil
        // Semantic Search's folders, where there is Semantic Search.
        folders = services.semanticSearch?.folders ?? []
        for view in [foldersTitle, foldersScroll, foldersButtons] as [NSView] { view.isHidden = services.semanticSearch == nil }
        foldersTable.reloadData()
        foldersButtons.setEnabled(foldersTable.selectedRowIndexes.isEmpty == false, forSegment: 1)
        // Hidden where the setting can be neither told nor changed.
        let isExplorer = services.fileViewer.isExplorer
        fileViewerBox.isHidden = isExplorer == nil
        fileViewerBox.state = isExplorer == true ? .on : .off
        // Hidden where there is nothing to look for.
        updatesBox.isHidden = services.updates == nil
        updatesBox.state = services.updates?.checksAutomatically == true ? .on : .off
    }

    @objc func boxChanged(_ sender: NSButton) {
        let on = sender.state == .on
        if sender === reopensWindowsBox {
            services.settings.update { $0.reopensWindows = on }
        } else if sender === hiddenFilesBox {
            services.settings.update { $0.showsHiddenFiles = on }
        } else if sender === returnOpensBox {
            services.settings.update { $0.returnOpens = on }
        } else if sender === fileViewerBox {
            if on { services.fileViewer.makeExplorer() } else { services.fileViewer.restoreFinder() }
            refresh()
        } else if sender === updatesBox {
            services.updates?.checksAutomatically = on
        } else if sender === sidebarBox {
            if on {
                services.store.set(true, forKey: SidebarFavorites.consentKey)
            } else {
                services.store.removeObject(forKey: SidebarFavorites.consentKey)
            }
        }
    }

    // MARK: Semantic Search's folders

    @objc func foldersButtonPressed(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 { addFolders() } else { removeSelectedFolders() }
    }

    /// Asks for folders in an Open panel and adds them.
    func addFolders() {
        Task { @MainActor in
            let picked = await services.windows.chooseFolders(message: "Choose the folders Semantic Search reads.", in: window)
            guard !picked.isEmpty else { return }
            SemanticSearchFolders.choose(folders + picked, services: services)
            refresh()
        }
    }

    func removeSelectedFolders() {
        let selected = foldersTable.selectedRowIndexes
        guard !selected.isEmpty else { return }
        SemanticSearchFolders.choose(folders.enumerated().filter { !selected.contains($0.offset) }.map(\.element), services: services)
        foldersTable.deselectAll(nil)
        refresh()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { folders.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let icon = NSImageView(image: NSImage(systemSymbolName: "folder", accessibilityDescription: nil) ?? NSImage())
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
        foldersButtons.setEnabled(!foldersTable.selectedRowIndexes.isEmpty, forSegment: 1)
    }

    private func makeWindow() -> ExplorerWindow {
        let window = ExplorerWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 220), styleMask: [.titled, .closable],
                                    backing: .buffered, defer: true)
        window.title = "Explorer Settings"
        window.isReleasedWhenClosed = false
        note.stringValue = "Everything else follows Finder’s own settings (what new windows show, folders in tabs, folders on top, the warnings, filename extensions, favourite tags and what the sidebar lists). Change those in Finder’s Settings; Explorer picks them up when it next comes to the front."
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.preferredMaxLayoutWidth = 420
        let stack = NSStackView(views: [reopensWindowsBox, hiddenFilesBox, returnOpensBox, sidebarBox, updatesBox, fileViewerBox, foldersTitle, foldersScroll, foldersButtons, note])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(16, after: fileViewerBox)
        stack.setCustomSpacing(4, after: foldersTitle)
        stack.setCustomSpacing(0, after: foldersScroll)
        stack.setCustomSpacing(16, after: foldersButtons)
        foldersScroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            foldersScroll.widthAnchor.constraint(equalToConstant: 420),
            foldersScroll.heightAnchor.constraint(equalToConstant: 110),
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
