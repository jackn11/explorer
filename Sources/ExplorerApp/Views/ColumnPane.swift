import AppKit
import ExplorerCore

/// What a column pane tells the strip it sits in.
protocol ColumnPaneOwner: AnyObject {
    /// The pane's selection is no longer the same items. `lost` are selected items the pane's list no
    /// longer shows; `lostByRemoval` says they were named as removed (rather than the list being replaced).
    func paneSelectionChanged(_ pane: ColumnPane, cause: ColumnPane.Cause, lost: [ItemRef], lostByRemoval: Bool)
    /// A click that left the selection as it was (on the row that was selected already, or on empty space
    /// with nothing selected).
    func paneWasClicked(_ pane: ColumnPane)
    /// The pane's rows or its state changed.
    func paneContentChanged(_ pane: ColumnPane)
    /// The pane's folder is at another URL now (renamed, moved, or reached through a symbolic link).
    func paneRelocated(_ pane: ColumnPane)
    /// The pane's folder was there and is gone.
    func paneFolderVanished(_ pane: ColumnPane)
    func pane(_ pane: ColumnPane, open items: [FileItem], modifiers: NSEvent.ModifierFlags)
    func pane(_ pane: ColumnPane, menuFor items: [FileItem]) -> NSMenu?
    func paneBeginPathEntry(with text: String)
    func paneToggleQuickLook()
    func paneOpenSelection(modifiers: NSEvent.ModifierFlags)
    /// Return was pressed in a pane: rename the selected item.
    func paneBeginRename()
    /// A name was edited in place and committed.
    func pane(_ pane: ColumnPane, rename item: FileItem, to name: String)
    /// Files were dropped on the pane (on a folder row, or on the pane for its own folder).
    func pane(_ pane: ColumnPane, drop urls: [URL], into folder: URL, action: DropAction)
    /// Files were dropped on an application's row: they are opened with it.
    func pane(_ pane: ColumnPane, open urls: [URL], withApplication app: URL)
    /// Files another app had promised were dropped on the pane and have been written by that app.
    func pane(_ pane: ColumnPane, receivedPromisedFiles urls: [URL])
    /// Files another app has promised were dropped on the pane just now (they come later).
    func paneTookPromisedDrop(_ pane: ColumnPane)
    /// Rows dragged out of the pane were dropped on the Trash in the Dock.
    func pane(_ pane: ColumnPane, draggedToTrash urls: [URL])
    /// Right (forward) or Left was pressed in the pane.
    func paneMoveKeyboard(from pane: ColumnPane, forward: Bool)
    func paneGotKeyboard(_ pane: ColumnPane)
    /// The pane's divider is being dragged to make the pane `width` wide. `allPanes` when Option is held;
    /// `finished` when the mouse button was released.
    func pane(_ pane: ColumnPane, resizeTo width: CGFloat, allPanes: Bool, finished: Bool)
    /// The pane's divider was double-clicked: fit the names.
    func paneFitWidth(_ pane: ColumnPane, allPanes: Bool)
    /// A mostly-horizontal scroll over the pane: it belongs to the strip.
    func paneScrollStrip(with event: NSEvent)
}

/// The rows of a column pane while its items stand under group headings (Finder's Use Groups): each row is
/// a heading or one of the list's items.
nonisolated struct ColumnRowMap: Equatable {
    enum Row: Equatable {
        case heading(String)
        /// An item, by its place in the pane's list.
        case item(Int)
    }

    private(set) var rows: [Row] = []
    /// The row of each item of the list, by its place there.
    private(set) var rowOfItem: [Int]

    /// `groups`: for each heading, the places in the list of the items under it (`Grouping.rows(of:)`).
    init(groups: [(title: String, rows: [Int])], itemCount: Int) {
        rowOfItem = Array(repeating: -1, count: itemCount)
        rows.reserveCapacity(itemCount + groups.count)
        for group in groups {
            rows.append(.heading(group.title))
            // (An item with several tags has a row under each of them; the first is the one it is found at.)
            for index in group.rows where rowOfItem.indices.contains(index) {
                if rowOfItem[index] < 0 { rowOfItem[index] = rows.count }
                rows.append(.item(index))
            }
        }
        // (Every item is in a group; one that were not would still have its row, at the end.)
        for index in rowOfItem.indices where rowOfItem[index] < 0 {
            rowOfItem[index] = rows.count
            rows.append(.item(index))
        }
    }

    func itemIndex(atRow row: Int) -> Int? {
        guard rows.indices.contains(row), case .item(let index) = rows[row] else { return nil }
        return index
    }

    func heading(atRow row: Int) -> String? {
        guard rows.indices.contains(row), case .heading(let title) = rows[row] else { return nil }
        return title
    }

    func row(ofItemAt index: Int) -> Int? {
        rowOfItem.indices.contains(index) ? rowOfItem[index] : nil
    }

    /// The first row that is an item.
    var firstItemRow: Int? {
        rows.firstIndex { row in
            if case .item = row { return true }
            return false
        }
    }
}

/// One pane of column view: the files of one place in a single-column table, with the divider that
/// resizes it on its right edge.
final class ColumnPane: NSObject, NSTableViewDataSource, NSTableViewDelegate, FileViewKeyResponder {
    /// Why a pane's selection changed.
    enum Cause {
        /// A click or a key.
        case user
        /// The window asked for it (`show`, `select`), or the pane selected the folder the next pane shows.
        case program
        /// Something happened on disk.
        case disk
    }

    /// No pane is made narrower than this.
    static let minimumWidth: CGFloat = 120

    /// The place whose items the pane shows. Changes only when its folder moves.
    private(set) var location: Location
    let list: ItemList
    let view = ColumnPaneView()
    let table = FileTableView()
    /// Whether rows carry their cloud mark: in folders, not in the places that are searches (Recents,
    /// Shared, a tag, a search), where Finder shows none.
    var showsCloudMarks: Bool { !location.isSearch }
    /// How much higher a pane's rows start than a table's would by itself (see `loadView`): the 4 points
    /// between a table's 10 and Finder's 6, and the point of room the strip keeps under the toolbar.
    static let rowsRaisedBy: CGFloat = 4 + ColumnStripViewController.roomUnderToolbar
    let scrollView = ColumnPaneScrollView()
    /// True for a pane opened by selecting a link to a folder, until its listing has said where the folder
    /// really is (`relocated(to:)`).
    var opensThroughLink = false
    /// A row to bring into view when the pane next has its size (see `reveal`).
    private var rowToReveal: Int?
    let resizeHandle = ColumnResizeHandle()
    /// The line shown in place of rows when the place could not be listed.
    let message = FileViewMessages.makeLabel()
    weak var owner: (any ColumnPaneOwner)?
    /// The folder the next pane shows, for every pane but the last. Its row is this pane's selection
    /// whenever the pane lists it: at the first listing, after a rename, when hidden files are switched on.
    var chainTarget: URL?

    private let updater: FileTableUpdater
    private let keys = FileViewKeyHandler()
    private let icons: any IconProviding
    private let tagColors: any TagColorProviding
    private let applicationName: @Sendable (FileItem) -> String?
    private let volumePlace: @Sendable (FileItem) -> VolumePlace?
    private let settings: SettingsStore
    private var metrics: FileRowMetrics
    /// Items the window asked to have selected and that have not all been listed yet.
    private var wanted: [URL] = []
    /// True once the first listing was complete.
    private(set) var hasLoaded = false
    /// How wide the strip makes the pane.
    var width: CGFloat = 245
    /// The mouse-down during which the selection last changed.
    private var selectionChangedInClick: NSEvent?
    private var widthAtDragStart: CGFloat = 0
    private(set) var isStarted = false

    init(location: Location, services: AppServices, sort: SortRule, showsHidden: Bool, metrics: FileRowMetrics) {
        self.location = location
        self.metrics = metrics
        icons = services.icons
        tagColors = services.tagColors
        applicationName = services.applicationName
        volumePlace = services.volumePlace
        settings = services.settings
        list = services.sources.list(for: location, sort: sort, showsHidden: showsHidden)
        updater = FileTableUpdater(table: table, list: list)
        super.init()
        table.renameOnClick = { [weak self] in self?.owner?.paneBeginRename() }
        updater.rowBeingEdited = { [weak self] in
            guard let self, let cell = self.renamingCell, cell.isRenaming else { return nil }
            let row = self.table.row(for: cell)
            return row >= 0 ? row : nil
        }

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        FileTables.configure(table, metrics: metrics)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked(_:))
        table.doubleAction = #selector(doubleClicked(_:))
        table.keys = keys
        keys.view = table
        // A drag that rests on a folder's row selects it, which shows what is in it in the next column:
        // Finder's spring-loaded columns.
        table.spring.target = { [weak self] point in
            guard let self, let item = self.item(atRow: self.table.row(at: point)), item.isFolder, !item.isPackage else { return nil }
            return item.url.path
        }
        table.spring.open = { [weak self] folder in
            guard let self, let path = folder as? String, let index = self.list.items.firstIndex(where: { $0.url.path == path }),
                  let row = self.row(ofItemAt: index) else { return }
            self.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        keys.responder = self
        keys.returnOpens = { [weak self] in self?.settings.current.returnOpens ?? true }
        table.extraKeys = { [weak self] event in self?.arrowKey(event) ?? false }
        table.contextMenu = { [weak self] row in self?.menu(forRow: row) }
        table.didBecomeFirstResponder = { [weak self] in
            guard let self else { return }
            self.owner?.paneGotKeyboard(self)
        }
        // To assistive apps each column is a list, as Finder's are.
        table.setAccessibilityRole(.list)
        table.setAccessibilityLabel(Self.name(of: location))

        scrollView.documentView = table
        // Finder's columns start their rows 6 points under the toolbar; a table without a header starts
        // them 10 under its scroll view's top (both measured). So the scroll view begins above the pane by
        // the difference (`rowsRaisedBy`, `ColumnPaneView.placeSubviews`), where the strip cuts it off, and
        // its scroll bar is set in by as much. Nothing else insets the rows: the pane stands under the
        // toolbar, not behind it, and above the bars at the window's foot.
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.scrollerInsets = NSEdgeInsets(top: Self.rowsRaisedBy, left: 0, bottom: 0, right: 0)
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        // With a mouse (scroll bars always shown) Finder gives every column its scroll bar's track, a short
        // column too, and keeps the arrows and the selection clear of it (seen 2026-11-26); with a trackpad
        // the bars come and go. `ColumnPaneScrollView` follows the system's choice when it changes.
        scrollView.autohidesScrollers = scrollView.scrollerStyle == .overlay
        scrollView.horizontalScrollElasticity = .none
        scrollView.drawsBackground = false
        scrollView.strip = { [weak self] event in self?.owner?.paneScrollStrip(with: event) }

        resizeHandle.begin = { [weak self] in
            guard let self else { return }
            self.widthAtDragStart = self.width
        }
        resizeHandle.drag = { [weak self] delta, allPanes, finished in
            guard let self else { return }
            self.owner?.pane(self, resizeTo: self.widthAtDragStart + delta, allPanes: allPanes, finished: finished)
        }
        resizeHandle.fit = { [weak self] allPanes in
            guard let self else { return }
            self.owner?.paneFitWidth(self, allPanes: allPanes)
        }

        view.install(scrollView: scrollView, handle: resizeHandle, message: message)
        view.barsAlwaysShown = scrollView.scrollerStyle == .legacy
        scrollView.styleChanged = { [weak self] style in self?.view.barsAlwaysShown = style == .legacy }
        view.onResize = { [weak self] in self?.table.sizeLastColumnToFit() }
        view.onLayout = { [weak self] in self?.paneDidLayout() }

        list.onChange = { [weak self] change in self?.listChanged(change) }
        list.onRelocated = { [weak self] url in self?.relocated(to: url) }
    }

    /// Starts listing. Until then the pane is empty.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        list.start()
    }

    /// Stops listing and watching for good.
    func stop() {
        list.stop()
    }

    /// The pane's folder, when its place is one.
    var folderURL: URL? { location.folderURL }

    /// What a place is called, for assistive apps.
    private static func name(of location: Location) -> String {
        switch location {
        case .folder(let url): return url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent
        case .computer: return "Computer"
        case .recents: return "Recents"
        case .shared: return "Shared"
        case .airDrop: return "AirDrop"
        case .network: return "Network"
        case .filing: return "Filing"
        case .savedSearch(let url): return url.deletingPathExtension().lastPathComponent
        case .tag(let name): return name
        case .search(let text, _, _, let kind):
            return !text.isEmpty ? text : kind == .semantic ? "Semantic Search" : "Search"
        }
    }

    // MARK: Rows and items

    /// What the rows are grouped by: Finder's View > Use Groups and Group By, which every column follows.
    /// Under headings a row of the table is a heading or an item (`rowMap`); the items of a group keep the
    /// list's order.
    var group: GroupKey = .none {
        didSet {
            guard group != oldValue else { return }
            regroup()
        }
    }

    /// The rows while they stand under headings; nil while every row is an item of the list, in its order
    /// (the usual state, in which nothing is paid for this).
    private(set) var rowMap: ColumnRowMap?

    /// Which items can be selected, where not every item can (`BrowserContentView.canSelectItem`): the
    /// others are drawn dimmed and passed by. Nil: every item.
    var canSelectItem: ((FileItem) -> Bool)? {
        didSet { table.reloadData() }
    }

    /// False for a row nobody can select: a heading, or an item the pane's rule passes by.
    private func canSelect(row: Int) -> Bool {
        if rowMap?.heading(atRow: row) != nil { return false }
        guard let canSelectItem else { return true }
        return item(atRow: row).map(canSelectItem) ?? false
    }

    /// Works out the rows for the list as it is now. Returns whether any row is another than before.
    private func rebuildRowMap() -> Bool {
        let grouping = Grouping(key: group, tagOrder: tagColors.tagNames, applicationName: applicationName, volumePlace: volumePlace)
        guard grouping.makesHeadings else {
            let had = rowMap != nil
            rowMap = nil
            return had
        }
        let items = list.items
        let new = ColumnRowMap(groups: grouping.rows(of: items), itemCount: items.count)
        let changed = new != rowMap
        rowMap = new
        return changed
    }

    /// The grouping changed: the headings come, change or go, with the same items selected.
    private func regroup() {
        let selected = updater.selection
        if isRenaming { cancelRename() }
        let changed = rebuildRowMap()
        if rowMap == nil {
            updater.mapping = nil
        } else {
            updater.mapping = FileTableUpdater.RowMapping(
                itemIndex: { [weak self] row in self?.rowMap?.itemIndex(atRow: row) },
                row: { [weak self] index in self?.rowMap?.row(ofItemAt: index) },
                rebuild: { [weak self] in self?.rebuildRowMap() ?? false },
                willReload: { [weak self] in
                    guard let self, self.isRenaming else { return }
                    self.cancelRename()
                })
        }
        guard changed else { return }
        updater.reload(selecting: selected)
        if let first = table.selectedRowIndexes.first { table.scrollRowToVisible(first) }
        owner?.paneContentChanged(self)
    }

    /// The place in the list of the item a row shows; nil for a heading and for no row at all.
    private func itemIndex(atRow row: Int) -> Int? {
        guard row >= 0 else { return nil }
        if let rowMap { return rowMap.itemIndex(atRow: row) }
        return row < list.items.count ? row : nil
    }

    /// The item a row shows.
    func item(atRow row: Int) -> FileItem? {
        guard let index = itemIndex(atRow: row) else { return nil }
        let items = list.items
        return items.indices.contains(index) ? items[index] : nil
    }

    /// The row of the item at a place in the list.
    private func row(ofItemAt index: Int) -> Int? {
        if let rowMap { return rowMap.row(ofItemAt: index) }
        return index
    }

    private func rows(ofItemsAt places: IndexSet) -> IndexSet {
        guard let rowMap else { return places }
        var rows = IndexSet()
        for place in places {
            if let row = rowMap.row(ofItemAt: place) { rows.insert(row) }
        }
        return rows
    }

    /// The first row that is an item.
    private var firstItemRow: Int? {
        if let rowMap { return rowMap.firstItemRow }
        return table.numberOfRows > 0 ? 0 : nil
    }

    // MARK: Selection

    /// The selected items, in row order, each once (under headings an item with several tags has a row
    /// under each of them).
    var selectedItems: [FileItem] {
        guard rowMap != nil else { return table.selectedRowIndexes.compactMap { item(atRow: $0) } }
        var seen: Set<Int> = []
        let items = list.items
        return table.selectedRowIndexes.compactMap { row in
            guard let index = itemIndex(atRow: row), items.indices.contains(index), seen.insert(index).inserted else { return nil }
            return items[index]
        }
    }

    var selectedCount: Int { rowMap == nil ? table.numberOfSelectedRows : selectedItems.count }

    /// Selects exactly the items the window asked for (those that are listed), and scrolls the first one
    /// into view. While the pane is still being listed, the ones that arrive later are selected then.
    func select(_ urls: [URL]) {
        wanted = urls
        let changed: Bool
        if urls.isEmpty {
            changed = !table.selectedRowIndexes.isEmpty
            if changed { updater.select(IndexSet()) }
        } else {
            changed = selectWanted()
        }
        if changed {
            owner?.paneSelectionChanged(self, cause: .program, lost: [], lostByRemoval: false)
        }
    }

    /// Brings a row the program selected into view, now and once more when the pane next gets its size:
    /// a table that has not been laid out yet does not scroll (a file opened from another app was selected
    /// in its column but out of sight, where Finder shows it; seen side by side, 2026-11-25).
    private func reveal(_ row: Int) {
        table.scrollRowToVisible(row)
        rowToReveal = row
    }

    /// Called when the pane's view has been laid out.
    func paneDidLayout() {
        guard let row = rowToReveal, scrollView.contentView.bounds.height > 0 else { return }
        rowToReveal = nil
        guard row < table.numberOfRows, table.selectedRowIndexes.contains(row) else { return }
        table.scrollRowToVisible(row)
    }

    /// The first row that can be selected; nil where none can be.
    private var firstSelectableRow: Int? {
        guard let first = firstItemRow else { return nil }
        return (first..<table.numberOfRows).first { canSelect(row: $0) }
    }

    /// Whether the user moving into the pane with the Right key has a row to land on.
    var hasRowToSelect: Bool { firstSelectableRow != nil }

    /// Selects the first row that can be selected, as the user moving into the pane with the Right key.
    func selectFirstRowAsUser() {
        guard let row = firstSelectableRow else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        // (With a heading over the first item, the heading comes into view with it.)
        if row == firstItemRow, row > 0 { table.scrollRowToVisible(0) }
    }

    /// Deselects everything, as the user leaving the pane with the Left key.
    func deselectAllAsUser() {
        table.deselectAll(nil)
    }

    /// Selects the wanted items that are listed by now. Once the listing is complete the selection is
    /// exactly those, even when that is none, and nothing more is waited for. Returns true when the
    /// selection changed.
    @discardableResult
    private func selectWanted() -> Bool {
        guard !wanted.isEmpty else { return false }
        let isComplete = list.state != .loading
        let found = rows(ofItemsAt: ItemLookup.rows(for: wanted, in: list, folder: folderURL, thorough: isComplete).rows)
        if isComplete { wanted = [] }
        guard found != table.selectedRowIndexes, isComplete || !found.isEmpty else { return false }
        updater.select(found)
        if let first = found.first { reveal(first) }
        return true
    }

    /// Makes the selection what a pane before the last one must have: the folder the next pane shows,
    /// when it is listed, and nothing when it is not (a row that stayed selected would be a folder the
    /// panes after this one no longer show). Returns true when the selection changed.
    @discardableResult
    private func selectChainTarget() -> Bool {
        guard let chainTarget else { return false }
        let row = rows(ofItemsAt: ItemLookup.rows(for: [chainTarget], in: list, folder: folderURL, thorough: false).rows)
        guard row != table.selectedRowIndexes else { return false }
        updater.select(row)
        if let first = row.first { reveal(first) }
        return true
    }

    /// Called by the strip after it set `chainTarget`.
    func followChain() {
        if selectChainTarget() {
            owner?.paneSelectionChanged(self, cause: .program, lost: [], lostByRemoval: false)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // While a change from disk is being applied, or code is selecting, whoever is doing that reports.
        guard !updater.isBusy else { return }
        updater.selectionDidChange()
        wanted = []
        selectionChangedInClick = table.mouseDownEvent
        owner?.paneSelectionChanged(self, cause: .user, lost: [], lostByRemoval: false)
    }

    // MARK: Following the list

    private func listChanged(_ change: ItemList.Change) {
        guard let update = LiveUpdate(change) else {
            stateChanged()
            return
        }
        // A change that reloads every row would take a name editor away; the edit is given up first.
        // (Under headings the updater says when it is about to reload: `RowMapping.willReload`.)
        if isRenaming, !update.appliesAsRows, rowMap == nil { cancelRename() }
        let outcome = updater.apply(update) { [table] row in
            // Under headings the first row in view may be a heading: the item under it stands for it.
            for candidate in row..<max(row, min(row + 2, table.numberOfRows)) {
                if let item = (table.view(atColumn: 0, row: candidate, makeIfNecessary: false) as? FileNameCellView)?.item {
                    return ItemRef(item)
                }
            }
            return nil
        }
        // A pane before the last one selects the next pane's folder when it is listed and has nothing
        // selected (the first listing, a rename, hidden files switched on).
        let selectedByCode = selectAwaited() || selectWanted() || (table.selectedRowIndexes.isEmpty && selectChainTarget())
        owner?.paneContentChanged(self)
        if outcome.selectionChanged || selectedByCode {
            let cause: Cause = outcome.selectionChanged ? .disk : .program
            owner?.paneSelectionChanged(self, cause: cause, lost: outcome.lost, lostByRemoval: outcome.lostByRemoval)
        }
    }

    private func stateChanged() {
        FileViewMessages.show(list.state, in: message)
        switch list.state {
        case .loading:
            break
        case .loaded:
            hasLoaded = true
            // The last try for what the window wanted selected, now that every item is here.
            if selectWanted() {
                owner?.paneSelectionChanged(self, cause: .program, lost: [], lostByRemoval: false)
            }
        case .failed(let failure):
            wanted = []
            if case .notFound = failure, hasLoaded {
                owner?.paneContentChanged(self)
                owner?.paneFolderVanished(self)
                return
            }
        }
        owner?.paneContentChanged(self)
    }

    private func relocated(to url: URL) {
        // A column opened through a link shows its folder under the link's own path, as Finder's does: the
        // listing's first word that the folder really is elsewhere (where the link leads) is not followed,
        // or the columns would jump to the link's target (found in review, 2026-11-26).
        if opensThroughLink {
            opensThroughLink = false
            return
        }
        guard Location.folder(url) != location else { return }
        location = .folder(url)
        table.setAccessibilityLabel(Self.name(of: location))
        owner?.paneRelocated(self)
    }

    // MARK: Settings

    var sort: SortRule {
        get { list.sort }
        set { list.sort = newValue }
    }

    var showsHidden: Bool {
        get { list.showsHidden }
        set { list.showsHidden = newValue }
    }

    /// A new text size: rows change height, cells are made again.
    func apply(_ metrics: FileRowMetrics) {
        guard metrics != self.metrics else { return }
        self.metrics = metrics
        FileTables.applyMetrics(metrics, to: table)
        updater.reloadKeepingSelection()
    }

    /// Makes the rows in view again: something a row reads when it is made has changed (a setting).
    func reloadRowsInView() {
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0 else { return }
        table.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<(visible.location + visible.length)),
                         columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
    }

    // MARK: Rows

    func numberOfRows(in tableView: NSTableView) -> Int {
        rowMap?.rows.count ?? list.items.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if let title = rowMap?.heading(atRow: row) {
            let heading = (tableView.makeView(withIdentifier: ListGroupHeadingView.reuseIdentifier, owner: nil) as? ListGroupHeadingView)
                ?? ListGroupHeadingView(frame: .zero)
            heading.label.font = .systemFont(ofSize: metrics.font.pointSize, weight: .semibold)
            heading.label.stringValue = title
            heading.inset = headingInset
            return heading
        }
        guard let item = item(atRow: row) else { return nil }
        let cell = (tableView.makeView(withIdentifier: FileNameCellView.reuseIdentifier, owner: nil) as? FileNameCellView)
            ?? FileNameCellView(frame: .zero)
        cell.show(item, metrics: metrics, showsFolderArrow: true, showsThumbnail: settings.current.columnShowsThumbnails,
                  showsCloudMark: showsCloudMarks, dimmed: !(canSelectItem?(item) ?? true), icons: icons, tagColors: tagColors)
        return cell
    }

    /// Where a heading's words start, from the row's left edge: where the icons of the names start.
    private var headingInset: CGFloat {
        guard let row = firstItemRow, row < table.numberOfRows else { return 16 }
        return table.frameOfCell(atColumn: 0, row: row).minX + metrics.leadingPadding
    }

    // Headings: rows across the whole width that nobody can select.
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        rowMap?.heading(atRow: row) != nil
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        canSelect(row: row)
    }

    /// Every change of the selection the user makes (Shift-click, Select All) leaves out the rows nobody can
    /// select; one that would select only such rows (a click on one) changes nothing.
    func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        guard rowMap != nil || canSelectItem != nil else { return proposed }
        let allowed = proposed.filteredIndexSet { canSelect(row: $0) }
        return allowed.isEmpty && !proposed.isEmpty ? tableView.selectedRowIndexes : allowed
    }

    /// Typing the start of a name selects it: AppKit's own type-select, told what each row is called.
    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        guard canSelect(row: row) else { return nil }
        return item(atRow: row)?.displayName
    }

    /// A dragged row carries its file's URL.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard let item = item(atRow: row) else { return nil }
        return FileTables.pasteboardWriter(for: item)
    }

    /// A drag of the pane's rows is over, wherever it ended.
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragOutEnded(operation, carrying: session.draggingPasteboard)
    }

    /// What follows a drag of the pane's rows: ended on the Trash in the Dock, the dragged items go to the
    /// Trash.
    func dragOutEnded(_ operation: NSDragOperation, carrying pasteboard: NSPasteboard) {
        let trashed = FileDrags.filesDroppedOnTrash(operation: operation, pasteboard: pasteboard)
        if !trashed.isEmpty { owner?.pane(self, draggedToTrash: trashed) }
    }

    // MARK: Drops

    let drops = FileDrops()

    /// Where a drop goes: on a folder's row, into that folder; anywhere else in the pane, into the pane's
    /// own folder. Nil for a pane that is not a folder (Recents, a search).
    private func dropTarget(row: Int, operation: NSTableView.DropOperation) -> (row: Int, folder: URL)? {
        if operation == .on, let item = item(atRow: row), item.isFolder, !item.isPackage {
            return (row, item.url)
        }
        guard let folder = folderURL else { return nil }
        return (-1, folder)
    }

    /// The application a drop on `row` would open the files with, when that row is an application.
    private func applicationTarget(row: Int, operation: NSTableView.DropOperation) -> URL? {
        guard operation == .on, let item = item(atRow: row), item.isApplication else { return nil }
        return item.url
    }

    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        // The folder dialog, and a drag from elsewhere: nothing is moved, and the dialog goes to what is
        // dropped (the whole pane is highlighted, and the pointer gets no badge).
        if FileDrops.folderDialog(takingFromElsewhere: info) != nil {
            guard !FileDrops.urls(in: info).isEmpty else { return [] }
            tableView.setDropRow(-1, dropOperation: .on)
            return .generic
        }
        // On an application: the files are opened with it (no badge on the pointer, as in Finder).
        if let app = applicationTarget(row: row, operation: operation), drops.canOpen(info, with: app) {
            tableView.setDropRow(row, dropOperation: .on)
            return .generic
        }
        guard let target = dropTarget(row: row, operation: operation) else { return [] }
        let action = drops.action(for: info, into: target.folder)
        guard action != .none else { return [] }
        // The whole pane is highlighted for its own folder, the row for a folder row.
        tableView.setDropRow(target.row, dropOperation: .on)
        return FileDrops.operation(for: action)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
                   dropOperation operation: NSTableView.DropOperation) -> Bool {
        if let dialog = FileDrops.folderDialog(takingFromElsewhere: info) {
            return dialog.showDropped(FileDrops.urls(in: info))
        }
        if let app = applicationTarget(row: row, operation: operation), drops.canOpen(info, with: app) {
            owner?.pane(self, open: FileDrops.urls(in: info), withApplication: app)
            return true
        }
        guard let target = dropTarget(row: row, operation: operation) else { return false }
        let action = drops.action(for: info, into: target.folder)
        guard action != .none else { return false }
        if drops.carriesPromises(info) {
            drops.receivePromises(info, into: target.folder) { [weak self] urls in
                guard let self else { return }
                self.owner?.pane(self, receivedPromisedFiles: urls)
            }
            owner?.paneTookPromisedDrop(self)
            return true
        }
        owner?.pane(self, drop: FileDrops.urls(in: info), into: target.folder, action: action)
        return true
    }

    /// The row of an item, when the pane lists it.
    func row(of url: URL) -> Int? {
        list.index(of: url).flatMap { row(ofItemAt: $0) }
    }

    /// The cell of a row, when that row is on screen.
    func cell(atRow row: Int) -> FileNameCellView? {
        guard row >= 0, row < table.numberOfRows else { return nil }
        return table.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileNameCellView
    }

    // MARK: Clicks and keys

    /// The table's action: a click has ended. Only a click that left the selection as it was is passed
    /// on (one that changed it has been reported as a selection change already).
    @objc private func clicked(_ sender: Any?) {
        let changedSelection = selectionChangedInClick != nil && selectionChangedInClick === table.mouseDownEvent
        selectionChangedInClick = nil
        if !changedSelection { owner?.paneWasClicked(self) }
    }

    @objc private func doubleClicked(_ sender: Any?) {
        let chosen = FileTables.rowsToOpen(in: table).compactMap { item(atRow: $0) }
        guard !chosen.isEmpty else { return }
        owner?.pane(self, open: chosen, modifiers: FileTables.clickModifiers(in: table))
    }

    private func menu(forRow row: Int) -> NSMenu? {
        owner?.pane(self, menuFor: row >= 0 ? selectedItems : [])
    }

    /// Right and Left belong to the strip: they move the keyboard between panes. Taken even when there is
    /// nowhere to go, so that the key never ends as the window's alert sound.
    private func arrowKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        switch event.keyCode {
        case 124: owner?.paneMoveKeyboard(from: self, forward: true)
        case 123: owner?.paneMoveKeyboard(from: self, forward: false)
        default: return false
        }
        return true
    }

    func beginPathEntry(with text: String) {
        owner?.paneBeginPathEntry(with: text)
    }

    func toggleQuickLook() {
        owner?.paneToggleQuickLook()
    }

    func openSelection(modifiers: NSEvent.ModifierFlags) {
        owner?.paneOpenSelection(modifiers: modifiers)
    }

    func beginRename() {
        owner?.paneBeginRename()
    }

    // MARK: Renaming

    /// The cell whose name is being edited, if any.
    private weak var renamingCell: FileNameCellView?

    var isRenaming: Bool { renamingCell?.isRenaming == true }

    /// Starts renaming the pane's one selected item in place. `text`: what the editor starts with (the
    /// item's name when nil). Returns whether an editor opened.
    @discardableResult
    func beginRename(with text: String?) -> Bool {
        guard table.numberOfSelectedRows == 1, let row = table.selectedRowIndexes.first, item(atRow: row) != nil else { return false }
        table.scrollRowToVisible(row)
        guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? FileNameCellView, let item = cell.item else { return false }
        renamingCell = cell
        let opened = cell.beginRename(text: text) { [weak self] typed in
            guard let self else { return }
            self.renamingCell = nil
            // The keyboard goes back to the rows, unless the user took it elsewhere to end the edit.
            if let window = self.table.window, window.firstResponder === window { window.makeFirstResponder(self.table) }
            if let typed { self.owner?.pane(self, rename: item, to: typed) }
        }
        if !opened { renamingCell = nil }
        return opened
    }

    func cancelRename() {
        renamingCell?.cancelRename()
    }

    /// An item to select as soon as the list shows it (it was just renamed or made), whether to start
    /// renaming it then, and how long to wait for it.
    private var awaited: (url: URL, renames: Bool, until: Date)?

    /// Selects the item as soon as the pane lists it; with `renaming` its name is edited then.
    func selectWhenListed(_ url: URL, renaming: Bool = false) {
        awaited = (url, renaming, Date().addingTimeInterval(5))
        if selectAwaited() {
            owner?.paneSelectionChanged(self, cause: .program, lost: [], lostByRemoval: false)
        }
    }

    /// Returns true when the selection changed.
    @discardableResult
    private func selectAwaited() -> Bool {
        guard let awaited else { return false }
        guard Date() <= awaited.until else {
            self.awaited = nil
            return false
        }
        guard let index = list.index(of: awaited.url), let row = row(ofItemAt: index) else { return false }
        self.awaited = nil
        let rows = IndexSet(integer: row)
        let changed = table.selectedRowIndexes != rows
        if changed { updater.select(rows) }
        table.scrollRowToVisible(row)
        if awaited.renames {
            // After this pass of the list's change is done with (the row's cell must exist first).
            Task { [weak self] in self?.beginRename(with: nil) }
        }
        return changed
    }

    /// Puts the item's own name back in its row, after a rename that did not happen.
    func showNameAgain(of url: URL) {
        guard let row = row(of: url) else { return }
        table.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
    }

    /// Tab and Shift-Tab: the next or previous item by name becomes the selection.
    func selectAdjacentByName(forward: Bool) {
        let current = (forward ? table.selectedRowIndexes.last : table.selectedRowIndexes.first).flatMap { itemIndex(atRow: $0) }
        guard let index = ItemLookup.adjacentByName(to: current, forward: forward, in: list.items, sortedBy: list.sort,
                                                    selectable: canSelectItem),
              let row = row(ofItemAt: index) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    // MARK: Width

    /// True once the pane lists something (an empty pane has no names to be fitted to).
    var hasItems: Bool { !list.items.isEmpty }

    /// The width at which the pane shows its widest name in full.
    ///
    /// The widest name is all but always among the longest ones, so only the 200 longest are measured:
    /// measuring every name of a folder with a hundred thousand items would take most of a second.
    func widthToFitNames() -> CGFloat {
        let items = list.items
        guard !items.isEmpty else { return Self.minimumWidth }
        var candidates = Array(items.indices)
        if candidates.count > 200 {
            candidates.sort { items[$0].displayName.utf16.count > items[$1].displayName.utf16.count }
            candidates.removeSubrange(200...)
        }
        let widest = candidates.reduce(CGFloat(0)) { widest, row in
            max(widest, FileNameCellView.fittingWidth(for: items[row], metrics: metrics, showsFolderArrow: true,
                                                      showsCloudMark: showsCloudMarks, tagColors: tagColors))
        }
        // What the pane adds around a cell: the table's row insets and the divider. Read off a row that is
        // an item: under headings the first row is a heading, which is as wide as the table, and the
        // column came out too narrow for its names by the insets.
        let itemRow = rowMap == nil ? 0 : rowMap?.firstItemRow
        let around = itemRow.flatMap { $0 < table.numberOfRows ? view.bounds.width - table.frameOfCell(atColumn: 0, row: $0).width : nil } ?? 33
        return max(Self.minimumWidth, (widest + max(around, 0)).rounded(.up))
    }
}

/// The view of one pane: the table in its scroll view, the divider on the right edge, and the line that
/// replaces the rows when the place could not be listed. The strip sets its frame.
final class ColumnPaneView: NSView {
    var onResize: (() -> Void)?
    /// Called after every layout of the pane.
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }

    private weak var scrollView: NSScrollView?
    private weak var handle: ColumnResizeHandle?

    /// With a mouse (scroll bars always shown) Finder's columns have no line between them: each one's bar
    /// runs on over the line's place to the column's right edge, its rows as wide as before (measured pixel
    /// by pixel, 2026-11-26; `ColumnPaneScrollView.tile`). With a trackpad the line is there.
    var barsAlwaysShown = false {
        didSet {
            guard barsAlwaysShown != oldValue else { return }
            handle?.showsLine = !barsAlwaysShown
        }
    }

    func install(scrollView: NSScrollView, handle: ColumnResizeHandle, message: NSTextField) {
        self.scrollView = scrollView
        self.handle = handle
        addSubview(scrollView)
        addSubview(handle)
        FileViewMessages.install(message, in: self)
        placeSubviews()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        placeSubviews()
        if widthChanged { onResize?() }
    }

    /// The table fills the pane up to the divider's line; the strip the divider can be grabbed in lies
    /// over the table's right edge.
    private func placeSubviews() {
        // (The scroll view starts above the pane by as much as the rows are raised: see `ColumnPane`.)
        scrollView?.frame = NSRect(x: 0, y: 0, width: max(bounds.width - 1, 0), height: bounds.height + ColumnPane.rowsRaisedBy)
        handle?.frame = NSRect(x: bounds.width - ColumnResizeHandle.thickness, y: 0,
                               width: ColumnResizeHandle.thickness, height: bounds.height)
    }
}

/// A pane's scroll view. It scrolls up and down itself and hands sideways gestures to the strip, so that
/// two fingers moved sideways over any pane scroll the columns.
final class ColumnPaneScrollView: NSScrollView {
    /// Where sideways scrolling goes.
    var strip: ((NSEvent) -> Void)?

    /// A mouse plugged in or taken away changes the system's scroll bars, and AppKit sets each scroll view's
    /// style: a column keeps its track while the bars are always shown, as Finder's do (see `ColumnPane`).
    override var scrollerStyle: NSScroller.Style {
        didSet {
            let hides = scrollerStyle == .overlay
            if autohidesScrollers != hides { autohidesScrollers = hides }
            styleChanged?(scrollerStyle)
        }
    }
    /// Told the new style (the pane drops its line while the bars are always shown).
    var styleChanged: ((NSScroller.Style) -> Void)?

    /// While the bars are always shown, Finder's bar stands a point further right than AppKit puts it, on
    /// the place of the line between columns, which is not drawn then; the rows keep their width (a point
    /// more room cut names a letter later than Finder's, measured 2026-11-26).
    override func tile() {
        super.tile()
        guard scrollerStyle == .legacy, let bar = verticalScroller, !bar.isHidden else { return }
        bar.frame.origin.x += 1
    }

    /// A column under the sidebar's glass keeps its rows where they are: only the toolbar above it insets
    /// them, never the sidebar beside it.
    override var safeAreaInsets: NSEdgeInsets {
        var insets = super.safeAreaInsets
        insets.left = 0
        insets.right = 0
        return insets
    }
    /// A gesture goes one way from start to finish, the glide after the fingers lift included.
    private var gestureIsSideways = false
    /// How many wheel events went to the strip (tests read it: whether a scroll view really moves for an
    /// event made in code depends on the window being on a screen, which test windows are not).
    private(set) var eventsSentToStrip = 0

    override func scrollWheel(with event: NSEvent) {
        let startsGesture = event.phase.contains(.began) || (event.phase.isEmpty && event.momentumPhase.isEmpty)
        if startsGesture {
            gestureIsSideways = Self.isMostlySideways(deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY)
        }
        if gestureIsSideways {
            eventsSentToStrip += 1
            strip?(event)
        } else {
            super.scrollWheel(with: event)
        }
    }

    /// True for a movement that is more sideways than up or down.
    static func isMostlySideways(deltaX: CGFloat, deltaY: CGFloat) -> Bool {
        abs(deltaX) > abs(deltaY)
    }
}

/// The divider on a pane's right edge. Dragging it changes the pane's width, a double-click fits the pane
/// to its names, and with Option either applies to every pane.
final class ColumnResizeHandle: NSView {
    /// How wide the strip is in which the divider can be grabbed. The line itself is one point.
    static let thickness: CGFloat = 6

    /// A drag begins.
    var begin: (() -> Void)?
    /// The mouse moved `delta` points from where the drag began; Option held; button released.
    var drag: ((CGFloat, Bool, Bool) -> Void)?
    /// A double-click; Option held.
    var fit: ((Bool) -> Void)?
    private var startX: CGFloat?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // The divider is not part of what assistive apps read.
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// False while scroll bars are always shown: Finder's columns have no line then (see `ColumnPaneView`).
    var showsLine = true {
        didSet { if showsLine != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard showsLine else { return }
        // As faint as Finder's line between columns (measured on the dark look: 14 levels over the
        // background, where the separator colour gives 21).
        NSColor.separatorColor.withAlphaComponent(0.065).setFill()
        NSRect(x: bounds.maxX - 1, y: bounds.minY, width: 1, height: bounds.height).fill()
    }

    /// The last pane's divider can lie on the window's own edge: there the pointer is the divider's only short
    /// of the strip the window is resized from, which keeps its resize arrows.
    override func resetCursorRects() {
        let own = clearOfTheWindowsEdges(bounds)
        guard !own.isEmpty else { return }
        addCursorRect(own, cursor: NSCursor.columnResize(directions: [.left, .right]))
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 {
            startX = nil
            fit?(event.modifierFlags.contains(.option))
            return
        }
        startX = event.locationInWindow.x
        begin?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startX else { return }
        drag?(event.locationInWindow.x - startX, event.modifierFlags.contains(.option), false)
    }

    override func mouseUp(with event: NSEvent) {
        guard let startX else { return }
        self.startX = nil
        drag?(event.locationInWindow.x - startX, event.modifierFlags.contains(.option), true)
    }
}
