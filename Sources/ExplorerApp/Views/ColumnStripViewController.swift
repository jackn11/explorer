import AppKit
import ExplorerCore

/// Column view: a strip of panes, left to right, one per folder on the way to the place shown, and after
/// them the preview of a selected file.
///
/// Each pane is a table of one folder (`ColumnPane`) with the same name cell the list view uses, which is
/// how Finder's own columns are built. The strip is a horizontal scroll view of our own, so a row that
/// appears in one pane is one row inserted in one table: the other panes, their selections and their scroll
/// positions are not touched.
///
/// The rules that keep the panes in step:
/// - Selecting exactly one folder in a pane shows that folder in the next pane and drops whatever came
///   after. Selecting anything else (a file, several items, nothing) drops the panes after it.
/// - The place shown is the last pane's folder. When that changes because of what the user did, the
///   delegate hears `.browsed`; when it changes because of what happened on disk, `.relocated`.
/// - A pane other than the last has the next pane's folder selected, or nothing when it does not list that
///   folder (a hidden one, or one that was just renamed and has not been listed under its new name yet).
/// - A folder selected for the user (`show`, `select`) in the last pane does not open its own pane: the
///   place shown is what the window asked for. A click on it, or the Right key, opens it.
public final class ColumnStripViewController: NSViewController, BrowserContentView, ColumnPaneOwner {
    public weak var delegate: (any BrowserContentDelegate)?
    public var viewController: NSViewController { self }
    /// The deepest folder that has a pane of its own.
    public private(set) var location: Location = .computer

    /// Applies to every pane.
    public var sort: SortRule {
        didSet {
            guard sort != oldValue else { return }
            for pane in panes { pane.sort = sort }
        }
    }

    /// Applies to every pane.
    public var showsHidden: Bool {
        didSet {
            guard showsHidden != oldValue else { return }
            for pane in panes { pane.showsHidden = showsHidden }
        }
    }

    /// What the rows are grouped by (Finder's View > Use Groups and Group By): every column stands under
    /// the same kind of headings, as Finder's columns do.
    public var group: GroupKey = .none {
        didSet {
            guard group != oldValue else { return }
            for pane in panes { pane.group = group }
        }
    }

    /// Applies to every pane.
    public var canSelectItem: ((FileItem) -> Bool)? {
        didSet {
            for pane in panes { pane.canSelectItem = canSelectItem }
        }
    }

    private let services: AppServices
    /// The panes, left to right.
    private(set) var panes: [ColumnPane] = []
    /// The strip itself: scrolls the panes sideways.
    let scrollView = NSScrollView()
    private let document = NSView()
    /// Covers the part of the view that is behind the toolbar (see `loadView`).
    let toolbarCover = ToolbarCoverView()
    /// How far under the toolbar the strip starts (see `loadView`: no hairline).
    static let roomUnderToolbar: CGFloat = 1
    /// An empty view held to where the sidebar ends: when the sidebar is made wider or narrower it moves,
    /// and the strip is laid out again (`layoutPanes` keeps the first column clear of the sidebar).
    private let sidebarEdge = NSView()
    /// True from a divider's first move under the pointer to its release: the strip keeps its place then.
    private var isDraggingDivider = false
    /// The room beside the sidebar and the sidebar's cover as the columns were last set out for them.
    private var shownRoom: CGFloat = -1
    private var shownCover: CGFloat = 0
    private var metrics: FileRowMetrics
    private var showsPreviewColumn: Bool
    /// Made the first time a file is selected, kept until the view closes.
    private(set) var preview: (any PreviewComponent)?
    /// The file whose preview is the last pane, when there is one.
    private(set) var previewedItem: FileItem?
    /// The pane the keyboard was last in.
    private weak var keyboardPane: ColumnPane?
    /// The place the delegate was last told about (or asked for).
    private var reportedLocation: Location = .computer
    private var reportedSummary: ContentSummary?
    private var isClosed = false

    /// A column view for a window. The sort starts by name, with folders first if the settings say so,
    /// and hidden files show as the settings say; the window changes both through `sort` and `showsHidden`.
    public init(services: AppServices) {
        self.services = services
        let settings = services.settings.current
        sort = SortRule(key: .name, foldersFirst: settings.keepsFoldersOnTop)
        showsHidden = settings.showsHiddenFiles
        metrics = FileRowMetrics(textSize: settings.columnTextSize)
        showsPreviewColumn = settings.columnShowsPreview
        shownThumbnails = settings.columnShowsThumbnails
        super.init(nibName: nil, bundle: nil)
        services.settings.observe(self) { [weak self] settings in self?.settingsChanged(settings) }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }

    public override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        // Whether the bar is there is worked out with the columns (`layoutPanes`): AppKit's own hiding
        // counts the part of the strip under the sidebar as room.
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = false
        scrollView.verticalScrollElasticity = .none
        scrollView.drawsBackground = false
        // The strip never shifts its panes by itself (its one inset, for the sidebar, is set in
        // `layoutPanes`).
        scrollView.automaticallyAdjustsContentInsets = false
        document.frame = NSRect(x: 0, y: 0, width: 1, height: 500)
        document.autoresizingMask = [.height]
        scrollView.documentView = document
        // To assistive apps column view is a browser whose columns are lists, as Finder's is.
        scrollView.setAccessibilityRole(.browser)
        scrollView.setAccessibilityLabel("Columns")
        root.addSubview(scrollView)
        // The preview is the last of the scrolled columns, as Finder's is (`layoutPanes`): columns too wide
        // for the room push it past the window's edge, and the strip scrolls to it.
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            // The strip begins where the toolbar ends (and the tab bar, and a search's scope bar). While it
            // reached up behind the toolbar, the toolbar faded its buttons out and in whenever the strip
            // moved sideways in one slide, as it does when a column opens, and the buttons' glass changed its
            // shade with the columns passing behind it. Photographed while the strip slid, a third of the
            // toolbar's pixels changed, the arrows and the path gone for a moment; with the strip starting
            // under the toolbar not one pixel does (`theToolbarStaysAsItIsWhileTheColumnsScrollSideways`).
            // One point under it, not right at it: along the top of a scroll view that touches the toolbar
            // the system draws a hairline, right across the columns. The window's and the pane's
            // `titlebarSeparatorStyle` set to none did not take it away (tried one by one and together in
            // hidden windows, 2026-11-26); a point of room does.
            scrollView.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: Self.roomUnderToolbar),
            // Above the path bar and the status bar, so the strip's scroller is never under them.
            scrollView.bottomAnchor.constraint(equalTo: root.safeAreaLayoutGuide.bottomAnchor),
        ])
        // The part of the view behind the toolbar, and the point of room under it, is covered with the
        // window's own background. (It went in on 2026-11-25, when the strip still reached up there and
        // the rows of a scrolled column showed through, sharp and bright.)
        toolbarCover.material = .windowBackground
        toolbarCover.blendingMode = .behindWindow
        toolbarCover.state = .followsWindowActiveState
        toolbarCover.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(toolbarCover, positioned: .above, relativeTo: scrollView)
        sidebarEdge.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sidebarEdge)
        NSLayoutConstraint.activate([
            sidebarEdge.leadingAnchor.constraint(equalTo: root.safeAreaLayoutGuide.leadingAnchor),
            sidebarEdge.topAnchor.constraint(equalTo: root.topAnchor),
            sidebarEdge.widthAnchor.constraint(equalToConstant: 0),
            sidebarEdge.heightAnchor.constraint(equalToConstant: 0),
        ])
        NSLayoutConstraint.activate([
            toolbarCover.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbarCover.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toolbarCover.topAnchor.constraint(equalTo: root.topAnchor),
            toolbarCover.bottomAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: Self.roomUnderToolbar),
        ])
        view = root
    }

    public override func viewDidLayout() {
        super.viewDidLayout()
        // (Setting the panes out can change the room the columns have, which is laid out at once, inside
        // this call: that inner pass does not start over.)
        guard !isLayingOut else { return }
        isLayingOut = true
        defer { isLayingOut = false }
        // A window made narrower keeps the same columns at its left edge and cuts off the ones at the
        // right, and the column with the selection is at the right. So when the strip showed its end
        // before the change, it shows its end after it, as Finder's does (the selected file went out of
        // sight in a narrower window; seen in the app, 2026-11-25).
        // (The view's own width, the window's: the columns' room also changes while a divider is dragged,
        // when the preview takes what a column gives up, and that must not scroll anything.)
        // (Whether it showed its end is judged with the width it had then: the clip view has its new width
        // already.)
        let clip = scrollView.contentView
        let wasAtEnd = shownClipWidth > 0 && clip.bounds.minX + shownClipWidth >= document.frame.width - 1
        // The room beside the sidebar changed (the window's width, the sidebar shown, hidden or dragged): the
        // strip is never left scrolled further than its end needs, so with room for every column none stays
        // under the sidebar.
        let room = max(view.bounds.width - view.safeAreaInsets.left, 0)
        let roomChanged = shownRoom >= 0 && (abs(room - shownRoom) > 0.5 || abs(view.safeAreaInsets.left - shownCover) > 0.5)
        layoutPanes(scroll: roomChanged && !isDraggingDivider ? .fit : .keep)
        view.layoutSubtreeIfNeeded()
        let width = view.bounds.width
        // (Made wider, a strip that showed its end shows hidden columns again before the preview grows.
        // The same when the sidebar takes or gives room: the end, where the selection is, stays in view.)
        if width != shownWidth || roomChanged, wasAtEnd, !isDraggingDivider { scrollToEnd() }
        shownWidth = width
    }

    private var isLayingOut = false

    /// The view's width at its last layout, and the strip's width as the columns were last set out.
    private var shownWidth: CGFloat = 0
    private var shownClipWidth: CGFloat = 0

    // MARK: BrowserContentView

    public func show(_ location: Location, selecting urls: [URL]) {
        guard !isClosed else { return }
        loadViewIfNeeded()
        setChain(Self.chain(for: location, places: services.places))
        self.location = panes.last?.location ?? location
        // The window asked for this place: it is not told that the view moved there.
        reportedLocation = self.location
        linkChain()
        showPreviewIfWanted()
        layoutPanes()
        if let last = panes.last {
            // The folder shown cannot be among its own contents (it is what the window remembers as
            // selected when nothing in the folder was).
            last.select(urls.filter { Location.folder($0) != last.location })
        }
        startPanes()
        scrollToEnd()
        reportSummaryIfChanged(always: true)
    }

    public var selectedItems: [FileItem] {
        for pane in panes.reversed() where pane.selectedCount > 0 { return pane.selectedItems }
        return []
    }

    public func select(_ urls: [URL]) {
        panes.last?.select(urls)
    }

    /// The deepest folder's pane: how many items it lists, how many of them are selected, and whether it
    /// is still being read.
    public var summary: ContentSummary {
        guard let last = panes.last else { return ContentSummary() }
        let state: ContentSummary.State
        switch last.list.state {
        case .loading: state = .loading
        case .loaded: state = .loaded
        case .failed(let failure): state = .failed(failure)
        }
        return ContentSummary(state: state, itemCount: last.list.items.count, selectedCount: last.selectedCount)
    }

    public func focus() {
        guard let pane = keyboardTarget else { return }
        view.window?.makeFirstResponder(pane.table)
    }

    public func screenFrame(for url: URL) -> NSRect? {
        guard let window = view.window else { return nil }
        for pane in panes.reversed() {
            guard let row = pane.row(of: url) else { continue }
            let visible = pane.table.rect(ofRow: row).intersection(pane.table.visibleRect)
            guard !visible.isEmpty else { return nil }
            // Quick Look grows out of the icon when the row is drawn, else out of the row.
            // (A view that does not clip reports the visible part of its nearest clipping ancestor, here
            // the whole row: only the part inside the icon's own bounds is the icon.)
            if let icon = pane.cell(atRow: row)?.iconView {
                let shown = icon.bounds.intersection(icon.visibleRect)
                if !shown.isEmpty { return window.convertToScreen(icon.convert(shown, to: nil)) }
            }
            return window.convertToScreen(pane.table.convert(visible, to: nil))
        }
        return nil
    }

    public func displayedIcon(for url: URL) -> NSImage? {
        for pane in panes.reversed() {
            if let row = pane.row(of: url) { return pane.cell(atRow: row)?.iconView.image }
        }
        return nil
    }

    public func handleKey(_ event: NSEvent) -> Bool {
        guard FileViewKeyHandler.isViewKey(event), let pane = keyboardTarget else { return false }
        pane.table.keyDown(with: event)
        return true
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        for pane in panes {
            pane.owner = nil
            pane.stop()
        }
        preview?.close()
        preview = nil
        previewedItem = nil
    }

    // MARK: Building panes

    /// The places from the first pane to the last for a place: for a folder, every folder from the
    /// nearest sidebar place down to it; for anything else, the place alone.
    static func chain(for location: Location, places: any PlacesProviding) -> [Location] {
        guard case .folder(let url) = location else { return [location] }
        let root = places.root(for: url)
        let rootPath = root.standardized.path
        let path = url.standardized.path
        let relative: Substring
        if path == rootPath {
            return [location]
        } else if rootPath == "/", path.hasPrefix("/") {
            relative = path.dropFirst()
        } else if path.hasPrefix(rootPath + "/") {
            relative = path.dropFirst(rootPath.count + 1)
        } else {
            // The root is not above the folder: the folder stands alone.
            return [location]
        }
        var chain: [Location] = [.folder(root)]
        var current = root
        for name in relative.split(separator: "/") {
            current = current.appendingPathComponent(String(name), isDirectory: true)
            chain.append(.folder(current))
        }
        // The last pane is the folder as it was asked for.
        chain[chain.count - 1] = location
        return chain
    }

    /// Makes the panes show `chain`. Panes that already show the right place stay (with their rows and
    /// scroll position); from the first one that differs on, panes are replaced.
    private func setChain(_ chain: [Location]) {
        var kept = 0
        while kept < min(panes.count, chain.count), panes[kept].location == chain[kept] { kept += 1 }
        removePanes(from: kept)
        for location in chain[kept...] { appendPane(location) }
    }

    @discardableResult
    private func appendPane(_ location: Location) -> ColumnPane {
        let pane = ColumnPane(location: location, services: services, sort: sort, showsHidden: showsHidden, metrics: metrics)
        pane.group = group
        pane.canSelectItem = canSelectItem
        pane.owner = self
        pane.width = max(ColumnPane.minimumWidth, services.settings.current.columnWidth)
        pane.view.autoresizingMask = [.height]
        document.addSubview(pane.view)
        panes.append(pane)
        return pane
    }

    private func removePanes(from index: Int) {
        guard index < panes.count else { return }
        let responder = viewIfLoaded?.window?.firstResponder as? NSView
        var hadKeyboard = false
        for pane in panes[index...] {
            if let responder, responder.isDescendant(of: pane.view) { hadKeyboard = true }
            pane.owner = nil
            pane.stop()
            pane.view.removeFromSuperview()
        }
        panes.removeSubrange(index...)
        // The keyboard does not stay with a pane that is gone.
        if hadKeyboard, let last = panes.last { viewIfLoaded?.window?.makeFirstResponder(last.table) }
    }

    /// Tells every pane but the last which folder the next one shows, and lets each select it.
    private func linkChain() {
        for (index, pane) in panes.enumerated() {
            pane.chainTarget = index + 1 < panes.count ? panes[index + 1].folderURL : nil
        }
        for pane in panes where pane.chainTarget != nil && pane.owner != nil {
            pane.followChain()
        }
    }

    /// Starts the panes that are not listing yet. A pane may answer at once and change the strip, so the
    /// loop works on a copy and skips panes that were dropped meanwhile.
    private func startPanes() {
        for pane in panes where !pane.isStarted && pane.owner != nil {
            pane.start()
        }
    }

    private func index(of pane: ColumnPane) -> Int? {
        panes.firstIndex { $0 === pane }
    }

    /// Where the keyboard goes: the pane it was last in, else the last pane.
    private var keyboardTarget: ColumnPane? {
        if let keyboardPane, index(of: keyboardPane) != nil { return keyboardPane }
        return panes.last
    }

    // MARK: Layout

    /// How far the strip is to be scrolled at a layout: where it is (a divider being dragged, a
    /// selection), never further than its end needs (the room changed), or exactly as far as showing its
    /// end needs (`scrollToEnd`).
    private enum ScrollWish {
        case keep
        case fit
        case end
    }

    /// Puts the panes side by side, each at its own width, and the preview after them as the strip's last
    /// column.
    private func layoutPanes(scroll wish: ScrollWish = .keep) {
        guard isViewLoaded else { return }
        let clip = scrollView.contentView
        // How far the strip stands scrolled from its start, read before anything changes here (with the
        // cover its place was set for: the scroll view's own inset may have moved on already).
        let scrolledBefore = max(0, clip.bounds.minX + shownCover)
        // The strip runs under the sidebar; at its start its first column stands clear of it.
        let covered = view.safeAreaInsets.left
        if scrollView.contentInsets.left != covered {
            scrollView.contentInsets = NSEdgeInsets(top: 0, left: covered, bottom: 0, right: 0)
        }
        let height = clip.bounds.height
        var x: CGFloat = 0
        for pane in panes {
            pane.view.frame = NSRect(x: x, y: 0, width: pane.width, height: height)
            x += pane.width
        }
        let total = view.bounds.width
        let room = max(total - covered, 0)
        let least = previewView == nil ? 0 : min(PreviewMetrics.leastWidth, room)
        // The furthest the strip scrolls: its end (the preview at its least width) at the room's end.
        let needed = max(0, x + least - room)
        let scrolled: CGFloat
        switch wish {
        case .end: scrolled = needed
        case .fit: scrolled = min(scrolledBefore, needed)
        // Kept as it is while a column's divider is dragged, and after: a column made narrower gives its room
        // to the preview, the columns before it staying where they are, so the divider follows the pointer.
        case .keep:
            let holds = previewView != nil && (isDraggingDivider || holdsPlace)
            scrolled = holds ? min(scrolledBefore, x) : min(scrolledBefore, needed)
        }
        // Finder's preview column: the strip's last column, as wide as the room the columns leave (seen
        // side by side with a Finder window, 2026-11-25), never less than a width of its own. Columns
        // wider than the room leave it none: it then stands past the window's edge, and the strip scrolls
        // to it. (Scrolled further than its end needs after a divider's drag, the strip ends at the room's
        // end all the same: the preview has what the column gave up.)
        var previewWidth: CGFloat = 0
        if let previewView {
            previewWidth = max(least, room - x + scrolled)
            previewView.frame = NSRect(x: x, y: 0, width: previewWidth, height: height)
        }
        holdsPlace = previewView != nil && scrolled > needed + 0.5
        document.setFrameSize(NSSize(width: max(x + previewWidth, 1), height: height))
        shownClipWidth = clip.bounds.width
        shownRoom = room
        shownCover = covered
        let origin = scrolled - covered
        if abs(clip.bounds.minX - origin) > 0.25 {
            clip.scroll(to: NSPoint(x: origin, y: clip.bounds.minY))
            scrollView.reflectScrolledClipView(clip)
        }
        // The bar under the strip: there when the strip is wider than the room beside the sidebar, as
        // Finder's (with a mouse plugged in the bar is always drawn; AppKit, counting the part under the
        // sidebar as room, hid it; seen 2026-11-26). The strip's inset already starts it where the sidebar
        // ends.
        let overflows = x + previewWidth > room + 0.5
        if scrollView.hasHorizontalScroller != overflows { scrollView.hasHorizontalScroller = overflows }
    }

    /// True while the strip stands scrolled further than its end needs, after a divider was dragged: it
    /// keeps that place until the room changes or its end is asked for.
    private var holdsPlace = false

    /// The preview's view, while it is the strip's last column.
    private var previewView: NSView? {
        guard previewedItem != nil, isViewLoaded, let preview = preview?.viewController.view, preview.superview === document else { return nil }
        return preview
    }

    /// Scrolls the strip so that its last pane can be seen.
    /// Scrolls the strip exactly as far as its end needs: the last column ending where the preview, at its
    /// least width, begins (or at the strip's end), or not at all when everything fits.
    private func scrollToEnd() {
        guard isViewLoaded else { return }
        // (The room the columns have follows from the preview's width: it is brought up to date first.)
        if !isLayingOut { view.layoutSubtreeIfNeeded() }
        layoutPanes(scroll: .end)
    }

    // MARK: Preview

    /// The preview is the last pane when exactly one item that is not a folder is selected in the deepest
    /// pane and the setting is on.
    private func showPreviewIfWanted() {
        var item: FileItem?
        if showsPreviewColumn, let last = panes.last, last.selectedCount == 1,
           let selected = last.selectedItems.first, !selected.isFolder, !selected.linksToFolder {
            item = selected
        }
        guard item != previewedItem else { return }
        let wasShown = previewedItem != nil
        previewedItem = item
        guard let item else {
            if let preview {
                preview.viewController.view.removeFromSuperview()
                preview.viewController.removeFromParent()
                // Nothing selected to preview: the preview lets go of the file.
                preview.show([])
            }
            return
        }
        let component = preview ?? services.components.makePreview(services: services)
        preview = component
        if !wasShown {
            addChild(component.viewController)
            let previewView = component.viewController.view
            previewView.translatesAutoresizingMaskIntoConstraints = true
            previewView.autoresizingMask = []
            document.addSubview(previewView)
            // A sideways scroll over the preview moves the strip it is the last column of (its own scroll
            // view, which only scrolls up and down, would keep the event).
            (component as? PreviewViewController)?.onSidewaysScroll = { [weak self] event in self?.scrollView.scrollWheel(with: event) }
        }
        component.show([item])
    }

    // MARK: Following the selection

    /// Brings the panes after `pane` in line with what is selected in it.
    private func syncTail(after pane: ColumnPane, cause: ColumnPane.Cause, lost: [ItemRef] = [], lostByRemoval: Bool = false) {
        guard let index = index(of: pane) else { return }
        let isLast = index == panes.count - 1
        let selected = pane.selectedItems
        var newPane: ColumnPane?

        let single = selected.count == 1 ? selected[0] : nil
        if cause == .program {
            // A selection made by code (what the window asked for, or a pane selecting the folder the
            // next pane shows) never changes which panes there are.
        } else if let single, !isLast, panes[index + 1].location == .folder(single.url) {
            // The next pane shows it already (a folder, or a package or a link being browsed as one).
        } else if let single, single.isFolder || single.linksToFolder {
            // (A link to a folder is browsed into as Finder's column view does, under the link's own path.)
            if cause == .user {
                removePanes(from: index + 1)
                newPane = appendPane(.folder(single.url))
                newPane?.opensThroughLink = single.linksToFolder
            } else if !isLast {
                // The same folder under a new name (it was selected, was removed and came back with the
                // same identity): the panes after it are shown again from where it is now.
                retarget(from: index + 1, to: single.url)
            }
            // (In the last pane: what is left of a selection after something was deleted. The place
            // shown stays what it is.)
        } else if selected.isEmpty, cause == .disk {
            // The selected folder is no longer listed. When it was removed and the next pane still shows
            // it, it is gone and its panes go with it. Otherwise (the list was replaced, hidden files were
            // switched off, or the next pane has already followed the folder to a new name) the panes
            // stay, and the folder is selected again when it is listed.
            if !isLast, lostByRemoval, lost.contains(where: { Location.folder($0.url) == panes[index + 1].location }) {
                removePanes(from: index + 1)
            }
        } else {
            removePanes(from: index + 1)
        }

        linkChain()
        showPreviewIfWanted()
        layoutPanes()
        updateLocation(because: cause == .user ? .browsed : .relocated)
        if let newPane, newPane.owner != nil {
            newPane.start()
            scrollToEnd()
        } else if previewedItem != nil {
            scrollToEnd()
        }
    }

    /// Replaces the panes from `index` on by panes for the same folder names under `base` (the folder the
    /// first of them now is at).
    private func retarget(from index: Int, to base: URL) {
        let names = panes[index...].compactMap { $0.folderURL?.lastPathComponent }.dropFirst()
        var chain = panes[..<index].map(\.location)
        var current = base
        chain.append(.folder(current))
        for name in names {
            current = current.appendingPathComponent(name, isDirectory: true)
            chain.append(.folder(current))
        }
        let selection = panes.last?.selectedItems.map(\.name) ?? []
        setChain(chain)
        if let last = panes.last, let folder = last.folderURL, !selection.isEmpty, !last.isStarted {
            last.select(selection.map { folder.appendingPathComponent($0) })
        }
    }

    /// Tells the delegate when the place shown is no longer the one it knows.
    private func updateLocation(because reason: LocationChangeReason) {
        guard let deepest = panes.last?.location else { return }
        location = deepest
        guard deepest != reportedLocation else { return }
        reportedLocation = deepest
        delegate?.content(self, didMoveTo: deepest, because: reason)
    }

    private func reportSummaryIfChanged(always: Bool = false) {
        let now = summary
        guard always || now != reportedSummary else { return }
        reportedSummary = now
        delegate?.contentSummaryDidChange(self)
    }

    // MARK: ColumnPaneOwner

    func paneSelectionChanged(_ pane: ColumnPane, cause: ColumnPane.Cause, lost: [ItemRef], lostByRemoval: Bool) {
        syncTail(after: pane, cause: cause, lost: lost, lostByRemoval: lostByRemoval)
        startPanes()
        delegate?.contentSelectionDidChange(self)
        reportSummaryIfChanged()
    }

    func paneWasClicked(_ pane: ColumnPane) {
        guard let index = index(of: pane) else { return }
        let before = panes.count
        let selected = pane.selectedItems
        if selected.count == 1, index + 1 < panes.count, panes[index + 1].location == .folder(selected[0].url) {
            // A click on the folder that is selected already: it becomes the place shown again, and
            // whatever was open inside it closes (as in Finder).
            let next = panes[index + 1]
            if next.selectedCount > 0 {
                next.deselectAllAsUser()
                return
            }
            removePanes(from: index + 2)
            linkChain()
            showPreviewIfWanted()
            layoutPanes()
            updateLocation(because: .browsed)
        } else {
            // A click on a folder that was selected for the user opens its pane; a click on empty space
            // with nothing selected makes this pane the last.
            syncTail(after: pane, cause: .user)
            startPanes()
        }
        if panes.count != before {
            delegate?.contentSelectionDidChange(self)
            reportSummaryIfChanged()
        }
    }

    /// The widest a column is made for its names by itself (Finder's "Resize columns to fit filenames"); a
    /// longer name is cut in its middle as always, and the divider can still be dragged further.
    static let widestFittedColumn: CGFloat = 520

    /// With "Resize columns to fit filenames" on, a column is as wide as its longest name needs.
    private func fitToNamesIfWanted(_ pane: ColumnPane) {
        guard services.settings.current.columnResizesToFitNames, pane.hasItems else { return }
        let width = min(pane.widthToFitNames(), Self.widestFittedColumn)
        guard abs(width - pane.width) >= 1 else { return }
        pane.width = width
        layoutPanes()
    }

    func paneContentChanged(_ pane: ColumnPane) {
        fitToNamesIfWanted(pane)
        guard pane === panes.last else { return }
        // The previewed file may have changed (its size, its dates).
        showPreviewIfWanted()
        reportSummaryIfChanged()
    }

    func paneRelocated(_ pane: ColumnPane) {
        guard let index = index(of: pane), let url = pane.folderURL else { return }
        let previous = index > 0 ? panes[index - 1] : nil
        // Still where the pane before it lists it (or there is no folder before it to say otherwise)?
        let isStillListedThere = previous?.folderURL.map { Location.folder(url.deletingLastPathComponent()) == .folder($0) } ?? true
        if isStillListedThere {
            // Renamed in place: what comes after it is shown again from the new path.
            if index + 1 < panes.count { retarget(from: index, to: url) }
        } else {
            // The folder left the folder it was in (moved, put in the Trash), or the path it was asked for
            // went through a symbolic link: every pane is worked out again for where it is now.
            var deepest = url
            for name in panes[(index + 1)...].compactMap({ $0.folderURL?.lastPathComponent }) {
                deepest = deepest.appendingPathComponent(name, isDirectory: true)
            }
            let selection = panes.last?.selectedItems.map(\.name) ?? []
            setChain(Self.chain(for: .folder(deepest), places: services.places))
            if let last = panes.last, let folder = last.folderURL, !selection.isEmpty, !last.isStarted {
                last.select(selection.map { folder.appendingPathComponent($0) })
            }
        }
        linkChain()
        showPreviewIfWanted()
        layoutPanes()
        updateLocation(because: .relocated)
        startPanes()
        delegate?.contentSelectionDidChange(self)
        reportSummaryIfChanged()
    }

    func paneFolderVanished(_ pane: ColumnPane) {
        // The first pane has nothing before it to fall back to: it shows why it is empty.
        guard let index = index(of: pane), index > 0 else { return }
        removePanes(from: index)
        linkChain()
        showPreviewIfWanted()
        layoutPanes()
        updateLocation(because: .relocated)
        delegate?.contentSelectionDidChange(self)
        reportSummaryIfChanged()
    }

    func pane(_ pane: ColumnPane, open items: [FileItem], modifiers: NSEvent.ModifierFlags) {
        delegate?.content(self, open: items, modifiers: modifiers)
    }

    func pane(_ pane: ColumnPane, menuFor items: [FileItem]) -> NSMenu? {
        // The background of a column is its own folder's, whichever column it is: New Folder there makes
        // the folder in that column.
        if items.isEmpty, let folder = pane.folderURL { return delegate?.content(self, menuForBackgroundOf: folder) }
        return delegate?.content(self, menuFor: items)
    }

    func paneBeginPathEntry(with text: String) {
        delegate?.content(self, beginPathEntryWith: text)
    }

    func paneToggleQuickLook() {
        delegate?.contentToggleQuickLook(self)
    }

    func paneOpenSelection(modifiers: NSEvent.ModifierFlags) {
        let items = selectedItems
        guard !items.isEmpty else { return }
        delegate?.content(self, open: items, modifiers: modifiers)
    }

    func paneBeginRename() {
        beginRename(with: nil)
    }

    func pane(_ pane: ColumnPane, rename item: FileItem, to name: String) {
        delegate?.content(self, rename: item, to: name)
    }

    func pane(_ pane: ColumnPane, drop urls: [URL], into folder: URL, action: DropAction) {
        delegate?.content(self, drop: urls, into: folder, action: action)
    }

    func pane(_ pane: ColumnPane, open urls: [URL], withApplication app: URL) {
        delegate?.content(self, open: urls, withApplication: app)
    }

    func pane(_ pane: ColumnPane, receivedPromisedFiles urls: [URL]) {
        delegate?.content(self, receivedPromisedFiles: urls)
    }

    func paneTookPromisedDrop(_ pane: ColumnPane) {
        delegate?.content(self, dragEndedWithDrop: true)
    }

    func pane(_ pane: ColumnPane, draggedToTrash urls: [URL]) {
        delegate?.content(self, draggedToTrash: urls)
    }

    // MARK: Renaming

    /// The pane that holds the selection the window sees (the deepest one with something selected).
    private var selectionPane: ColumnPane? {
        panes.last { $0.selectedCount > 0 }
    }

    @discardableResult
    public func beginRename(with text: String?) -> Bool {
        selectionPane?.beginRename(with: text) ?? false
    }

    public func renameEnded(for url: URL, at newURL: URL?) {
        // The pane that lists the item: the one showing the folder it is in.
        let folder = Location.key(url.deletingLastPathComponent())
        let pane = panes.last { $0.folderURL.map { Location.key($0) == folder } ?? false } ?? selectionPane ?? panes.last
        guard let pane else { return }
        if let newURL {
            // Selected under its new name as soon as the pane lists it (a renamed folder whose own pane
            // is open is followed by that pane as well).
            pane.selectWhenListed(newURL)
        } else {
            pane.showNameAgain(of: url)
        }
    }

    public func reveal(_ url: URL, renaming: Bool) {
        let folder = Location.key(url.deletingLastPathComponent())
        let pane = panes.last { $0.folderURL.map { Location.key($0) == folder } ?? false } ?? panes.last
        pane?.selectWhenListed(url, renaming: renaming)
    }

    func paneMoveKeyboard(from pane: ColumnPane, forward: Bool) {
        guard let index = index(of: pane) else { return }
        if forward {
            let selected = pane.selectedItems
            guard selected.count == 1, selected[0].isFolder || selected[0].linksToFolder else { return }
            // The folder's pane is not there yet when the folder was selected for the user.
            if index == panes.count - 1 { paneWasClicked(pane) }
            guard index + 1 < panes.count else { return }
            let next = panes[index + 1]
            // An empty pane (or one still being read) has no row to put the selection on; nor has a pane
            // in which no row can be selected.
            guard next.table.numberOfRows > 0, next.selectedCount > 0 || next.hasRowToSelect else { return }
            view.window?.makeFirstResponder(next.table)
            if next.selectedCount == 0 { next.selectFirstRowAsUser() }
        } else {
            guard index > 0 else { return }
            // Moving left gives up what was selected here, as in Finder: the folder in the pane before
            // is what is selected now.
            pane.deselectAllAsUser()
            view.window?.makeFirstResponder(panes[index - 1].table)
        }
    }

    func paneGotKeyboard(_ pane: ColumnPane) {
        keyboardPane = pane
    }

    func pane(_ pane: ColumnPane, resizeTo width: CGFloat, allPanes: Bool, finished: Bool) {
        let width = max(ColumnPane.minimumWidth, width.rounded())
        if allPanes {
            for each in panes { each.width = width }
            // Option makes it the width of every column, the ones still to come included (Finder keeps
            // one width for new columns too).
            if finished { services.settings.update { $0.columnWidth = width } }
        } else {
            // A column is as wide as it is dragged, as Finder's: wider than the room, it pushes the columns
            // after it and the preview past the window's edge. Nothing before it moves: the strip keeps its
            // place while the divider is dragged.
            pane.width = width
        }
        isDraggingDivider = !finished
        layoutPanes()
        view.layoutSubtreeIfNeeded()
    }

    func paneFitWidth(_ pane: ColumnPane, allPanes: Bool) {
        for each in allPanes ? panes : [pane] {
            each.width = each.widthToFitNames()
        }
        layoutPanes()
    }

    func paneScrollStrip(with event: NSEvent) {
        scrollView.scrollWheel(with: event)
    }

    // MARK: Settings

    /// "Show icon preview" as the rows in view were last made with it.
    private var shownThumbnails: Bool

    private func settingsChanged(_ settings: BrowserSettings) {
        guard !isClosed else { return }
        let metrics = FileRowMetrics(textSize: settings.columnTextSize)
        if metrics != self.metrics {
            self.metrics = metrics
            for pane in panes { pane.apply(metrics) }
        }
        // View Options' "Show icon preview": the rows in view are made again (a row reads it when it is made).
        if settings.columnShowsThumbnails != shownThumbnails {
            shownThumbnails = settings.columnShowsThumbnails
            for pane in panes { pane.reloadRowsInView() }
        }
        if settings.columnShowsPreview != showsPreviewColumn {
            showsPreviewColumn = settings.columnShowsPreview
            showPreviewIfWanted()
        }
        if settings.columnResizesToFitNames { for pane in panes { fitToNamesIfWanted(pane) } }
        layoutPanes()
    }
}

/// The line at the preview's left edge, as faint as the line between two columns (`ColumnResizeHandle`).
final class ColumnEdgeLine: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.withAlphaComponent(0.065).setFill()
        bounds.fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The window's background over the part of the column strip that is behind the toolbar. Clicks pass
/// through it (what is in front of it there is the toolbar's business).
final class ToolbarCoverView: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
