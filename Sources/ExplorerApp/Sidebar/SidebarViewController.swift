import AppKit
import ExplorerCore
import ExplorerSystem

/// Finder's sidebar for one window: Recents and Shared, then Favorites, Locations and Tags under their
/// headings, read from Finder's own lists.
///
/// A click on a row that is a place tells the delegate; AirDrop and Network start Finder's own launcher
/// apps; "All Tags…" shows the rest of Finder's tag list in place; a favourite that cannot be reached is
/// dimmed and only makes the error sound. The highlight follows the window (`showCurrent`), never the
/// click itself. When Finder's lists change, rows are inserted and removed one by one, so everything else
/// stays where it is.
public final class SidebarViewController: NSViewController, SidebarComponent, NSOutlineViewDataSource, NSOutlineViewDelegate {
    /// Hears which place a click chose.
    public weak var delegate: (any SidebarComponentDelegate)?
    /// The sidebar is its own view controller.
    public var viewController: NSViewController { self }

    private let content: any SidebarContentProviding
    private let volumes: any VolumeEjecting
    private let ejector: VolumeEjector
    private let services: AppServices
    private let destinations: SidebarDestinations
    private let glyphs: SidebarGlyphs

    /// The outline view (a source list). Tests click its rows.
    let outlineView = SidebarOutlineView()
    private let scrollView = NSScrollView()

    /// The lines at the top level: the rows without a heading, then the headings.
    private var rootNodes: [SidebarNode] = []
    private var layout = SidebarLayout(snapshot: SidebarSnapshot(sections: []), allTags: [], showsAllTags: false)
    /// Whether the Tags section lists every tag (after a click on "All Tags…").
    private(set) var showsAllTags = false
    /// The place the window shows, as last told.
    private var current: Location?
    /// The headings the user has hidden the rows of.
    private var collapsed: Set<String> = []
    /// True while the outline view is being changed from here: what it reports then is not the user's doing.
    private var isApplying = false
    private var hasLoaded = false
    /// The eject under way, if any; tests wait for it.
    private(set) var ejectTask: Task<Void, Never>?
    /// Changes to Finder's Favorites list (asked about once), and the change under way; tests wait for it.
    private let favorites: SidebarFavorites
    private(set) var favoritesTask: Task<Void, Never>?

    private static let rowIdentifier = NSUserInterfaceItemIdentifier("SidebarRow")
    private static let headingIdentifier = NSUserInterfaceItemIdentifier("SidebarHeading")
    /// Where the hidden sections are remembered (only when interface state is saved at all).
    static let collapsedKey = "SidebarCollapsedSections"

    /// - Parameters:
    ///   - content: what the sidebar shows (the app's `SidebarModel`).
    ///   - volumes: the mounted volumes, to tell internal disks from others, and Eject.
    ///   - disks: which volumes share a physical disk (`DiskGrouping()` in the app).
    ///   - services: the app's gateway (questions, other apps, sounds, saved state).
    ///   - home: the user's home folder.
    public init(content: any SidebarContentProviding, volumes: any VolumeEjecting, disks: any DiskGroupProviding,
                services: AppServices, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.content = content
        self.volumes = volumes
        self.services = services
        ejector = VolumeEjector(volumes: volumes, disks: disks, services: services)
        favorites = SidebarFavorites(services: services)
        destinations = SidebarDestinations(home: home)
        glyphs = SidebarGlyphs(home: home)
        super.init(nibName: nil, bundle: nil)
        if services.savesInterfaceState, let saved = services.store.object(forKey: Self.collapsedKey) as? [String] {
            collapsed = Set(saved)
        }
        content.observe(self) { [weak self] in
            self?.contentChanged()
        }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }

    /// Builds the source list inside its scroll view.
    public override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("SidebarColumn"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        // Follows the sidebar icon size chosen in System Settings.
        outlineView.rowSizeStyle = .default
        outlineView.floatsGroupRows = false
        outlineView.allowsMultipleSelection = false
        outlineView.allowsEmptySelection = true
        outlineView.allowsColumnResizing = false
        outlineView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        // Rows under a heading line up with the rows above the first heading and with the heading's text.
        outlineView.indentationPerLevel = 0
        outlineView.autosaveExpandedItems = false
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.menuForRow = { [weak self] row in self?.menu(forRow: row) }
        outlineView.onRowClick = { [weak self] row, modifiers in
            self?.rowClicked(row, modifiers: modifiers)
        }
        outlineView.setAccessibilityLabel("Sidebar")
        // Files can be dropped on a folder's or a disk's row, on the Trash, on a tag, on Filing and on
        // AirDrop, and between the favourites (a new favourite); a favourite can be dragged to another
        // place among them.
        outlineView.registerForDraggedTypes(FileDrops.draggedTypes + [SidebarFavorites.dragType])
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)
        outlineView.setDraggingSourceOperationMask([], forLocal: false)
        outlineView.draggingDestinationFeedbackStyle = .sourceList
        // A drag that rests on a folder's or a disk's row shows that place in the window, as in Finder, so
        // the files can be dropped on a folder inside it.
        outlineView.restingDrag.target = { [weak self] point in
            guard let self else { return nil }
            let row = self.outlineView.row(at: point)
            guard row >= 0, let node = self.outlineView.item(atRow: row) as? SidebarNode,
                  case .folder? = self.dropPlace(item: node, childIndex: NSOutlineViewDropOnItemIndex) else { return nil }
            return row
        }
        outlineView.onDragLeft = { [weak self] in self?.dragLeft() }
        outlineView.onDragHeld = { [weak self] operation, info in self?.showDropPointer(for: operation, info: info) }
        outlineView.restingDrag.open = { [weak self] row in
            guard let self, let row = row as? Int else { return }
            self.rowSprangOpen(row)
        }
        outlineView.onDragEnded = { [weak self] dropped in
            guard let self else { return }
            self.delegate?.sidebar(self, dragEndedWithDrop: dropped)
        }
        // The row flashes before it opens, as the system flashes a place it springs open.
        outlineView.restingDrag.flash = { [weak self] row, on in
            guard let self, let row = row as? Int else { return }
            (self.outlineView.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView)?.isSpringFlashing = on
        }
        outlineView.restingDrag.settings = { [services] in services.finderPreferences()?.springLoading }

        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.frame = NSRect(x: 0, y: 0, width: 200, height: 400)
        view = scrollView
    }

    /// Shows what Finder's lists hold now.
    public override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(applicationBecameActive(_:)),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
        render()
    }

    // MARK: SidebarComponent

    /// Highlights the row whose place is `location`, or no row when none is. A folder inside a favourite
    /// is not that favourite. The delegate hears nothing of this.
    public func showCurrent(_ location: Location) {
        current = location
        applyHighlight()
    }

    // MARK: Rendering

    private func contentChanged() {
        guard isViewLoaded else { return }
        render()
    }

    /// Finder's rows with Explorer's own Semantic Search row put in under Recents, where search by meaning is
    /// set up (an experiment, 2026-11-26).
    static func withSemanticSearch(_ snapshot: SidebarSnapshot, shown: Bool) -> SidebarSnapshot {
        guard shown, let top = snapshot.sections.firstIndex(where: { $0.kind == .top }) else { return snapshot }
        var changed = snapshot
        var items = changed.sections[top].items
        guard !items.contains(where: { $0.kind == .semanticSearch }) else { return snapshot }
        let row = SidebarItem(id: "semantic-search", title: "Semantic Search", kind: .semanticSearch)
        items.insert(row, at: (items.firstIndex { $0.kind == .recents }).map { $0 + 1 } ?? items.count)
        changed.sections[top] = SidebarSection(kind: .top, title: changed.sections[top].title, items: items)
        return changed
    }

    /// Explorer's Filing row put in under Semantic Search (or under Recents), where the record of changes is
    /// kept.
    static func withFiling(_ snapshot: SidebarSnapshot, shown: Bool) -> SidebarSnapshot {
        guard shown, let top = snapshot.sections.firstIndex(where: { $0.kind == .top }) else { return snapshot }
        var changed = snapshot
        var items = changed.sections[top].items
        guard !items.contains(where: { $0.kind == .filing }) else { return snapshot }
        let row = SidebarItem(id: "filing", title: "Filing", kind: .filing)
        let after = items.firstIndex { $0.kind == .semanticSearch } ?? items.firstIndex { $0.kind == .recents }
        items.insert(row, at: after.map { $0 + 1 } ?? items.count)
        changed.sections[top] = SidebarSection(kind: .top, title: changed.sections[top].title, items: items)
        return changed
    }

    /// True to leave AirDrop's row out (the folder dialog, where nothing could be done with it).
    public var leavesOutAirDrop = false {
        didSet { if leavesOutAirDrop != oldValue { contentChanged() } }
    }

    /// True in the folder dialog, which opens no file and has no tabs: a favourite that is a file is shown in
    /// its folder, and a row's menu opens its place in the dialog itself.
    public var isInFolderDialog = false

    /// The snapshot without AirDrop's row.
    static func withoutAirDrop(_ snapshot: SidebarSnapshot) -> SidebarSnapshot {
        var changed = snapshot
        changed.sections = snapshot.sections.map { section in
            SidebarSection(kind: section.kind, title: section.title, items: section.items.filter { $0.kind != .airDrop })
        }
        return changed
    }

    /// Brings the outline view in line with what is to be shown, changing as little as possible.
    private func render() {
        var snapshot = Self.withFiling(Self.withSemanticSearch(content.snapshot, shown: services.semanticSearch != nil),
                                       shown: services.filing != nil)
        if leavesOutAirDrop { snapshot = Self.withoutAirDrop(snapshot) }
        let next = SidebarLayout(snapshot: snapshot, allTags: content.allTags, showsAllTags: showsAllTags)
        guard next != layout || !hasLoaded else { return }
        layout = next
        isApplying = true
        var changed: [SidebarNode] = []
        if hasLoaded {
            outlineView.beginUpdates()
            sync(&rootNodes, with: rootSpecs(next), parent: nil, changed: &changed)
            for section in next.sections {
                guard let heading = rootNodes.first(where: { $0.id == section.id }) else { continue }
                sync(&heading.children, with: section.rows.map(Self.spec), parent: heading, changed: &changed)
            }
            outlineView.endUpdates()
        } else {
            // The first time, the outline view reads everything at once.
            rootNodes = rootSpecs(next).map(Self.makeNode)
            for section in next.sections {
                rootNodes.first { $0.id == section.id }?.children = section.rows.map(Self.spec).map(Self.makeNode)
            }
            outlineView.reloadData()
            hasLoaded = true
        }
        for node in changed where outlineView.row(forItem: node) >= 0 {
            outlineView.reloadItem(node)
        }
        for node in rootNodes where node.isHeading {
            if !collapsed.contains(node.id), !outlineView.isItemExpanded(node) {
                outlineView.expandItem(node)
            }
        }
        isApplying = false
        applyHighlight()
    }

    /// What a node is made from: its lasting identifier and what it shows now.
    private typealias Spec = (id: String, content: SidebarNode.Content)

    private static func spec(_ item: SidebarItem) -> Spec {
        (id: "row:\(item.id)", content: .row(item))
    }

    private static func makeNode(_ spec: Spec) -> SidebarNode {
        SidebarNode(id: spec.id, content: spec.content)
    }

    private func rootSpecs(_ layout: SidebarLayout) -> [Spec] {
        layout.top.map(Self.spec) + layout.sections.map { (id: $0.id, content: .heading(title: $0.title)) }
    }

    /// Makes `nodes` (the lines under `parent`) match `specs`, telling the outline view of every line that
    /// goes and every line that comes, one at a time. A node that stays keeps its object; one whose text or
    /// kind changed is noted in `changed`.
    private func sync(_ nodes: inout [SidebarNode], with specs: [Spec], parent: SidebarNode?, changed: inout [SidebarNode]) {
        let oldIDs = nodes.map(\.id)
        let newIDs = specs.map(\.id)
        if oldIDs != newIDs {
            var removed: [String: SidebarNode] = [:]
            // Removals come first, from the end; then insertions from the start: each index is the one
            // the line has at that moment, which is how the outline view counts as well.
            for change in newIDs.difference(from: oldIDs) {
                switch change {
                case .remove(let offset, let id, _):
                    removed[id] = nodes.remove(at: offset)
                    outlineView.removeItems(at: IndexSet(integer: offset), inParent: parent, withAnimation: [])
                case .insert(let offset, let id, _):
                    guard let spec = specs.first(where: { $0.id == id }) else { continue }
                    // A line that only moved keeps its object.
                    nodes.insert(removed[id] ?? Self.makeNode(spec), at: offset)
                    outlineView.insertItems(at: IndexSet(integer: offset), inParent: parent, withAnimation: [])
                }
            }
        }
        for (node, spec) in zip(nodes, specs) where node.content != spec.content {
            node.content = spec.content
            changed.append(node)
        }
    }

    /// Selects the row of the place the window shows, quietly.
    private func applyHighlight() {
        guard isViewLoaded, hasLoaded else { return }
        isApplying = true
        defer { isApplying = false }
        let row = current.flatMap(row(showing:))
        if let row {
            if outlineView.selectedRow != row {
                outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
        } else if outlineView.selectedRow >= 0 {
            outlineView.deselectAll(nil)
        }
    }

    /// The first row, from the top, whose place is `location` (its heading must be showing its rows).
    private func row(showing location: Location) -> Int? {
        for row in 0..<outlineView.numberOfRows {
            guard let item = (outlineView.item(atRow: row) as? SidebarNode)?.item else { continue }
            if destinations.location(for: item) == location { return row }
        }
        return nil
    }

    // MARK: Clicks

    private func rowClicked(_ row: Int, modifiers: NSEvent.ModifierFlags) {
        guard let item = (outlineView.item(atRow: row) as? SidebarNode)?.item else { return }
        activate(item, modifiers: modifiers)
        // The click selected the row. What is highlighted is the place the window shows, which the
        // delegate has changed by now if it took the click as "go there".
        applyHighlight()
    }

    /// A drag rested on the row and its place springs open. It is shown as for a click, and the window is
    /// told that a drag did it: it goes back to where it was when the drag ends without a drop in it.
    private func rowSprangOpen(_ row: Int) {
        guard let item = (outlineView.item(atRow: row) as? SidebarNode)?.item else { return }
        if case .show(let location) = destinations.action(for: item) {
            delegate?.sidebar(self, dragSprangOpen: location)
        } else {
            activate(item, modifiers: [])
        }
        applyHighlight()
    }

    /// What a click on the row does.
    private func activate(_ item: SidebarItem, modifiers: NSEvent.ModifierFlags) {
        switch destinations.action(for: item) {
        case .show(let location):
            delegate?.sidebar(self, didChoose: location, modifiers: modifiers)
        case .open(let url):
            if isInFolderDialog {
                delegate?.sidebar(self, reveal: url)
            } else {
                services.workspace.open([url], withApplicationAt: nil)
            }
        case .toggleAllTags:
            showsAllTags.toggle()
            render()
        case .unavailable:
            services.feedback.errorSound()
        }
    }

    // MARK: The menu of a row

    /// What a right-click on a row offers: what Finder's sidebar offers there, as far as Explorer does it. A
    /// heading, "All Tags..." and a favourite that cannot be reached have no menu.
    func menu(forRow row: Int) -> NSMenu? {
        guard let item = (outlineView.item(atRow: row) as? SidebarNode)?.item else { return nil }
        let menu = NSMenu(title: item.title)
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector) {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = self
            entry.representedObject = item
            menu.addItem(entry)
        }
        if destinations.location(for: item) != nil {
            // (The folder dialog shows every place in itself.)
            add(isInFolderDialog ? "Open" : "Open in New Tab", #selector(menuOpenInNewTab(_:)))
        }
        // A real folder or file has a folder around it and an information window in Finder.
        if Self.fileURL(of: item, destinations: destinations) != nil {
            add("Show in Enclosing Folder", #selector(menuShowInEnclosingFolder(_:)))
            menu.addItem(.separator())
            add("Get Info", #selector(menuGetInfo(_:)))
        }
        if case .volume(_, true) = item.kind {
            menu.addItem(.separator())
            add("Eject “\(item.title)”", #selector(menuEject(_:)))
        }
        if case .trash = item.kind {
            menu.addItem(.separator())
            add("Empty Trash", #selector(menuEmptyTrash(_:)))
        }
        // A favourite: Finder's "Remove from Sidebar" (it takes the row out of Finder's list, never the
        // folder itself).
        if favorites.isAvailable, SidebarFavorites.entryID(of: item) != nil {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            add("Remove from Sidebar", #selector(menuRemoveFromSidebar(_:)))
        }
        return menu.items.isEmpty ? nil : menu
    }

    /// The file or folder a row stands for; nil for rows that are searches or Finder's own windows.
    private static func fileURL(of item: SidebarItem, destinations: SidebarDestinations) -> URL? {
        switch item.kind {
        case .folder, .volume, .home, .file, .iCloudDrive, .trash:
            if case .file(let url) = item.kind { return url }
            if case .show(.folder(let url)) = destinations.action(for: item) { return url }
            return nil
        default:
            return nil
        }
    }

    private func menuItem(_ sender: Any?) -> SidebarItem? {
        (sender as? NSMenuItem)?.representedObject as? SidebarItem
    }

    @objc private func menuOpenInNewTab(_ sender: Any?) {
        guard let item = menuItem(sender), let location = destinations.location(for: item) else { return }
        // Command is how a click asks for a tab.
        delegate?.sidebar(self, didChoose: location, modifiers: [.command])
    }

    @objc private func menuShowInEnclosingFolder(_ sender: Any?) {
        guard let item = menuItem(sender), let url = Self.fileURL(of: item, destinations: destinations) else { return }
        // What holds a disk is the computer, as in Finder.
        if case .volume = item.kind {
            delegate?.sidebar(self, didChoose: .computer, modifiers: [])
        } else {
            delegate?.sidebar(self, reveal: url)
        }
    }

    @objc private func menuGetInfo(_ sender: Any?) {
        guard let item = menuItem(sender), let url = Self.fileURL(of: item, destinations: destinations) else { return }
        services.info.showInfo(for: [url], services: services)
    }

    /// The mounted volume `url` is on, when it can be ejected: the one whose mount point is the longest
    /// start of the path (a disk image mounted inside another disk's folder is its own volume).
    public func ejectableVolume(containing url: URL) -> (url: URL, name: String)? {
        let path = url.standardizedFileURL.path
        let holding = volumes.volumes.filter { volume in
            let mount = volume.url.standardizedFileURL.path
            return path == mount || path.hasPrefix(mount.hasSuffix("/") ? mount : mount + "/")
        }
        guard let volume = holding.max(by: { $0.url.path.count < $1.url.path.count }), volume.canBeEjected else { return nil }
        return (volume.url, volume.name)
    }

    public func ejectVolume(at url: URL, named name: String) {
        let window = view.window
        let ejector = self.ejector
        ejectTask = Task {
            await ejector.eject(volumeAt: url, named: name, modifiers: [], in: window)
        }
    }

    @objc private func menuEject(_ sender: Any?) {
        guard let item = menuItem(sender), case .volume(let url, true) = item.kind else { return }
        let window = view.window
        let ejector = self.ejector
        let title = item.title
        ejectTask = Task {
            await ejector.eject(volumeAt: url, named: title, modifiers: [], in: window)
        }
    }

    @objc private func ejectClicked(_ sender: SidebarEjectButton) {
        let row = outlineView.row(for: sender)
        guard row >= 0, let item = (outlineView.item(atRow: row) as? SidebarNode)?.item,
              case .volume(let url, true) = item.kind else { return }
        let modifiers = sender.clickModifiers
        let window = view.window
        let ejector = self.ejector
        let title = item.title
        ejectTask = Task {
            await ejector.eject(volumeAt: url, named: title, modifiers: modifiers, in: window)
        }
    }

    @objc private func menuEmptyTrash(_ sender: Any?) {
        delegate?.sidebarEmptyTrash(self)
    }

    @objc private func menuRemoveFromSidebar(_ sender: Any?) {
        guard let id = SidebarFavorites.entryID(of: menuItem(sender)) else { return }
        let window = view.window
        favoritesTask = Task { [favorites] in await favorites.remove(id, in: window) }
    }

    // MARK: Favourites

    public var hasServerVolumes: Bool { volumes.volumes.contains { $0.kind == .network } }

    public var canAddFavorites: Bool { favorites.isAvailable }

    public func addFavorites(_ urls: [URL]) {
        let window = view.window
        favoritesTask = Task { [favorites] in await favorites.add(urls, at: .last, in: window) }
    }

    /// The heading the favourites are under.
    private static let favoritesHeading = "section:favorites"

    /// Where a favourite dropped in a gap between the rows under Favorites would go in Finder's list:
    /// after the nearest favourite above the gap, or first. Nil anywhere else, and where the list cannot
    /// be changed.
    private func favoritePosition(item: Any?, childIndex index: Int) -> SidebarListPosition? {
        guard favorites.isAvailable, index != NSOutlineViewDropOnItemIndex,
              let heading = item as? SidebarNode, heading.id == Self.favoritesHeading else { return nil }
        let above = heading.children.prefix(max(0, index))
        for row in above.reversed() {
            if let id = SidebarFavorites.entryID(of: row.item) { return .after(id) }
        }
        return .first
    }

    /// The favourite a drag within the sidebar carries.
    private func draggedFavorite(_ info: any NSDraggingInfo) -> UInt32? {
        info.draggingPasteboard.string(forType: SidebarFavorites.dragType).flatMap { UInt32($0) }
    }

    /// A favourite's row can be dragged to another place among the favourites.
    public func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard favorites.isAvailable, let id = SidebarFavorites.entryID(of: (item as? SidebarNode)?.item) else { return nil }
        let carried = NSPasteboardItem()
        carried.setString(String(id), forType: SidebarFavorites.dragType)
        return carried
    }

    // MARK: Drops

    let drops = FileDrops()

    /// What a row takes: files into its folder, or files to the Trash. Nil for every other row, and for the
    /// gaps between rows (a new favourite would go there; Finder's list is not changed from Explorer).
    private enum DropPlace {
        case folder(URL)
        case trash
        /// A tag's row: the files get the tag, as in Finder.
        case tag(String)
        /// The Filing row: where the files belong is asked about, as for files dropped on the Filing page.
        case filing
        /// AirDrop's row: the files go to the system's AirDrop window, which lists the people nearby, as
        /// files dropped on the AirDrop page do.
        case airDrop
    }

    private func dropPlace(item: Any?, childIndex index: Int) -> DropPlace? {
        guard index == NSOutlineViewDropOnItemIndex, let row = (item as? SidebarNode)?.item else { return nil }
        if case .trash = row.kind { return .trash }
        if case .tag(let name, _) = row.kind { return .tag(name) }
        if row.kind == .filing { return .filing }
        if row.kind == .airDrop { return .airDrop }
        switch row.kind {
        case .folder, .volume, .home, .iCloudDrive:
            return Self.fileURL(of: row, destinations: destinations).map { .folder($0) }
        default:
            return nil
        }
    }

    public func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?,
                            proposedChildIndex index: Int) -> NSDragOperation {
        dropOperation(info, item: item, childIndex: index)
    }

    /// What a drop there would do.
    private func dropOperation(_ info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> NSDragOperation {
        // A gap between the favourites: a favourite moves there, or the dragged files become favourites.
        if let position = favoritePosition(item: item, childIndex: index) {
            if let moving = draggedFavorite(info) {
                // Dropped where it is already: nothing to do.
                if case .after(let id) = position, id == moving { return [] }
                return .move
            }
            return FileDrops.urls(in: info).isEmpty ? [] : .link
        }
        // A favourite is only ever dragged to a gap.
        if draggedFavorite(info) != nil { return [] }
        // The folder dialog's rows take nothing that is brought to the dialog from elsewhere.
        if FileDrops.folderDialog(takingFromElsewhere: info) != nil { return [] }
        switch dropPlace(item: item, childIndex: index) {
        case .folder(let folder):
            return FileDrops.operation(for: drops.action(for: info, into: folder))
        case .trash:
            return drops.canTrash(info) ? .move : []
        case .tag:
            // The files stay where they are and get the tag: no badge on the pointer.
            return FileDrops.urls(in: info).isEmpty ? [] : .generic
        case .filing:
            // Only while nothing is being asked (by the user or by Explorer itself): a drop then would be
            // dropped silently, so the files slide back instead.
            guard let asking = services.filing?.asking, !asking.gate.isTaken else { return [] }
            return FileDrops.urls(in: info).isEmpty ? [] : .generic
        case .airDrop:
            return FileDrops.urls(in: info).isEmpty ? [] : .copy
        case nil:
            return []
        }
    }

    /// Whether the no-entry pointer is up, put there by the sidebar.
    private(set) var showsNoEntryPointer = false

    /// Files held over a place of the sidebar that cannot take them (a folder that may not be changed, the top
    /// of the startup disk) get Finder's no-entry pointer (a circle with a line through it); where they can go,
    /// the pointer is the drag's usual one again. Over a row that is no place for files at all (Recents, Shared,
    /// a heading, "All Tags…") Finder keeps the drag's usual pointer, and so does the sidebar: those are the rows
    /// a drag rests on at the top and the foot of the list to scroll it. A favourite being moved among the
    /// favourites keeps the usual pointer.
    ///
    /// `operation` is what the list settled on for where the pointer is, once at each move of the drag. (It
    /// was every answer to the list's questions: near the edge of a row that takes the files the list asks about
    /// the gap beside the row first, which takes nothing, and then about the row. The no-entry pointer went up
    /// for the first answer and came down for the second, at every move of the pointer.)
    private func showDropPointer(for operation: NSDragOperation, info: any NSDraggingInfo) {
        guard let pointer = services.dragPointer else { return }
        let refused = operation.isEmpty && draggedFavorite(info) == nil && !FileDrops.urls(in: info).isEmpty
            && isPlaceForFiles(under: info)
        if refused {
            // (Put up at every move: the system may have changed it in between.)
            pointer(.operationNotAllowed)
            showsNoEntryPointer = true
        } else if showsNoEntryPointer {
            // The system leaves a pointer set by the app in place: it is put back by hand, as the drag's own.
            pointer(operation.contains(.copy) ? .dragCopy : operation.contains(.link) ? .dragLink : .arrow)
            showsNoEntryPointer = false
        }
    }

    /// Whether the row under the drag's pointer is a place files can be dropped on (a folder, a disk, the
    /// Trash, a tag, Filing, AirDrop), whether or not it takes these.
    private func isPlaceForFiles(under info: any NSDraggingInfo) -> Bool {
        let row = outlineView.row(at: outlineView.convert(info.draggingLocation, from: nil))
        guard row >= 0, let node = outlineView.item(atRow: row) else { return false }
        return dropPlace(item: node, childIndex: NSOutlineViewDropOnItemIndex) != nil
    }

    /// The drag left the sidebar or ended: the no-entry pointer goes.
    func dragLeft() {
        guard showsNoEntryPointer else { return }
        showsNoEntryPointer = false
        services.dragPointer?(.arrow)
    }

    public func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        let urls = FileDrops.urls(in: info)
        if let position = favoritePosition(item: item, childIndex: index) {
            let window = view.window
            if let moving = draggedFavorite(info) {
                if case .after(let id) = position, id == moving { return false }
                favoritesTask = Task { [favorites] in await favorites.move(moving, to: position, in: window) }
                return true
            }
            guard !urls.isEmpty else { return false }
            favoritesTask = Task { [favorites] in await favorites.add(urls, at: position, in: window) }
            return true
        }
        if draggedFavorite(info) != nil { return false }
        if FileDrops.folderDialog(takingFromElsewhere: info) != nil { return false }
        switch dropPlace(item: item, childIndex: index) {
        case .folder(let folder):
            let action = drops.action(for: info, into: folder)
            guard action != .none else { return false }
            if drops.carriesPromises(info) {
                // The app that promised the files writes them into the folder.
                drops.receivePromises(info, into: folder) { _ in }
                return true
            }
            delegate?.sidebar(self, drop: urls, into: folder, action: action)
            return true
        case .trash:
            guard drops.canTrash(info) else { return false }
            delegate?.sidebar(self, trash: urls)
            return true
        case .tag(let name):
            guard !urls.isEmpty else { return false }
            delegate?.sidebar(self, tag: urls, with: name)
            return true
        case .filing:
            guard !urls.isEmpty, let asking = services.filing?.asking, !asking.gate.isTaken else { return false }
            delegate?.sidebar(self, suggestPlacesFor: urls)
            return true
        case .airDrop:
            guard !urls.isEmpty else { return false }
            let taken = services.workspace.sendWithAirDrop(urls)
            if !taken { services.feedback.errorSound() }
            return taken
        case nil:
            return false
        }
    }

    // MARK: NSOutlineViewDataSource

    /// The lines at the top level, or the rows under a heading.
    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? SidebarNode else { return rootNodes.count }
        return node.children.count
    }

    /// One of those lines.
    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? SidebarNode else { return rootNodes[index] }
        return node.children[index]
    }

    /// Only headings have rows under them.
    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? SidebarNode)?.isHeading ?? false
    }

    // MARK: NSOutlineViewDelegate

    /// Headings are group rows: the outline view draws them as section titles and gives them its own
    /// Show / Hide control.
    public func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? SidebarNode)?.isHeading ?? false
    }

    /// A heading is never highlighted.
    public func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? SidebarNode)?.item != nil
    }

    /// The view of a line: a heading's title, or a row's icon, title and eject button.
    /// Every row is a `SidebarRowView`: the system's row, which can also flash before its folder springs open.
    public func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        SidebarRowView()
    }

    public func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNode else { return nil }
        switch node.content {
        case .heading(let title):
            let cell = outlineView.makeView(withIdentifier: Self.headingIdentifier, owner: self) as? SidebarHeadingCellView
                ?? SidebarHeadingCellView(identifier: Self.headingIdentifier)
            cell.titleField.stringValue = title
            return cell
        case .row(let item):
            let cell = outlineView.makeView(withIdentifier: Self.rowIdentifier, owner: self) as? SidebarCellView
                ?? SidebarCellView(identifier: Self.rowIdentifier)
            var canEject = false
            if case .volume(_, true) = item.kind { canEject = true }
            cell.show(title: item.title, image: Self.ownPicture(forRowTitled: item.title) ?? Self.image(for: glyph(for: item)),
                      isDimmed: item.kind == .unresolved, canEject: canEject)
            cell.ejectButton.target = self
            cell.ejectButton.action = #selector(ejectClicked(_:))
            return cell
        }
    }

    /// The picture of a glyph: the symbol as a template, which the sidebar tints. A tag's mark is drawn as
    /// Finder draws it, also a template: its colour comes from the tint (`tintConfigurationForItem`).
    static func image(for glyph: SidebarGlyph) -> NSImage? {
        if let name = glyph.picture, let picture = systemPicture(named: name) { return picture }
        if glyph.symbol == "circle.fill" || glyph.symbol == "circle" { return tagMark(filled: glyph.symbol == "circle.fill") }
        return NSImage(systemSymbolName: glyph.symbol, accessibilityDescription: nil)
    }

    /// A tag's mark as Finder draws it: a dot 14.5 points across for a tag with a colour, a ring as large
    /// with a line of 1.5 points for one without, in the middle of the icon's square. The system symbols are
    /// 19.5 points across there. A template, as large as a large row's icon (the row scales it down for
    /// smaller ones).
    static func tagMark(filled: Bool) -> NSImage {
        if let known = tagMarks[filled] { return known }
        let side: CGFloat = 22, diameter: CGFloat = 14.5
        // (Not tied to the main thread: AppKit may draw an image wherever it draws.)
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { @Sendable _ in
            let box = NSRect(x: (side - diameter) / 2, y: (side - diameter) / 2, width: diameter, height: diameter)
            NSColor.black.set()
            if filled {
                NSBezierPath(ovalIn: box).fill()
            } else {
                let ring = NSBezierPath(ovalIn: box.insetBy(dx: 0.75, dy: 0.75))
                ring.lineWidth = 1.5
                ring.stroke()
            }
            return true
        }
        image.isTemplate = true
        tagMarks[filled] = image
        return image
    }

    private static var tagMarks: [Bool: NSImage] = [:]

    /// One of the system's own sidebar pictures, as a template the sidebar tints; nil when it cannot be
    /// read (the row then shows its symbol). Read once each.
    static func systemPicture(named name: String) -> NSImage? {
        if let known = systemPictures[name] { return known }
        let path = SidebarGlyph.picturesFolder + "/" + name + ".icns"
        guard let image = NSImage(contentsOfFile: path), image.isValid else { return nil }
        image.isTemplate = true
        // As large as a large sidebar row's icon; the row scales it down for smaller settings.
        image.size = NSSize(width: 22, height: 22)
        systemPictures[name] = image
        return image
    }

    private static var systemPictures: [String: NSImage] = [:]

    /// Where the user's own sidebar pictures are kept: an image named after a row is that row's icon, drawn
    /// as a template in the sidebar's tint and at the size of the system's glyphs, as the row's own glyph
    /// would be. PDF, PNG or SVG. Read when first needed, and again when the file has changed: a picture
    /// replaced while Explorer runs shows the next time Explorer comes to the front.
    static var ownPicturesFolder: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support", isDirectory: true)
        return support.appendingPathComponent("Explorer/Sidebar Icons", isDirectory: true)
    }()

    /// The user's own picture for a row titled so, or nil.
    static func ownPicture(forRowTitled title: String) -> NSImage? {
        let key = ownPicturesFolder.path + "/" + title
        let stamp = ownPictureStamp(forRowTitled: title)
        if let known = ownPictures[key], known.stamp == stamp { return known.image }
        var found: NSImage?
        if stamp != nil {
            for type in ownPictureTypes {
                let file = ownPicturesFolder.appendingPathComponent(title + "." + type)
                guard let image = NSImage(contentsOf: file), image.isValid else { continue }
                image.isTemplate = true
                image.size = NSSize(width: 22, height: 22)
                found = image
                break
            }
        }
        ownPictures[key] = (found, stamp)
        return found
    }

    private static let ownPictureTypes = ["pdf", "png", "svg"]

    /// When the files that could be a row's picture were last changed; nil when it has none. (A title that
    /// is no file name, with a "/" in it, has no picture.)
    private static func ownPictureStamp(forRowTitled title: String) -> String? {
        guard !title.isEmpty, !title.contains("/") else { return nil }
        var stamp = ""
        for type in ownPictureTypes {
            let file = ownPicturesFolder.appendingPathComponent(title + "." + type)
            guard let changed = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else { continue }
            stamp += type + " " + String(changed.timeIntervalSinceReferenceDate) + ";"
        }
        return stamp.isEmpty ? nil : stamp
    }

    /// The pictures read so far, each with the state of its files when it was read.
    private static var ownPictures: [String: (image: NSImage?, stamp: String?)] = [:]

    /// Shows a row's own picture afresh where its file was changed, added or taken away since the row was
    /// drawn. Called when Explorer comes to the front.
    func refreshOwnPictures() {
        guard hasLoaded else { return }
        for row in 0..<outlineView.numberOfRows {
            guard let node = outlineView.item(atRow: row) as? SidebarNode, case .row(let item) = node.content,
                  let known = Self.ownPictures[Self.ownPicturesFolder.path + "/" + item.title],
                  known.stamp != Self.ownPictureStamp(forRowTitled: item.title) else { continue }
            outlineView.reloadItem(node)
        }
        if !isApplying { applyHighlight() }
    }

    @objc private func applicationBecameActive(_ notification: Notification) {
        refreshOwnPictures()
    }

    /// A tag's dot keeps its own colour; every other icon takes the sidebar's tint.
    public func outlineView(_ outlineView: NSOutlineView, tintConfigurationForItem item: Any) -> NSTintConfiguration? {
        guard let node = item as? SidebarNode, let item = node.item else { return nil }
        if let number = glyph(for: item).labelNumber, let color = TagPalette.color(forLabelNumber: number) {
            return NSTintConfiguration(fixedColor: color)
        }
        if case .tag = item.kind { return .monochrome }
        // Finder colours the icons of Recents, Shared and the favourites with the accent colour and leaves
        // those under Locations grey (seen in an active Finder window, 2026-11-25).
        if let parent = outlineView.parent(forItem: node) as? SidebarNode,
           case .heading(let title) = parent.content, title == "Locations" {
            return .monochrome
        }
        return .default
    }

    /// A section's rows were hidden.
    public func outlineViewItemDidCollapse(_ notification: Notification) {
        sectionToggled(notification, isCollapsed: true)
    }

    /// A section's rows were shown again; the highlighted place may be among them.
    public func outlineViewItemDidExpand(_ notification: Notification) {
        sectionToggled(notification, isCollapsed: false)
        if !isApplying {
            applyHighlight()
        }
    }

    /// The user showed or hid a section's rows (the outline view's own Show / Hide on a heading).
    private func sectionToggled(_ notification: Notification, isCollapsed: Bool) {
        guard !isApplying, let node = notification.userInfo?["NSObject"] as? SidebarNode else { return }
        if isCollapsed {
            collapsed.insert(node.id)
        } else {
            collapsed.remove(node.id)
        }
        if services.savesInterfaceState {
            services.store.set(collapsed.sorted(), forKey: Self.collapsedKey)
        }
    }

    // MARK: Looking things up

    /// The glyph for a row; for a volume, by what kind of volume the monitor says it is.
    func glyph(for item: SidebarItem) -> SidebarGlyph {
        guard case .volume(let url, _) = item.kind else { return glyphs.glyph(for: item) }
        let volume = volumes.volumes.first { $0.url.path == url.standardizedFileURL.path }
        return glyphs.glyph(for: item, volumeKind: volume?.kind, isStartupDisk: volume?.isRootFileSystem ?? false)
    }
}
