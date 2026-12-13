import AppKit
import ExplorerCore
import ExplorerSystem

/// Icon view: the items of one place as icons with their names under them, kept arranged by the sort.
///
/// An `NSCollectionView` with a flow layout, as Finder's icon view is a collection view.
///
/// The grid is Finder's, measured in a Finder window at the settings used for the comparison: cells side by
/// side from the left edge, 10 points in from the view's edges, each as wide as the icon plus the grid
/// spacing less 8.
public final class IconViewController: NSViewController, BrowserContentView, NSCollectionViewDataSource,
    NSCollectionViewDelegate, NSCollectionViewDelegateFlowLayout, FileViewKeyResponder {
    /// The icon sizes Command-plus and Command-minus step through (Finder's slider goes from 16 to 512).
    public static let iconSizes: [CGFloat] = [16, 32, 48, 64, 96, 128, 192, 256, 512]

    /// How the icons are laid out: Finder's icon view (rows of icons with their names), or the strip of
    /// thumbnails under gallery view's large preview (one row that scrolls sideways, no names).
    public enum Style {
        case grid
        case strip
    }

    public let style: Style
    /// The gallery's strip as Finder's (read from a Finder window in gallery view at Finder's default
    /// thumbnail size, 2026-11-26): thumbnails 48 points high, each in a selection square 3 points larger
    /// all round, the squares 5 points apart and 5 from the strip's left, top and bottom edges.
    public static let stripThumbnail: CGFloat = 48
    public static let stripSquareMargin: CGFloat = 3
    public static let stripGap: CGFloat = 5
    public static let stripHeight: CGFloat = stripHeight(thumbnail: stripThumbnail)
    /// The strip's height for thumbnails of a size (View Options' "Thumbnail size").
    public static func stripHeight(thumbnail: CGFloat) -> CGFloat { thumbnail + 2 * stripSquareMargin + 2 * stripGap }

    public weak var delegate: (any BrowserContentDelegate)?
    public var viewController: NSViewController { self }
    public private(set) var location: Location = .computer

    public var sort: SortRule {
        didSet { if sort != oldValue { list?.sort = sort } }
    }

    public var showsHidden: Bool {
        didSet { if showsHidden != oldValue { list?.showsHidden = showsHidden } }
    }

    /// Which items can be selected, where not every item can (the folder dialog's files): the others are
    /// drawn dimmed and passed by. Nil: every item.
    public var canSelectItem: ((FileItem) -> Bool)? {
        didSet { if isViewLoaded { collection.reloadData() } }
    }

    /// What the icons are grouped by: Finder's View > Use Groups and Group By. Under headings the icons
    /// stand group by group, each group under its heading. In the gallery's strip the thumbnails stand
    /// group after group in their one row, each group's heading before its first thumbnail.
    public var group: GroupKey = .none {
        didSet {
            guard group != oldValue, isViewLoaded else { return }
            regroup()
        }
    }

    /// The groups in force: each heading with the list's rows shown under it. Empty without headings:
    /// then the icons are one run, in the list's order.
    private(set) var sections: [(title: String, rows: [Int])] = []
    /// Every group in full: each heading with all the list's rows under it.
    private var allSections: [(title: String, rows: [Int])] = []
    /// Finder's one-row groups: under headings a group shows as many icons as fit in one row, with
    /// "Show All (N)" at the right of its heading; these are the groups shown in full, whose headings say
    /// "Show Less". (Finder's one row scrolls sideways; here the icons past the row wait behind Show All.)
    private(set) var expandedGroups: Set<String> = []
    /// How many icons a group shows before Show All: what fitted in one row when the groups were last
    /// worked out.
    private(set) var rowLimit = 0
    /// Where each of the list's rows is among the groups.
    private var groupedPaths: [Int: IndexPath] = [:]
    private var showsHeadings: Bool { Grouping(key: group).makesHeadings }
    /// The height of a group's heading.
    static let headingHeight: CGFloat = 26

    /// Where a row of the list is in the collection view.
    private func path(forRow row: Int) -> IndexPath {
        sections.isEmpty ? IndexPath(item: row, section: 0) : (groupedPaths[row] ?? IndexPath(item: 0, section: 0))
    }

    /// Where a row of the list is in the collection view; nil while it waits behind "Show All".
    private func shownPath(forRow row: Int) -> IndexPath? {
        sections.isEmpty ? IndexPath(item: row, section: 0) : groupedPaths[row]
    }

    /// The row of the list an item of the collection view shows. Nil for a place that holds nothing.
    private func row(at path: IndexPath) -> Int? {
        if sections.isEmpty { return path.item }
        guard sections.indices.contains(path.section), sections[path.section].rows.indices.contains(path.item) else { return nil }
        return sections[path.section].rows[path.item]
    }

    /// The item of the list at a place in the collection view.
    private func file(at path: IndexPath) -> FileItem? {
        guard let items = list?.items, let row = row(at: path), items.indices.contains(row) else { return nil }
        return items[row]
    }

    /// The selected rows of the list, in the order the view shows them.
    private var selectedRows: [Int] {
        // (Each row once: under headings an item with several tags has an icon under each of them.)
        var seen: Set<Int> = []
        return collection.selectionIndexPaths.sorted().compactMap { row(at: $0) }.filter { seen.insert($0).inserted }
    }

    /// Works out the groups anew from what the list holds.
    private func rebuildSections() {
        guard showsHeadings, let items = list?.items, !items.isEmpty else {
            sections = []
            allSections = []
            groupedPaths = [:]
            return
        }
        allSections = Grouping(key: group, tagOrder: services.tagColors.tagNames, applicationName: services.applicationName,
                               volumePlace: services.volumePlace).rows(of: items)
        // (The strip is one row whatever it holds: nothing waits behind Show All there.)
        rowLimit = style == .grid ? gridColumns : Int.max
        sections = allSections.map { entry in
            expandedGroups.contains(entry.title) || entry.rows.count <= rowLimit ? entry : (title: entry.title, rows: Array(entry.rows.prefix(rowLimit)))
        }
        groupedPaths = [:]
        for (section, entry) in sections.enumerated() {
            // (An item with several tags has an icon under each of them; the first is the one it is found at.)
            for (item, row) in entry.rows.enumerated() where groupedPaths[row] == nil {
                groupedPaths[row] = IndexPath(item: item, section: section)
            }
        }
    }

    /// The grouping changed: the headings appear, change or go, with the same items selected.
    private func regroup() {
        let before = selectedRows
        renamingItem?.nameEditor.cancel()
        isApplying = true
        expandedGroups = []
        rebuildSections()
        applyPlacement()
        collection.reloadData()
        setSelection(IndexSet(before), scrolling: false)
        isApplying = false
    }

    /// The button at the right of a group's heading: the group is shown in full, or as one row again.
    /// Icons that go behind Show All are no longer selected.
    func toggleGroup(_ title: String) {
        guard !sections.isEmpty else { return }
        let before = selectedRows
        if expandedGroups.contains(title) { expandedGroups.remove(title) } else { expandedGroups.insert(title) }
        renamingItem?.nameEditor.cancel()
        isApplying = true
        rebuildSections()
        collection.reloadData()
        let kept = before.filter { groupedPaths[$0] != nil }
        collection.selectionIndexPaths = Set(kept.map { path(forRow: $0) })
        isApplying = false
        if kept.count != before.count {
            selection = currentSelection()
            delegate?.contentSelectionDidChange(self)
            reportSummaryIfChanged()
        }
    }

    /// Rows that wait behind "Show All" are shown before they are selected: their groups are shown in full.
    private func showRowsBehindShowAll(_ rows: IndexSet) {
        guard !sections.isEmpty, rows.contains(where: { groupedPaths[$0] == nil }) else { return }
        for entry in allSections where entry.rows.contains(where: { rows.contains($0) && groupedPaths[$0] == nil }) {
            expandedGroups.insert(entry.title)
        }
        let wasApplying = isApplying
        isApplying = true
        rebuildSections()
        collection.reloadData()
        isApplying = wasApplying
    }

    /// Everything is about to be selected (Command-A): no icon waits behind Show All.
    private func showAllGroups() {
        guard !sections.isEmpty, allSections.contains(where: { $0.rows.count > rowLimit && !expandedGroups.contains($0.title) }) else { return }
        let before = selectedRows
        expandedGroups.formUnion(allSections.map(\.title))
        isApplying = true
        rebuildSections()
        collection.reloadData()
        collection.selectionIndexPaths = Set(before.map { path(forRow: $0) })
        isApplying = false
    }

    public override func viewDidLayout() {
        super.viewDidLayout()
        // A wider or narrower view holds more or fewer icons in a group's one row.
        refitGroupRows()
    }

    /// A group shows one row of icons: as many as fit at the width the view has and the size the icons
    /// have. Called when either changed (with larger icons the row kept its old number until the window
    /// was next resized, and ran on into a second row).
    private func refitGroupRows() {
        guard style == .grid, !sections.isEmpty, !isApplying, gridColumns != rowLimit else { return }
        let before = selectedRows
        isApplying = true
        rebuildSections()
        collection.reloadData()
        setSelection(IndexSet(before), scrolling: false)
        isApplying = false
    }

    /// The size of the icons, in points.
    public private(set) var iconSize: CGFloat = 64 {
        didSet { if iconSize != oldValue { applySizes() } }
    }

    private let services: AppServices
    let collection = FileCollectionView()
    private let scrollView = NSScrollView()
    private let layout: NSCollectionViewFlowLayout
    /// The grid spacing in force, and the icon size last taken from Finder's settings (so a change there
    /// is noticed, while a size chosen here with Command-plus stays until then).
    private var gridSpacing: CGFloat
    private var followedIconSize: CGFloat
    /// Finder's general icon view sizes, which apply where a folder has none of its own.
    private var generalTextSize: CGFloat
    private var generalGridSpacing: CGFloat
    private var generalIconSize: CGFloat
    /// Finder's "Label position" and "Show item info" in force: the folder's own where Finder keeps any
    /// for it, else the general ones.
    private(set) var labelOnBottom = true
    private(set) var showsItemInfo = false
    /// The item info lines read so far (how many items a folder holds, a picture's size), by item.
    private var itemInfos: [URL: String] = [:]
    private var itemInfosBeingRead: Set<URL> = []
    /// The icon view options Finder keeps for the folder shown, of its own, once they have been read; nil
    /// when it has none.
    private(set) var folderOptions: IconViewOptions?
    private var folderOptionsTask: Task<Void, Never>?
    private let message = FileViewMessages.makeLabel()
    private let keys = FileViewKeyHandler()
    private var list: ItemList?
    /// How many items the collection view has been told about. It differs from the list's count for the
    /// moment between a change of the list and that change being applied: the collection view must be
    /// given the old count until it is told, in one step, what was removed and inserted.
    private var shownCount = 0
    private var textSize: CGFloat
    /// What is selected, as of the last time the view and the list agreed.
    private var selection: [ItemRef] = []
    /// Items to select once they have been listed.
    private var selectionWanted: [URL] = []
    /// True while a change of the list is being applied: selection changes meanwhile are not the user's.
    private var isApplying = false
    private var reportedSummary: ContentSummary?
    /// The start of a name being typed, and when its last character was typed.
    private var typedPrefix = ""
    private var lastTypedAt: TimeInterval = 0
    private var isClosed = false

    public init(services: AppServices, style: Style = .grid) {
        self.services = services
        self.style = style
        layout = style == .grid ? IconGridLayout() : NSCollectionViewFlowLayout()
        let settings = services.settings.current
        sort = SortRule(key: .name, foldersFirst: settings.keepsFoldersOnTop)
        showsHidden = settings.showsHiddenFiles
        textSize = settings.iconTextSize
        iconSize = settings.iconViewIconSize
        followedIconSize = settings.iconViewIconSize
        gridSpacing = settings.iconGridSpacing
        generalTextSize = settings.iconTextSize
        generalGridSpacing = settings.iconGridSpacing
        generalIconSize = settings.iconViewIconSize
        super.init(nibName: nil, bundle: nil)
        gridShowsThumbnails = settings.iconShowsThumbnails
        if style == .strip { iconSize = settings.galleryThumbnailSize }
        if style == .grid {
            labelOnBottom = settings.iconLabelOnBottom
            showsItemInfo = settings.iconShowsItemInfo
        }
        services.settings.observe(self) { [weak self] _ in self?.takeSettings() }
    }

    /// The settings in force for the place shown: the general ones, with the options the place has of its
    /// own in this view (its icons, or its gallery's strip).
    private var placeSettings: BrowserSettings {
        services.settings.inForce(at: location, in: style == .grid ? .icon : .gallery)
    }

    /// The icon view options the place shown has of its own in Explorer's record, when it has any.
    private var ownOptions: BrowserSettings? {
        style == .grid && services.settings.hasOptions(at: location, in: .icon) ? placeSettings : nil
    }

    /// Icon view's options as they are in force for the place shown: its own, else the ones Finder keeps
    /// with the folder, else the general ones.
    public var optionsInForce: BrowserSettings? {
        guard style == .grid else { return nil }
        var settings = placeSettings
        if ownOptions == nil, let folderOptions {
            settings.iconTextSize = CGFloat(folderOptions.displayTextSize)
            settings.iconGridSpacing = CGFloat(folderOptions.gridSpacing)
            settings.iconViewIconSize = CGFloat(folderOptions.iconSize)
            settings.iconLabelOnBottom = folderOptions.labelOnBottom
            settings.iconShowsItemInfo = folderOptions.showsItemInfo
        }
        return settings
    }

    /// Puts the settings in force: when they change (the general ones, or a place's own) and when another
    /// place is shown.
    private func takeSettings() {
        let settings = placeSettings
        guard style == .grid else {
            // The gallery's strip: View Options' Thumbnail size and Show icon preview.
            if iconSize != settings.galleryThumbnailSize || stripShowsThumbnails != settings.galleryShowsThumbnails {
                iconSize = settings.galleryThumbnailSize
                stripShowsThumbnails = settings.galleryShowsThumbnails
                applySizes()
            }
            return
        }
        let general = services.settings.current
        generalTextSize = general.iconTextSize
        generalGridSpacing = general.iconGridSpacing
        generalIconSize = general.iconViewIconSize
        resolveSizes()
        applyBackground()
        // View Options' "Show icon preview": the icons in view are drawn again (an icon reads it when
        // it is made).
        if settings.iconShowsThumbnails != gridShowsThumbnails {
            gridShowsThumbnails = settings.iconShowsThumbnails
            applySizes()
        }
    }

    /// The grid: "Show icon preview" as the icons in view were last drawn with it (taken when the view is
    /// made).
    private var gridShowsThumbnails = true

    // MARK: Icons put by hand

    /// How the icons are arranged: kept in the sort order, or put by hand (Finder's Sort By > None, and
    /// Snap to Grid). Explorer remembers it for each folder, with where every icon was put; a folder
    /// Finder has arranged by hand, and Explorer has no record of, starts as Finder has it.
    /// The gallery's strip: whether its thumbnails are pictures of the files' contents (as last applied).
    private lazy var stripShowsThumbnails = services.settings.current.galleryShowsThumbnails

    public private(set) var placement: IconPlacementMode = .sorted
    private let freeLayout = FreeIconLayout()
    /// Where each item's cell starts while the icons are put by hand, by the item's name.
    private(set) var origins: [String: CGPoint] = [:]
    private var placementStore: IconPlacementStore { IconPlacementStore(store: services.store) }
    /// True while the arrangement shown is Finder's own for the folder and nothing was changed here: it
    /// is not recorded (Explorer's record would hide what Finder changes later) until the user moves an
    /// icon, cleans up or chooses an arrangement.
    private var placementIsFinders = false
    /// True while the layout is the one of icons put by hand. (Under group headings the icons stand in
    /// their groups, as in Finder, whatever the arrangement.)
    var arrangesByHand: Bool { style == .grid && placement.isByHand && !showsHeadings }
    /// The grid the cells stand on, and how many go in a row at the width the view has.
    private var grid: IconGrid { IconGrid(cell: cellSize) }
    private var gridColumns: Int {
        let width = isViewLoaded ? scrollView.contentSize.width : 0
        return grid.columns(inWidth: width > 0 ? width : 800)
    }

    // The window's way to it (`BrowserContentView`).
    public var iconPlacement: IconPlacementMode? {
        guard style == .grid, case .folder = location else { return nil }
        return placement
    }

    public func setIconPlacement(_ mode: IconPlacementMode) { setPlacement(mode) }
    public func cleanUpIcons(selectionOnly: Bool) { cleanUp(selectionOnly: selectionOnly) }
    public func cleanUpIcons(by key: SortKey) { cleanUp(by: key) }

    /// Takes the folder's arrangement from Explorer's record of it (none: kept sorted).
    private func loadPlacement() {
        placementIsFinders = false
        guard style == .grid, case .folder(let url) = location, let entry = placementStore.entry(for: url) else {
            placement = .sorted
            origins = [:]
            return
        }
        placement = entry.mode
        origins = entry.origins
    }

    /// Records the folder's arrangement as it is now (the user changed it), or forgets it when the icons
    /// are kept sorted.
    private func savePlacement() {
        placementIsFinders = false
        guard style == .grid, case .folder(let url) = location else { return }
        let entry: IconPlacementStore.Entry?
        if placement.isByHand {
            entry = IconPlacementStore.Entry(mode: placement, origins: origins)
        } else {
            // Kept sorted: nothing to remember, unless Finder has this folder arranged by hand. Then the
            // choice made here is remembered, or the folder would be put by hand again at the next visit
            // (it was: Sort By > Name lasted until the folder was left).
            entry = findersArrangesByHand ? IconPlacementStore.Entry(mode: .sorted, origins: [:]) : nil
        }
        placementStore.set(entry, for: url)
    }

    /// True when Finder keeps the folder shown arranged by hand (read with the folder's own view options).
    private var findersArrangesByHand = false

    /// The names of the files seen in this folder, by what tells a file from every other whatever it is
    /// called: a renamed icon is known again by it.
    private var namesByIdentity: [FileIdentity: String] = [:]
    /// Where each of those files last stood. (A rename may arrive as two changes, the old name gone and
    /// then the new one come: the old name's place is dropped in between, and found again here.)
    private var placesByIdentity: [FileIdentity: CGPoint] = [:]
    /// True when a place was moved to an item's new name and the record on disk does not say so yet.
    private var placementNeedsSaving = false

    /// Puts the right layout in the collection view, and with icons put by hand gives every item its place:
    /// the one it was put at, or for an item without one the first free place of the grid.
    ///
    /// `pruning` false: the list was emptied to be read anew, or the change says nothing exact. The places
    /// of items that are not listed just now are kept then: the items come back and want them. (The list
    /// reports itself empty a moment before it says it is being read again; pruned then, every place of a
    /// folder arranged by hand was lost, and saved as lost, whenever its listing started over.)
    private func applyPlacement(pruning: Bool = true) {
        guard isViewLoaded else { return }
        let wanted: NSCollectionViewLayout = arrangesByHand ? freeLayout : layout
        if arrangesByHand {
            let items = list?.items ?? []
            // A renamed item keeps its place, as Finder's does: to the list a rename is one item gone and
            // another come, and the new name was given the first free place of the grid.
            let listed = Set(items.map(\.name))
            for item in items {
                guard let identity = item.identity else { continue }
                if origins[item.name] == nil, let old = namesByIdentity[identity], old != item.name, !listed.contains(old),
                   let origin = origins[old] ?? placesByIdentity[identity] {
                    origins[item.name] = origin
                    origins[old] = nil
                    placementNeedsSaving = true
                }
                namesByIdentity[identity] = item.name
            }
            let placed = grid.filled(items.map { origins[$0.name] }, columns: gridColumns)
            var kept: [String: CGPoint] = [:]
            for (item, origin) in zip(items, placed) {
                kept[item.name] = origin
                if let identity = item.identity { placesByIdentity[identity] = origin }
            }
            // Items that are gone lose their place; a new one keeps the place it was just given.
            if pruning, list?.state == .loaded, kept != origins || placementNeedsSaving {
                origins = kept
                placementNeedsSaving = false
                if !placementIsFinders { savePlacement() }
            }
            freeLayout.itemSize = cellSize
            freeLayout.origins = placed
        }
        if collection.collectionViewLayout !== wanted { collection.collectionViewLayout = wanted }
    }

    /// Where every cell stands now, by item name: what the icons start from when they are first put by
    /// hand, so that nothing jumps.
    private func currentOrigins() -> [String: CGPoint] {
        guard let items = list?.items else { return [:] }
        var found: [String: CGPoint] = [:]
        for (row, item) in items.enumerated() {
            if let frame = collection.collectionViewLayout?.layoutAttributesForItem(at: path(forRow: row))?.frame {
                found[item.name] = frame.origin
            }
        }
        return found
    }

    /// Finder's Sort By > None or Snap to Grid (the icons stay where they are, or go onto the grid), or
    /// back to kept sorted. Remembered for the folder. Nothing in a place that is not a folder.
    public func setPlacement(_ mode: IconPlacementMode) {
        guard style == .grid, mode != placement, case .folder = location else { return }
        let before = selectedRows
        if mode.isByHand {
            if !placement.isByHand { origins = currentOrigins() }
            placement = mode
            if mode == .grid { snapToGrid(rows: nil) }
        } else {
            placement = .sorted
            origins = [:]
        }
        savePlacement()
        renamingItem?.nameEditor.cancel()
        isApplying = true
        applyPlacement()
        collection.reloadData()
        setSelection(IndexSet(before), scrolling: false)
        isApplying = false
    }

    /// Moves cells onto the grid: every one (nil), or the ones at these rows of the list while the others
    /// keep their places. Only the record changes; the caller lays out.
    private func snapToGrid(rows: [Int]?) {
        guard let items = list?.items else { return }
        let all = grid.filled(items.map { origins[$0.name] }, columns: gridColumns)
        let snapped: [CGPoint]
        if let rows {
            // The others first, so they keep their places; then the chosen ones find free places near theirs.
            let chosen = Set(rows)
            let order = items.indices.filter { !chosen.contains($0) } + items.indices.filter { chosen.contains($0) }
            let fixed = grid.snapped(order.map { chosen.contains($0) ? all[$0] : grid.origin(of: grid.slot(nearest: all[$0])) })
            var result = all
            for (place, row) in zip(fixed, order) where chosen.contains(row) { result[row] = place }
            snapped = result
        } else {
            snapped = grid.snapped(all)
        }
        for (item, origin) in zip(items, snapped) { origins[item.name] = origin }
    }

    /// Finder's Clean Up (every icon onto the grid, each as near as can be to where it is) and Clean Up
    /// Selection (the selected ones only). For icons put by hand.
    public func cleanUp(selectionOnly: Bool) {
        guard arrangesByHand else { return }
        snapToGrid(rows: selectionOnly ? selectedRows : nil)
        savePlacement()
        relayOutByHand()
    }

    /// Finder's Clean Up By: the icons are set out once in the order of a key, row after row, and stay put
    /// by hand afterwards.
    public func cleanUp(by key: SortKey) {
        guard arrangesByHand, let items = list?.items else { return }
        let ordered = ItemSorting.sorted(items, by: SortRule(key: key, foldersFirst: sort.foldersFirst))
        for (item, origin) in zip(ordered, grid.inOrder(count: ordered.count, columns: gridColumns)) { origins[item.name] = origin }
        savePlacement()
        relayOutByHand()
    }

    /// Icons put by hand are laid out again from the record (after a move, a Clean Up), selection kept.
    private func relayOutByHand() {
        guard arrangesByHand else { return }
        applyPlacement()
        freeLayout.invalidateLayout()
        collection.needsLayout = true
    }

    /// Where a drag of this view's own icons began, and which rows it carries (they are moved by as much
    /// as the drag went when it ends on the view itself).
    private var ownDrag: (start: NSPoint, rows: [Int])?

    public func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                               willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        keepDraggedIconsShown(at: indexPaths)
        guard let window = view.window else { return }
        let start = collection.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        ownDrag = (start, indexPaths.compactMap { row(at: $0) })
    }

    public func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                               endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
        ownDrag = nil
        dragOutEnded(operation, carrying: session.draggingPasteboard)
    }

    /// What follows a drag of the view's icons: ended on the Trash in the Dock, the dragged items go to the
    /// Trash.
    func dragOutEnded(_ operation: NSDragOperation, carrying pasteboard: NSPasteboard) {
        let trashed = FileDrags.filesDroppedOnTrash(operation: operation, pasteboard: pasteboard)
        if !trashed.isEmpty { delegate?.content(self, draggedToTrash: trashed) }
    }

    /// The folder the system flashes before a drag springs it open (nil: none): the square behind its icon
    /// goes for those moments (`IconItem.springFlashIsOff`).
    private func showSpringFlash(on path: String?) {
        for case let item as IconItem in collection.visibleItems() {
            item.springFlashIsOff = path != nil && item.file?.url.path == path
        }
    }

    /// The icons a drag carries stay in their places while they are dragged, as in Finder. (The system's
    /// collection view hides the icons it drags, by the time it says that the drag begins, until the drag is
    /// over.)
    func keepDraggedIconsShown(at indexPaths: Set<IndexPath>) {
        for path in indexPaths { collection.item(at: path)?.view.isHidden = false }
    }

    /// True for a drag of this view's own icons that ends on the view while its icons are put by hand:
    /// the icons are moved, nothing is copied.
    private func movesOwnIcons(_ info: any NSDraggingInfo) -> Bool {
        arrangesByHand && ownDrag != nil && (info.draggingSource as? NSCollectionView) === collection
    }

    /// Moves the dragged icons by as much as the drag went (onto the grid with Snap to Grid).
    func moveIcons(atRows rows: [Int], by delta: CGSize) {
        guard arrangesByHand, let items = list?.items else { return }
        for row in rows where items.indices.contains(row) {
            let from = origins[items[row].name] ?? .zero
            origins[items[row].name] = CGPoint(x: max(0, from.x + delta.width), y: max(0, from.y + delta.height))
        }
        if placement == .grid { snapToGrid(rows: rows) }
        savePlacement()
        relayOutByHand()
    }

    /// Finder's place for a folder's icons, as cells: Finder notes the middle of each icon, a cell starts
    /// half a cell's width to the left of it and above the icon's top.
    func cellOrigin(forFindersPosition position: CGPoint) -> CGPoint {
        CGPoint(x: max(0, (position.x - cellSize.width / 2).rounded()), y: max(0, (position.y - IconItem.topInset - iconSize / 2).rounded()))
    }

    /// A folder Finder has arranged by hand, and Explorer has no record of: it is shown as Finder has it
    /// (nothing is recorded until an icon is moved here).
    private func adoptFindersPlacement(_ settings: FolderViewSettings?) {
        findersArrangesByHand = false
        guard style == .grid, case .folder(let url) = location,
              let arrangement = settings?.iconView?.arrangeBy, let positions = settings?.iconPositions, !positions.isEmpty else { return }
        let mode: IconPlacementMode
        switch arrangement {
        case .freePlacement: mode = .free
        case .snapToGrid: mode = .grid
        case .sorted: return
        }
        findersArrangesByHand = true
        // Explorer's own record of the folder comes first: icons put by hand here, or the folder kept sorted.
        guard placementStore.entry(for: url) == nil, !placement.isByHand else { return }
        let before = selectedRows
        placement = mode
        placementIsFinders = true
        origins = positions.mapValues { cellOrigin(forFindersPosition: $0) }
        isApplying = true
        applyPlacement()
        collection.reloadData()
        setSelection(IndexSet(before), scrolling: false)
        isApplying = false
    }

    /// The colour "#RRGGBB" stands for; nil for anything else.
    nonisolated static func colour(fromHex text: String?) -> NSColor? {
        guard let text, text.hasPrefix("#"), text.count == 7, let value = UInt32(text.dropFirst(), radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    /// "#RRGGBB" for a colour.
    nonisolated static func hex(of colour: NSColor) -> String {
        let rgb = colour.usingColorSpace(.sRGB) ?? colour
        func part(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", part(rgb.redComponent), part(rgb.greenComponent), part(rgb.blueComponent))
    }

    /// The colour behind the icons (Finder's "Background: Color"), or the window's own.
    private(set) var backgroundColour: NSColor?

    /// The picture behind the icons (Finder's "Background: Picture"): its file's path, as last applied.
    private(set) var backgroundPicture: String?
    /// The reading of that picture's file (for tests).
    private(set) var backgroundTask: Task<Void, Never>?

    /// What `BrowserSettings.iconBackground` holds when it is a picture: the file's path.
    nonisolated static func picturePath(from value: String?) -> String? {
        guard let value, value.hasPrefix("/") else { return nil }
        return value
    }

    private func applyBackground() {
        guard isViewLoaded, style == .grid else { return }
        let value = placeSettings.iconBackground
        let colour = Self.colour(fromHex: value)
        if colour != backgroundColour {
            backgroundColour = colour
            scrollView.drawsBackground = colour != nil
            if let colour { scrollView.backgroundColor = colour }
        }
        let picture = Self.picturePath(from: value)
        guard picture != backgroundPicture else { return }
        backgroundPicture = picture
        backgroundTask?.cancel()
        backgroundTask = nil
        guard let picture else {
            collection.backgroundView = nil
            return
        }
        // The picture stands at the top left at its own size and scrolls with the icons, as Finder's does.
        // Its file is read away from the main thread.
        backgroundTask = Task { [weak self] in
            let data = await Task.detached { try? Data(contentsOf: URL(fileURLWithPath: picture), options: .mappedIfSafe) }.value
            guard let self, self.backgroundPicture == picture else { return }
            guard let data, let image = NSImage(data: data) else {
                self.collection.backgroundView = nil
                return
            }
            let view = DisplayImageView(image: image)
            view.imageScaling = .scaleNone
            view.imageAlignment = .alignTopLeft
            self.collection.backgroundViewScrollsWithContent = true
            self.collection.backgroundView = view
        }
    }

    /// Puts the sizes in force: the place's own where it has options of its own, else the folder's where
    /// Finder keeps any for it, else the general ones. The icon size is taken when the one to follow
    /// changes (in the settings, or by going to a folder with another); a size chosen here with
    /// Command-plus or Command-minus stays until then.
    private func resolveSizes() {
        let own = ownOptions
        let text = own?.iconTextSize ?? folderOptions.map { CGFloat($0.displayTextSize) } ?? generalTextSize
        let spacing = own?.iconGridSpacing ?? folderOptions.map { CGFloat($0.gridSpacing) } ?? generalGridSpacing
        let icon = own?.iconViewIconSize ?? folderOptions.map { CGFloat($0.iconSize) } ?? generalIconSize
        var changed = false
        if textSize != text {
            textSize = text
            changed = true
        }
        if gridSpacing != spacing {
            gridSpacing = spacing
            changed = true
        }
        // The label's place and the item info line: the place's own, else the folder's as Finder keeps
        // them, else the general ones.
        let settings = services.settings.current
        let onBottom = own?.iconLabelOnBottom ?? folderOptions?.labelOnBottom ?? settings.iconLabelOnBottom
        let info = own?.iconShowsItemInfo ?? folderOptions?.showsItemInfo ?? settings.iconShowsItemInfo
        if labelOnBottom != onBottom || showsItemInfo != info {
            labelOnBottom = onBottom
            showsItemInfo = info
            changed = true
        }
        if followedIconSize != icon {
            followedIconSize = icon
            if iconSize != icon {
                // Setting the icon size lays everything out again by itself.
                iconSize = icon
                changed = false
            }
        }
        if changed { applySizes() }
    }

    /// Asks for the options Finder keeps for the folder now shown, and takes them when they arrive. Until
    /// then the sizes stay as they are, so going from one folder to the next changes them at most once.
    private func readFolderOptions() {
        folderOptionsTask?.cancel()
        // (The strip's thumbnails keep their size: a folder's icon view options are not the gallery's.)
        guard style == .grid else { return }
        guard case .folder(let url) = location else {
            folderOptionsTask = nil
            if folderOptions != nil {
                folderOptions = nil
                resolveSizes()
            }
            return
        }
        let read = services.folderViewSettings
        folderOptionsTask = Task { [weak self] in
            let settings = await read(url)
            guard let self, !Task.isCancelled, !self.isClosed, self.location == .folder(url) else { return }
            let options = settings?.iconView
            if options != self.folderOptions {
                self.folderOptions = options
                self.resolveSizes()
            }
            self.adoptFindersPlacement(settings)
        }
    }

    /// Waits until the folder's own options have been asked for and taken. For tests.
    func waitForFolderOptions() async {
        await folderOptionsTask?.value
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }

    public override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        layout.minimumInteritemSpacing = 0
        layout.minimumLineSpacing = 0
        layout.sectionInset = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        layout.itemSize = cellSize
        if style == .strip {
            // One row that scrolls sideways.
            layout.scrollDirection = .horizontal
            layout.minimumLineSpacing = Self.stripGap
            layout.sectionInset = NSEdgeInsets(top: Self.stripGap, left: Self.stripGap, bottom: Self.stripGap, right: Self.stripGap)
        }
        collection.collectionViewLayout = layout
        collection.dataSource = self
        collection.delegate = self
        collection.isSelectable = true
        collection.allowsMultipleSelection = true
        collection.allowsEmptySelection = true
        collection.backgroundColors = [.clear]
        collection.register(IconItem.self, forItemWithIdentifier: IconItem.identifier)
        collection.register(IconGroupHeadingView.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                            withIdentifier: IconGroupHeadingView.identifier)
        collection.register(StripGroupHeadingView.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                            withIdentifier: StripGroupHeadingView.identifier)
        // Icons can be dragged to other apps.
        collection.setDraggingSourceOperationMask(FileDrags.allowedOutsideTheApp, forLocal: false)
        // Files can be dropped on a folder's icon, or anywhere else for the folder shown.
        collection.registerForDraggedTypes(FileDrops.draggedTypes)
        collection.setAccessibilityLabel(style == .grid ? "Icons" : "Gallery")
        collection.keys = keys
        keys.view = collection
        // A drag that rests on a folder's icon opens the folder in this window, as in Finder.
        collection.spring.target = { [weak self] point in
            guard let self, let path = self.collection.indexPathForItem(at: point), let file = self.file(at: path),
                  file.isFolder, !file.isPackage else { return nil }
            return file.url.path
        }
        collection.spring.open = { [weak self] folder in
            guard let self, let path = folder as? String, let item = self.list?.items.first(where: { $0.url.path == path }) else { return }
            self.delegate?.content(self, dragSprangOpen: item)
        }
        collection.spring.flashed = { [weak self] folder in self?.showSpringFlash(on: folder as? String) }
        collection.onDragEnded = { [weak self] in
            guard let self else { return }
            self.delegate?.content(self, dragEndedWithDrop: false)
        }
        keys.responder = self
        keys.returnOpens = { [weak self] in self?.services.settings.current.returnOpens ?? true }
        collection.onType = { [weak self] characters, time in self?.typeSelect(characters, at: time) }
        collection.willSelectAll = { [weak self] in self?.showAllGroups() }
        collection.onDoubleClick = { [weak self] path, modifiers in self?.open(at: path, modifiers: modifiers) }
        collection.contextMenu = { [weak self] path in self?.menu(at: path) }
        collection.onForceClick = { [weak self] path, point in self?.forceClick(at: path, point: point) }
        collection.onArrowStopped = { [weak self] arrow, before in self?.moveSelection(arrow, from: before) }

        scrollView.documentView = collection
        scrollView.hasVerticalScroller = style == .grid
        scrollView.hasHorizontalScroller = style == .strip
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        FileViewMessages.install(message, in: root)
        view = root
        applyBackground()
    }

    // MARK: BrowserContentView

    public func show(_ location: Location, selecting urls: [URL]) {
        guard !isClosed else { return }
        loadViewIfNeeded()
        list?.stop()
        self.location = location
        // The options the place has of its own in this view are put on before its items are made.
        takeSettings()
        selection = []
        selectionWanted = urls
        typedPrefix = ""
        let list = services.sources.list(for: location, sort: sort, showsHidden: showsHidden)
        list.onChange = { [weak self, weak list] change in
            guard let self, let list, list === self.list else { return }
            self.apply(change)
        }
        list.onRelocated = { [weak self, weak list] url in
            guard let self, let list, list === self.list else { return }
            self.location = .folder(url)
            self.delegate?.content(self, didMoveTo: self.location, because: .relocated)
        }
        self.list = list
        // (A drag of this view's icons that is still held belongs to the place shown before: let go here,
        // it is a drop of files like any other, not icons of this place being put somewhere else.)
        ownDrag = nil
        namesByIdentity = [:]
        placesByIdentity = [:]
        placementNeedsSaving = false
        findersArrangesByHand = false
        loadPlacement()
        readFolderOptions()
        isApplying = true
        shownCount = 0
        sections = []
        allSections = []
        expandedGroups = []
        groupedPaths = [:]
        itemInfos = [:]
        applyPlacement()
        collection.reloadData()
        isApplying = false
        FileViewMessages.show(list.state, in: message)
        list.start()
        reportSummaryIfChanged(always: true)
    }

    /// Everything the view lists, in its order.
    var shownItems: [FileItem] { list?.items ?? [] }

    /// The item the view shows first: the list's first, or under headings the first of the first group.
    var firstShownItem: FileItem? {
        guard let items = list?.items else { return nil }
        guard let row = sections.first?.rows.first else { return sections.isEmpty ? items.first : nil }
        return items.indices.contains(row) ? items[row] : nil
    }

    public var selectedItems: [FileItem] {
        guard let items = list?.items else { return [] }
        return selectedRows.compactMap { items.indices.contains($0) ? items[$0] : nil }
    }

    public func select(_ urls: [URL]) {
        guard let list else { return }
        // While the place is still being read, what is asked for is selected as it comes to be listed, as
        // the list and column views do. Items are found by name in the folder shown, so a path that spells
        // the folder another way (through a link) finds them too.
        selectionWanted = list.state == .loading ? urls : []
        let found = ItemLookup.rows(for: urls, in: list, folder: location.folderURL, thorough: list.state != .loading).rows
        setSelection(found, scrolling: true)
        selection = currentSelection()
        reportSummaryIfChanged()
    }

    public var summary: ContentSummary {
        guard let list else { return ContentSummary() }
        let state: ContentSummary.State
        switch list.state {
        case .loading: state = .loading
        case .loaded: state = .loaded
        case .failed(let failure): state = .failed(failure)
        }
        return ContentSummary(state: state, itemCount: list.items.count, selectedCount: sections.isEmpty ? collection.selectionIndexPaths.count : selectedRows.count)
    }

    public func focus() {
        view.window?.makeFirstResponder(collection)
    }

    public func screenFrame(for url: URL) -> NSRect? {
        guard let window = view.window, let row = list?.index(of: url), let path = shownPath(forRow: row),
              let item = collection.item(at: path) as? IconItem else { return nil }
        let icon = item.iconView
        let shown = icon.bounds.intersection(icon.visibleRect)
        guard !shown.isEmpty else { return nil }
        return window.convertToScreen(icon.convert(shown, to: nil))
    }

    public func displayedIcon(for url: URL) -> NSImage? {
        guard let row = list?.index(of: url), let path = shownPath(forRow: row) else { return nil }
        return (collection.item(at: path) as? IconItem)?.iconView.image
    }

    public func handleKey(_ event: NSEvent) -> Bool {
        guard FileViewKeyHandler.isViewKey(event) else { return false }
        collection.keyDown(with: event)
        return true
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        folderOptionsTask?.cancel()
        list?.stop()
        list = nil
    }

    // MARK: Icon size

    /// Command-plus: the next larger icon size.
    @objc public func increaseIconSize(_ sender: Any?) {
        guard style == .grid else { return }
        if let next = Self.iconSizes.first(where: { $0 > iconSize }) { iconSize = next }
    }

    /// Command-minus: the next smaller icon size.
    @objc public func decreaseIconSize(_ sender: Any?) {
        guard style == .grid else { return }
        if let next = Self.iconSizes.last(where: { $0 < iconSize }) { iconSize = next }
    }

    /// One cell: an icon with room for its name, or in the strip a thumbnail with a little room round it.
    private var cellSize: NSSize {
        style == .strip ? NSSize(width: iconSize + 2 * Self.stripSquareMargin, height: iconSize + 2 * Self.stripSquareMargin)
                        : IconItem.cellSize(iconSize: iconSize, textSize: textSize, gridSpacing: gridSpacing,
                                            labelOnBottom: labelOnBottom, showsInfo: showsItemInfo)
    }

    private func applySizes() {
        guard isViewLoaded else { return }
        layout.itemSize = cellSize
        layout.invalidateLayout()
        refitGroupRows()
        if arrangesByHand { applyPlacement() }
        for case let item as IconItem in collection.visibleItems() {
            guard let path = collection.indexPath(for: item), let file = file(at: path) else { continue }
            configure(item, with: file)
        }
    }

    // MARK: Following the list

    private func apply(_ change: ItemList.Change) {
        guard let list else { return }
        FileViewMessages.show(list.state, in: message)
        guard let update = LiveUpdate(change) else {
            applyWantedSelection()
            selectAwaited()
            reportSummaryIfChanged()
            return
        }
        let before = selection
        isApplying = true
        // A name being edited survives items coming and going around it, but not its own item being
        // reloaded or the whole grid being made anew.
        let editing = renamingItem.flatMap { collection.indexPath(for: $0) }.flatMap { row(at: $0) }
        // Under headings, and with icons put by hand, the whole grid is made again: an icon may have moved
        // to another group, and a new icon needs a place of its own.
        let grouped = showsHeadings || !sections.isEmpty || arrangesByHand
        if let editing, grouped || !update.appliesAsRows || update.updated.contains(editing) { renamingItem?.nameEditor.cancel() }
        if grouped {
            shownCount = list.items.count
            rebuildSections()
            applyPlacement(pruning: update.isExact)
            collection.reloadData()
        } else if update.appliesAsRows {
            let removed = Set(update.removed.map { IndexPath(item: $0, section: 0) })
            let inserted = Set(update.inserted.map { IndexPath(item: $0, section: 0) })
            collection.performBatchUpdates({
                shownCount = list.items.count
                if !removed.isEmpty { collection.deleteItems(at: removed) }
                if !inserted.isEmpty { collection.insertItems(at: inserted) }
            })
            if !update.updated.isEmpty {
                collection.reloadItems(at: Set(update.updated.map { IndexPath(item: $0, section: 0) }))
            }
        } else {
            shownCount = list.items.count
            collection.reloadData()
        }
        // The same items are selected as before, wherever they are now (found by URL, and by identity
        // when they were renamed).
        setSelection(ItemLookup.rows(of: before, in: list).rows, scrolling: false)
        isApplying = false
        applyWantedSelection()
        selectAwaited()
        selection = currentSelection()
        // Told too when a selected item is the same file with other facts (it has arrived from iCloud, it
        // was written again): whoever shows the selection large shows it as it is now. (Only another file
        // counted, so the gallery kept its cloud for a file that had come down, and an old picture of one
        // that had changed.)
        if selection != before || !update.updated.intersection(IndexSet(selectedRows)).isEmpty { delegate?.contentSelectionDidChange(self) }
        reportSummaryIfChanged()
    }

    /// Selects what `show` was asked to select, as soon as it is listed.
    private func applyWantedSelection() {
        guard let list, !selectionWanted.isEmpty else { return }
        let found = ItemLookup.rows(for: selectionWanted, in: list, folder: location.folderURL, thorough: list.state != .loading).rows
        if !found.isEmpty {
            isApplying = true
            setSelection(found, scrolling: true)
            isApplying = false
            selection = currentSelection()
            delegate?.contentSelectionDidChange(self)
        }
        if list.state != .loading { selectionWanted = [] }
    }

    private func setSelection(_ rows: IndexSet, scrolling: Bool) {
        showRowsBehindShowAll(rows)
        let paths = Set(rows.map { path(forRow: $0) })
        guard collection.selectionIndexPaths != paths else { return }
        collection.selectionIndexPaths = paths
        if scrolling, let first = rows.first {
            collection.scrollToItems(at: [path(forRow: first)], scrollPosition: .nearestHorizontalEdge)
        }
    }

    private func currentSelection() -> [ItemRef] {
        selectedItems.map { ItemRef($0) }
    }

    private func reportSummaryIfChanged(always: Bool = false) {
        let now = summary
        guard always || now != reportedSummary else { return }
        reportedSummary = now
        delegate?.contentSummaryDidChange(self)
    }

    private func userChangedSelection() {
        guard !isApplying else { return }
        // What the user selects is the selection: what was asked for while the place was being read is no
        // longer wanted (it was selected again with the next items to arrive, and scrolled back to).
        selectionWanted = []
        selection = currentSelection()
        delegate?.contentSelectionDidChange(self)
        reportSummaryIfChanged()
    }

    // MARK: NSCollectionViewDataSource

    public func numberOfSections(in collectionView: NSCollectionView) -> Int {
        max(1, sections.count)
    }

    public func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        if sections.isEmpty { return shownCount }
        return sections.indices.contains(section) ? sections[section].rows.count : 0
    }

    public func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let made = collectionView.makeItem(withIdentifier: IconItem.identifier, for: indexPath)
        if let item = made as? IconItem, let file = file(at: indexPath) {
            configure(item, with: file)
        }
        return made
    }

    // A group's heading, across the view above the group's icons.
    public func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                               at indexPath: IndexPath) -> NSView {
        if style == .strip {
            // The strip: the heading stands before its group's first thumbnail.
            let made = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: StripGroupHeadingView.identifier, for: indexPath)
            (made as? StripGroupHeadingView)?.label.stringValue = sections.indices.contains(indexPath.section) ? sections[indexPath.section].title : ""
            return made
        }
        let made = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: IconGroupHeadingView.identifier, for: indexPath)
        if let heading = made as? IconGroupHeadingView {
            let title = sections.indices.contains(indexPath.section) ? sections[indexPath.section].title : ""
            heading.label.stringValue = title
            // Finder's words at the right of a group that does not fit in its row (GV_ALL, GV6).
            let total = allSections.indices.contains(indexPath.section) ? allSections[indexPath.section].rows.count : 0
            heading.showToggle(total > rowLimit ? (expandedGroups.contains(title) ? "Show Less" : "Show All (\(total))") : nil)
            heading.onToggle = { [weak self] in self?.toggleGroup(title) }
        }
        return made
    }

    public func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                               referenceSizeForHeaderInSection section: Int) -> NSSize {
        guard sections.indices.contains(section) else { return .zero }
        if style == .strip {
            // (A row that scrolls sideways gives a heading its width; its height is the row's.)
            return NSSize(width: StripGroupHeadingView.width(for: sections[section].title), height: collectionView.bounds.height)
        }
        return NSSize(width: collectionView.bounds.width, height: Self.headingHeight)
    }

    private func configure(_ item: IconItem, with file: FileItem) {
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        item.showsName = style == .grid
        item.labelOnBottom = style == .strip || labelOnBottom
        item.info = style == .grid && showsItemInfo ? itemInfo(for: file) : nil
        item.show(file, iconSize: iconSize, textSize: textSize, icons: services.icons, scale: scale,
                  showsThumbnail: style == .strip ? stripShowsThumbnails : gridShowsThumbnails,
                  dimmed: !(canSelectItem?(file) ?? true))
    }

    /// The item info line for an item: what has been read, or nothing yet while it is being read (the
    /// line appears under the icon when it arrives, if the icon still shows that item).
    private func itemInfo(for file: FileItem) -> String? {
        // An item shared through iCloud says who shares it (Finder's CS195 and CS195.1).
        if let shared = Self.sharedWords(for: file) { return shared }
        if let known = itemInfos[file.url] { return known.isEmpty ? nil : known }
        guard !itemInfosBeingRead.contains(file.url) else { return nil }
        itemInfosBeingRead.insert(file.url)
        let read = services.itemInfo
        Task { [weak self] in
            let words = await read(file)
            guard let self, !self.isClosed else { return }
            self.itemInfosBeingRead.remove(file.url)
            self.itemInfos[file.url] = words ?? ""
            guard let words, self.showsItemInfo, let row = self.list?.index(of: file.url),
                  let shown = self.collection.item(at: self.path(forRow: row)) as? IconItem, shown.file?.url == file.url else { return }
            shown.info = words
        }
        return nil
    }

    /// Finder's words under the name of an item shared through iCloud: who shares it. Nil for an item
    /// that is not shared.
    nonisolated static func sharedWords(for file: FileItem) -> String? {
        guard let cloud = file.cloud, cloud.isShared else { return nil }
        switch cloud.sharer {
        case .me?: return "Shared by Me"
        case .other(let name?)?: return "Shared by " + name
        case .other(nil)?, nil: return "Shared"
        }
    }

    // MARK: NSCollectionViewDelegate

    /// Every change of the selection the user makes (a click, a drag around icons, Select All) leaves out
    /// the items nobody can select.
    public func collectionView(_ collectionView: NSCollectionView, shouldSelectItemsAt indexPaths: Set<IndexPath>) -> Set<IndexPath> {
        guard let canSelectItem else { return indexPaths }
        return indexPaths.filter { path in file(at: path).map(canSelectItem) ?? false }
    }

    public func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        userChangedSelection()
    }

    public func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        userChangedSelection()
    }

    // MARK: Drops

    let drops = FileDrops()

    /// Where a drop goes: on a folder's icon, into that folder; anywhere else, into the folder shown.
    private func dropTarget(at path: IndexPath?, operation: NSCollectionView.DropOperation) -> (onItem: Bool, folder: URL)? {
        if operation == .on, let path, let file = file(at: path), file.isFolder, !file.isPackage {
            return (true, file.url)
        }
        guard let folder = location.folderURL else { return nil }
        return (false, folder)
    }

    /// The application a drop on an icon would open the files with, when that icon is an application's.
    private func applicationTarget(at path: IndexPath?, operation: NSCollectionView.DropOperation) -> URL? {
        guard operation == .on, let path, let file = file(at: path), file.isApplication else { return nil }
        return file.url
    }

    public func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: any NSDraggingInfo,
                               proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                               dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        // The folder dialog, and a drag from elsewhere: nothing is moved, and the dialog goes to what is
        // dropped (no icon is highlighted, no gap is opened, and the pointer gets no badge).
        if FileDrops.folderDialog(takingFromElsewhere: draggingInfo) != nil {
            guard !FileDrops.urls(in: draggingInfo).isEmpty else { return [] }
            proposedDropOperation.pointee = .before
            let end = sections.last.map { IndexPath(item: $0.rows.count, section: sections.count - 1) } ?? IndexPath(item: shownCount, section: 0)
            proposedDropIndexPath.pointee = end as NSIndexPath
            return .generic
        }
        let proposed = proposedDropIndexPath.pointee as IndexPath
        // On an application's icon: the files are opened with it.
        if let app = applicationTarget(at: proposed, operation: proposedDropOperation.pointee), drops.canOpen(draggingInfo, with: app) {
            return .generic
        }
        guard let target = dropTarget(at: proposed, operation: proposedDropOperation.pointee) else { return [] }
        // Icons put by hand, dragged within their own view: they are moved to where they are let go.
        if !target.onItem, movesOwnIcons(draggingInfo) {
            proposedDropOperation.pointee = .before
            proposedDropIndexPath.pointee = IndexPath(item: shownCount, section: 0) as NSIndexPath
            return .move
        }
        let action = drops.action(for: draggingInfo, into: target.folder)
        guard action != .none else { return [] }
        if !target.onItem {
            // Into the folder shown: no icon is highlighted, and no gap is opened (the folder keeps its own
            // order; `IconGridLayout` draws no gap).
            proposedDropOperation.pointee = .before
            // (The end of the icons: after the last one of the last group.)
            let end = sections.last.map { IndexPath(item: $0.rows.count, section: sections.count - 1) } ?? IndexPath(item: shownCount, section: 0)
            proposedDropIndexPath.pointee = end as NSIndexPath
        }
        return FileDrops.operation(for: action)
    }

    public func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: any NSDraggingInfo,
                               indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        if let dialog = FileDrops.folderDialog(takingFromElsewhere: draggingInfo) {
            return dialog.showDropped(FileDrops.urls(in: draggingInfo))
        }
        if let app = applicationTarget(at: indexPath, operation: dropOperation), drops.canOpen(draggingInfo, with: app) {
            delegate?.content(self, open: FileDrops.urls(in: draggingInfo), withApplication: app)
            return true
        }
        guard let target = dropTarget(at: indexPath, operation: dropOperation) else { return false }
        if !target.onItem, movesOwnIcons(draggingInfo), let drag = ownDrag {
            let end = collection.convert(draggingInfo.draggingLocation, from: nil)
            moveIcons(atRows: drag.rows, by: CGSize(width: end.x - drag.start.x, height: end.y - drag.start.y))
            return true
        }
        let action = drops.action(for: draggingInfo, into: target.folder)
        guard action != .none else { return false }
        if drops.carriesPromises(draggingInfo) {
            drops.receivePromises(draggingInfo, into: target.folder) { [weak self] urls in
                guard let self else { return }
                self.delegate?.content(self, receivedPromisedFiles: urls)
            }
            // (The files come later; the drop is taken now.)
            delegate?.content(self, dragEndedWithDrop: true)
            return true
        }
        delegate?.content(self, drop: FileDrops.urls(in: draggingInfo), into: target.folder, action: action)
        return true
    }

    /// What an item writes to the pasteboard when it is dragged: the file's URL.
    public func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
        guard let file = file(at: indexPath) else { return nil }
        return file.url as NSURL
    }

    // MARK: Clicks

    private func open(at path: IndexPath, modifiers: NSEvent.ModifierFlags) {
        guard let file = file(at: path) else { return }
        let opened = collection.selectionIndexPaths.contains(path) ? selectedItems : [file]
        delegate?.content(self, open: opened, modifiers: modifiers.intersection([.command, .option, .control, .shift]))
    }

    /// False for an item nobody can select (`canSelectItem`): a click of any kind on one is a click on
    /// empty space. (Selecting in code does not ask the delegate, so whoever selects for the user asks here.)
    private func canSelect(_ path: IndexPath) -> Bool {
        guard let canSelectItem else { return true }
        return file(at: path).map(canSelectItem) ?? false
    }

    /// Finder's force click: the item is selected alone when it was not; on its name the name is edited
    /// (not in the gallery's strip, which shows no names), elsewhere Quick Look shows it.
    func forceClick(at path: IndexPath, point: NSPoint) {
        guard canSelect(path) else { return }
        let onName = (collection.item(at: path) as? IconItem).map { item in
            style == .grid && item.nameField.convert(item.nameField.bounds, to: collection).contains(point)
        } ?? false
        if !collection.selectionIndexPaths.contains(path) || (onName && collection.selectionIndexPaths.count != 1) {
            collection.selectionIndexPaths = [path]
            userChangedSelection()
        }
        if onName { beginRename(with: nil) } else { toggleQuickLook() }
    }

    /// Finder's rule for a right-click: on an item that is not selected, just that item is selected first;
    /// on a selected item the selection stays; on empty space the menu is the background's.
    private func menu(at path: IndexPath?) -> NSMenu? {
        guard let path, canSelect(path) else { return delegate?.content(self, menuFor: []) }
        if !collection.selectionIndexPaths.contains(path) {
            collection.selectionIndexPaths = [path]
            userChangedSelection()
        }
        return delegate?.content(self, menuFor: selectedItems)
    }

    // MARK: Keys (FileViewKeyResponder)

    public func beginPathEntry(with text: String) {
        delegate?.content(self, beginPathEntryWith: text)
    }

    public func toggleQuickLook() {
        delegate?.contentToggleQuickLook(self)
    }

    public func openSelection(modifiers: NSEvent.ModifierFlags) {
        let items = selectedItems
        guard !items.isEmpty else { return }
        delegate?.content(self, open: items, modifiers: modifiers)
    }

    // MARK: Renaming

    /// The item whose name is being edited, if any.
    private weak var renamingItem: IconItem?
    /// An item to select as soon as it is listed, whether to rename it then, and how long to wait.
    private var awaited: (url: URL, renames: Bool, until: Date)?

    public func beginRename() {
        beginRename(with: nil)
    }

    @discardableResult
    public func beginRename(with text: String?) -> Bool {
        guard collection.selectionIndexPaths.count == 1, let path = collection.selectionIndexPaths.first else { return false }
        collection.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
        collection.layoutSubtreeIfNeeded()
        guard let item = collection.item(at: path) as? IconItem, let file = item.file else { return false }
        // What is in the Trash keeps its name, as in Finder.
        guard !Paths.isInTrash(file.url.path) else { return false }
        renamingItem = item
        let opened = item.nameEditor.begin(in: item.nameField, text: text ?? file.displayName) { [weak self] typed in
            guard let self else { return }
            self.renamingItem = nil
            if let window = self.collection.window, window.firstResponder === window { window.makeFirstResponder(self.collection) }
            if let typed { self.delegate?.content(self, rename: file, to: typed) }
        }
        if !opened { renamingItem = nil }
        return opened
    }

    public func renameEnded(for url: URL, at newURL: URL?) {
        if let newURL {
            reveal(newURL, renaming: false)
        } else if let list, let row = list.index(of: url), let path = shownPath(forRow: row) {
            // The item's own name goes back under its icon.
            collection.reloadItems(at: [path])
        }
    }

    public func reveal(_ url: URL, renaming: Bool) {
        awaited = (url, renaming, Date().addingTimeInterval(5))
        selectAwaited()
    }

    /// Called whenever items arrived: selects the awaited one once it is among them.
    private func selectAwaited() {
        guard let awaited, let list else { return }
        guard Date() <= awaited.until else {
            self.awaited = nil
            return
        }
        guard let row = list.index(of: awaited.url), row < shownCount else { return }
        self.awaited = nil
        isApplying = true
        setSelection(IndexSet(integer: row), scrolling: true)
        isApplying = false
        let before = selection
        selection = currentSelection()
        if selection.map(\.url) != before.map(\.url) { delegate?.contentSelectionDidChange(self) }
        reportSummaryIfChanged()
        if awaited.renames {
            Task { [weak self] in self?.beginRename(with: nil) }
        }
    }

    /// An arrow key that selected nothing new. Where some items cannot be selected (`canSelectItem`), the
    /// item on that side may be one of them, and a collection view stops there, where a table goes on past
    /// such rows (the column and list views). So the selection goes on to the nearest item on that side that
    /// can be selected: in the same row for Left and Right, in the same column for Up and Down. With none
    /// there, it stays as it was before the key.
    private func moveSelection(_ arrow: FileCollectionView.Arrow, from before: Set<IndexPath>) {
        guard let canSelectItem, let items = list?.items else { return }
        let forward = arrow == .right || arrow == .down
        let rows = (0..<min(shownCount, items.count)).filter { canSelectItem(items[$0]) }
        var target: Int?
        if before.isEmpty {
            // Nothing was selected: the first item, or for Left and Up the last, as in Finder.
            target = forward ? rows.first : rows.last
        } else if before.count == 1, let start = before.first, let from = collection.layoutAttributesForItem(at: start)?.frame {
            let sideways = arrow == .left || arrow == .right
            // (Down is where y grows in a flipped view.)
            let sign: CGFloat = (forward ? 1 : -1) * (sideways || collection.isFlipped ? 1 : -1)
            var nearest = CGFloat.infinity
            for row in rows {
                guard let path = shownPath(forRow: row), path != start,
                      let frame = collection.layoutAttributesForItem(at: path)?.frame,
                      abs(sideways ? frame.midY - from.midY : frame.midX - from.midX) < 1 else { continue }
                let away = (sideways ? frame.midX - from.midX : frame.midY - from.midY) * sign
                if away > 0, away < nearest {
                    nearest = away
                    target = row
                }
            }
        }
        if let target {
            setSelection(IndexSet(integer: target), scrolling: true)
            userChangedSelection()
        } else if collection.selectionIndexPaths != before {
            // (The collection view gave the selection up for an item nobody can select.)
            collection.selectionIndexPaths = before
            userChangedSelection()
        }
    }

    /// Tab and Shift-Tab: the next or previous item by name, whatever the sort; it wraps around.
    public func selectAdjacentByName(forward: Bool) {
        guard let items = list?.items else { return }
        let byName = items.indices.filter { canSelectItem?(items[$0]) ?? true }
            .sorted { items[$0].displayName.localizedStandardCompare(items[$1].displayName) == .orderedAscending }
        guard !byName.isEmpty else { return }
        let current = selectedRows.min()
        let next: Int
        if let current, let place = byName.firstIndex(of: current) {
            next = byName[(place + (forward ? 1 : byName.count - 1)) % byName.count]
        } else {
            next = forward ? byName[0] : byName[byName.count - 1]
        }
        setSelection(IndexSet(integer: next), scrolling: true)
        userChangedSelection()
    }

    /// Typing the start of a name selects the first item, in name order, whose name starts with it. A
    /// collection view has no such thing of its own. Characters typed in quick succession add up; after a
    /// pause a new name starts.
    private func typeSelect(_ characters: String, at time: TimeInterval) {
        if time - lastTypedAt > FileViewKeyHandler.typingInterval { typedPrefix = "" }
        lastTypedAt = time
        typedPrefix += characters
        guard let items = list?.items else { return }
        var best: Int?
        for (row, item) in items.enumerated()
        where item.displayName.range(of: typedPrefix, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
            && canSelectItem?(item) ?? true {
            if let found = best, items[found].displayName.localizedStandardCompare(item.displayName) != .orderedDescending { continue }
            best = row
        }
        guard let best else { return }
        setSelection(IndexSet(integer: best), scrolling: true)
        userChangedSelection()
    }
}

/// The heading of a group in the gallery's strip: the group's words before its first thumbnail, in the
/// middle of the row's height.
final class StripGroupHeadingView: NSView, NSCollectionViewElement {
    static let identifier = NSUserInterfaceItemIdentifier("StripGroupHeading")
    static let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
    static let padding: CGFloat = 10
    let label = NSTextField(labelWithString: "")

    /// How wide the heading is for its words: the words and the room at their sides, never wider than 160.
    static func width(for title: String) -> CGFloat {
        let words = (title as NSString).size(withAttributes: [.font: font]).width
        return min(160, (words + 2 * padding).rounded(.up))
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = Self.font
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.padding),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Self.padding / 2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
}

/// The heading of a group of icons ("Today", "Images"): Finder's words, at the left over the group.
final class IconGroupHeadingView: NSView, NSCollectionViewElement {
    static let identifier = NSUserInterfaceItemIdentifier("IconGroupHeading")
    let label = NSTextField(labelWithString: "")
    /// "Show All (N)" or "Show Less" at the right of the heading; hidden for a group that fits in its row.
    let toggle = NSButton(title: "", target: nil, action: nil)
    /// Called when the button is pressed.
    var onToggle: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        toggle.isBordered = false
        toggle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        toggle.contentTintColor = .secondaryLabelColor
        toggle.target = self
        toggle.action = #selector(toggled(_:))
        toggle.isHidden = true
        toggle.translatesAutoresizingMaskIntoConstraints = false
        addSubview(toggle)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -8),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            toggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            toggle.firstBaselineAnchor.constraint(equalTo: label.firstBaselineAnchor),
        ])
        setAccessibilityRole(.staticText)
    }

    /// Shows the button with these words, or (nil) takes it away.
    func showToggle(_ title: String?) {
        toggle.isHidden = title == nil
        toggle.title = title ?? ""
    }

    @objc private func toggled(_ sender: Any?) {
        onToggle?()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
}

/// The collection view of the icon view: it shows a key press to the shared key handler first, selects by
/// typed name, and reports double-clicks and right-clicks.
final class FileCollectionView: NSCollectionView {
    /// Folders spring open under a drag (`SpringLoading.swift`).
    let spring = SpringLoader()
    /// Called when a drag that had been over the view is over, dropped somewhere or cancelled.
    var onDragEnded: (() -> Void)?

    /// The drag ended, here or somewhere else. (One of a drag destination's optional calls: passed on only
    /// where the system's view has it, as in the sidebar's list.)
    override func draggingEnded(_ sender: any NSDraggingInfo) {
        if Self.systemViewEndsDrags { super.draggingEnded(sender) }
        onDragEnded?()
    }

    /// Whether the system's collection view answers the end of a drag itself.
    static let systemViewEndsDrags = NSCollectionView.instancesRespond(to: #selector(NSDraggingDestination.draggingEnded(_:)))
    var keys: FileViewKeyHandler?
    /// Characters that select by name, with the time they were typed.
    var onType: ((String, TimeInterval) -> Void)?
    var onDoubleClick: ((IndexPath, NSEvent.ModifierFlags) -> Void)?
    /// Asked for the menu of a right-click: the item under it, or nil for empty space.
    var contextMenu: ((IndexPath?) -> NSMenu?)?
    /// Called right before everything is selected (Command-A): a view that holds icons back shows them.
    var willSelectAll: (() -> Void)?

    override func selectAll(_ sender: Any?) {
        willSelectAll?()
        super.selectAll(sender)
    }
    /// A force click on an item, with the point in the collection view's coordinates.
    var onForceClick: ((IndexPath, NSPoint) -> Void)?

    /// An arrow key.
    enum Arrow {
        case left, right, up, down

        /// The arrow a key press is when the key is pressed alone: with Shift it adds to the selection, and
        /// with the other modifiers it is another command.
        init?(_ event: NSEvent) {
            guard event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty else { return nil }
            switch event.keyCode {
            case 123: self = .left
            case 124: self = .right
            case 125: self = .down
            case 126: self = .up
            default: return nil
            }
        }
    }

    /// Called when an arrow key pressed alone selected nothing new (there is no item on that side, or the
    /// one there cannot be selected), with the selection as it was before the key.
    var onArrowStopped: ((Arrow, Set<IndexPath>) -> Void)?

    /// A force click: on a name it renames, elsewhere on an item it previews, as in Finder.
    override func quickLook(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let path = indexPathForItem(at: point), let onForceClick else {
            super.quickLook(with: event)
            return
        }
        onForceClick(path, point)
    }

    override func keyDown(with event: NSEvent) {
        let typing = keys?.isTyping(at: event.timestamp) ?? false
        if keys?.handle(event) == true { return }
        if FileViewKeyHandler.action(for: event, isTyping: typing) == .typing, let characters = event.characters {
            onType?(characters, event.timestamp)
            return
        }
        let before = selectionIndexPaths
        super.keyDown(with: event)
        if let onArrowStopped, let arrow = Arrow(event), selectionIndexPaths.subtracting(before).isEmpty {
            onArrowStopped(arrow, before)
        }
    }

    /// A click on an item in a window that is not the active one selects the item at once, as in Finder
    /// (AppKit by itself only brings the window forward). A click on empty space only brings the window
    /// forward: the selection stays as it was.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        firstClickAsked = event?.timestamp
        guard let event else { return false }
        return indexPathForItem(at: convert(event.locationInWindow, from: nil)) != nil
    }

    /// When the click AppKit last asked about was made (`acceptsFirstMouse`).
    private var firstClickAsked: TimeInterval?

    /// For the click that brings the window forward, the collection view answers for the pictures and names
    /// of its items (`FileTables.viewAnswering`), until AppKit has put its question (`acceptsFirstMouse`).
    /// From then on, and at every other time, this is AppKit's own answer: a collection view finds the item
    /// under a point by this very method, also while it handles the click itself.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        let event = NSApp.currentEvent
        guard let event, event.timestamp != firstClickAsked else { return hit }
        return FileTables.viewAnswering(for: hit, in: self, event: event, windowIsKey: window?.isKeyWindow ?? true)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard event.clickCount == 2, let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return }
        onDoubleClick?(path, event.modifierFlags)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        ContextMenus.shown(contextMenu?(indexPathForItem(at: convert(event.locationInWindow, from: nil))))
    }
}

/// A flow layout whose rows start at the left edge and keep the cells side by side, as Finder's icon view
/// does. (A flow layout by itself spreads each row's cells over the whole width.)
final class IconGridLayout: NSCollectionViewFlowLayout {
    /// How many cells fit in one row at the width the view has.
    var cellsPerRow: Int {
        let width = (collectionView?.bounds.width ?? 0) - sectionInset.left - sectionInset.right
        let step = itemSize.width + minimumInteritemSpacing
        guard step > 0 else { return 1 }
        return max(1, Int(((width + minimumInteritemSpacing) / step).rounded(.down)))
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        // Asked across the whole width: a cell moved left may lie inside `rect` where its spread-out place
        // did not.
        var wide = rect
        wide.origin.x = 0
        wide.size.width = max(collectionViewContentSize.width, rect.maxX)
        return super.layoutAttributesForElements(in: wide).map(aligned)
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        super.layoutAttributesForItem(at: indexPath).map(aligned)
    }

    /// No gap opens between icons while files are dragged over the grid: they go into the folder, which
    /// keeps its own order.
    override func layoutAttributesForInterItemGap(before indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        nil
    }

    private func aligned(_ attributes: NSCollectionViewLayoutAttributes) -> NSCollectionViewLayoutAttributes {
        guard attributes.representedElementCategory == .item, let path = attributes.indexPath,
              let copy = attributes.copy() as? NSCollectionViewLayoutAttributes else { return attributes }
        let column = path.item % cellsPerRow
        copy.frame.origin.x = sectionInset.left + CGFloat(column) * (itemSize.width + minimumInteritemSpacing)
        return copy
    }
}

/// The name under an icon, drawn as Finder's icon view draws it: on at most two lines, broken between
/// words where it can be, the second line cut in the middle when the name is longer than two lines.
/// (A text field by itself cuts the end of the last line.) While the name is being edited it is a plain
/// text field.
///
/// The cell keeps nothing of its own: AppKit copies cells bit for bit, and a copy does not own what a
/// Swift property refers to (see `ListHeaderCell`). The lines last worked out are kept by the field.
final class IconLabelCell: NSTextFieldCell {
    /// The room a text field leaves at each side of its text.
    static let sideInset: CGFloat = 2

    /// The lines a name is drawn on at a width: one, or two with the second cut in the middle if needed.
    static func lines(of name: String, font: NSFont, width: CGFloat) -> [String] {
        let whole = name as NSString
        guard whole.length > 0, width > 0 else { return [name] }
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        guard whole.size(withAttributes: attributes).width > width else { return [name] }
        let typesetter = CTTypesetterCreateWithAttributedString(NSAttributedString(string: name, attributes: attributes))
        let fitting = min(max(CTTypesetterSuggestLineBreak(typesetter, 0, Double(width)), 1), whole.length)
        // Never split a character made of several code units.
        let end = whole.rangeOfComposedCharacterSequence(at: fitting - 1).upperBound
        guard end < whole.length else { return [name] }
        let first = whole.substring(to: end).trimmingCharacters(in: .whitespaces)
        let rest = whole.substring(from: end).trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return [first] }
        return [first, cutInTheMiddle(rest, font: font, width: width)]
    }

    /// `text`, or as much of its start and end as fits in `width` with an ellipsis between them: the end
    /// gets up to half of the room, by width, and the start gets what the end leaves. That is what Finder
    /// shows ("rvices_S…mework" and "ces_Swi…mework" in 141 points; other ways of sharing the room give
    /// other letters).
    static func cutInTheMiddle(_ text: String, font: NSFont, width: CGFloat) -> String {
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        func measure(_ candidate: String) -> CGFloat { (candidate as NSString).size(withAttributes: attributes).width }
        guard measure(text) > width else { return text }
        let ellipsis = "…"
        let half = (width - measure(ellipsis)) / 2
        guard half > 0 else { return ellipsis }
        let characters = Array(text)
        /// The most characters, counted from one end, that are no wider than `room`.
        func count(upTo room: CGFloat, _ piece: (Int) -> String) -> Int {
            var low = 0
            var high = characters.count - 1
            while low < high {
                let middle = (low + high + 1) / 2
                if measure(piece(middle)) <= room { low = middle } else { high = middle - 1 }
            }
            return low
        }
        let tail = count(upTo: half) { String(characters.suffix($0)) }
        let ending = String(characters.suffix(tail))
        let head = min(count(upTo: 2 * half - measure(ending)) { String(characters.prefix($0)) }, characters.count - 1 - tail)
        return String(characters.prefix(max(head, 0))) + ellipsis + ending
    }

    /// From one line's top to the next line's (not rounded: Finder's second line sits 20.3 points under
    /// its first at 17-point text).
    static func lineHeight(of font: NSFont) -> CGFloat {
        font.ascender - font.descender + font.leading
    }

    /// The height of `count` lines, in whole points.
    static func height(ofLines count: Int, font: NSFont) -> CGFloat {
        (lineHeight(of: font) * CGFloat(count)).rounded(.up)
    }

    /// True when the cell draws the name itself: always, except while the name is being edited.
    private var drawsOwnLines: Bool { !isEditable && font != nil }

    private func ownLines(width: CGFloat) -> [String] {
        guard let font else { return [stringValue] }
        let field = controlView as? IconLabelField
        if let cached = field?.lines, cached.name == stringValue, cached.size == font.pointSize, cached.width == width { return cached.lines }
        let lines = Self.lines(of: stringValue, font: font, width: width)
        field?.lines = (stringValue, font.pointSize, width, lines)
        return lines
    }

    override func cellSize(forBounds rect: NSRect) -> NSSize {
        guard drawsOwnLines, let font else { return super.cellSize(forBounds: rect) }
        let room = max(rect.width - 2 * Self.sideInset, 1)
        let lines = ownLines(width: room)
        let widest = lines.map { ($0 as NSString).size(withAttributes: [.font: font]).width.rounded(.up) }.max() ?? 0
        return NSSize(width: min(widest, room) + 2 * Self.sideInset, height: Self.height(ofLines: lines.count, font: font))
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard drawsOwnLines, let font else {
            super.drawInterior(withFrame: cellFrame, in: controlView)
            return
        }
        let room = max(cellFrame.width - 2 * Self.sideInset, 1)
        // The control is flipped (as every text field is): lines go down from the top.
        Self.draw(ownLines(width: room), font: font, colour: textColor ?? .labelColor, in: cellFrame, flipped: controlView.isFlipped)
    }

    /// Draws a name's lines in a cell's frame: each in the middle of the width, from the top down.
    static func draw(_ lines: [String], font: NSFont, colour: NSColor, in frame: NSRect, flipped: Bool) {
        let room = max(frame.width - 2 * sideInset, 1)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byClipping
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: colour, .paragraphStyle: style]
        let height = lineHeight(of: font)
        for (index, line) in lines.enumerated() {
            let y = flipped ? frame.minY + CGFloat(index) * height : frame.maxY - CGFloat(index + 1) * height
            // One point more than the line needs, so a line is never left out for a fraction of a point.
            (line as NSString).draw(in: NSRect(x: frame.minX + sideInset, y: y, width: room, height: height + 1), withAttributes: attributes)
        }
    }
}

/// The text field of a name under an icon: a label with `IconLabelCell` as its cell.
final class IconLabelField: NSTextField {
    /// The lines the cell last worked out for a name, a text size and a width.
    var lines: (name: String, size: CGFloat, width: CGFloat, lines: [String])?

    override class var cellClass: AnyClass? {
        get { IconLabelCell.self }
        set { _ = newValue }
    }

    static func make() -> IconLabelField {
        let field = IconLabelField(frame: .zero)
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.isEditable = false
        field.isSelectable = false
        field.textColor = .labelColor
        return field
    }
}

/// One icon with its name.
final class IconItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("ExplorerIconItem")

    /// Finder's cell: 6 points above the icon, 9 between the icon and the name.
    static let topInset: CGFloat = 6
    static let nameGap: CGFloat = 9

    let iconView = DisplayImageView()
    let nameField: NSTextField = IconLabelField.make()
    /// The rounded shapes behind the icon and the name of a selected item.
    private let iconBackdrop = NSView()
    private let nameBackdrop = NSView()
    private let loader = FileIconLoader()
    /// The rename in progress under this icon, if any.
    let nameEditor = NameEditor()
    private var thumbnail: Task<Void, Never>?
    private var iconSize: CGFloat = 64
    private var textSize: CGFloat = 12
    private(set) var file: FileItem?
    /// False in the gallery's strip: the thumbnail alone, its selection square round it.
    var showsName = true {
        didSet {
            nameField.isHidden = !showsName && !nameEditor.isEditing
            placeContents()
        }
    }

    /// Finder's "Label position": the name under the icon (true), or to its right.
    var labelOnBottom = true {
        didSet {
            guard labelOnBottom != oldValue else { return }
            nameField.alignment = labelOnBottom ? .center : .left
            infoField.alignment = labelOnBottom ? .center : .left
            placeContents()
        }
    }

    /// Finder's "Show item info" line under the name (how many items a folder holds, a picture's size);
    /// nil: no line.
    var info: String? {
        didSet {
            guard info != oldValue else { return }
            infoField.stringValue = info ?? ""
            infoField.isHidden = info == nil
            placeContents()
        }
    }

    /// The item info line: smaller than the name, in the blue Finder writes it in.
    let infoField = NSTextField(labelWithString: "")

    /// The text sizes of the info line for a name's text size, and the height of that line.
    static func infoFont(textSize: CGFloat) -> NSFont { .systemFont(ofSize: max(textSize - 2, 9)) }
    static func infoHeight(textSize: CGFloat) -> CGFloat { (infoFont(textSize: textSize).boundingRectForFont.height).rounded(.up) }
    /// How wide the text beside an icon is, with names to the right.
    static func sideLabelWidth(textSize: CGFloat, gridSpacing: CGFloat) -> CGFloat {
        max(textSize * 9, 90) + max(gridSpacing - 54, -30)
    }

    /// The size of one cell of the grid: the icon, room for two lines of name, and the space around them.
    ///
    /// Measured in Finder at icon size 104, grid spacing 54 and 17-point text: 150 by 168. The grid spacing
    /// is taken to widen and heighten the cell point for point; only that one setting has been measured.
    static func cellSize(iconSize: CGFloat, textSize: CGFloat, gridSpacing: CGFloat = 54, labelOnBottom: Bool = true,
                         showsInfo: Bool = false) -> NSSize {
        let lines = IconLabelCell.height(ofLines: 2, font: .systemFont(ofSize: textSize))
        let info = showsInfo ? infoHeight(textSize: textSize) : 0
        let below = max(gridSpacing - 46, 2)
        if labelOnBottom {
            return NSSize(width: max(iconSize + gridSpacing - 8, iconSize + 8, 40),
                          height: topInset + iconSize + nameGap + lines + info + below)
        }
        // Names to the right: the icon, then the text beside it. (Not measured against Finder's cell.)
        return NSSize(width: topInset + iconSize + nameGap + sideLabelWidth(textSize: textSize, gridSpacing: gridSpacing) + below,
                      height: max(iconSize, lines + info) + 2 * topInset + below)
    }

    override func loadView() {
        let root = IconItemView()
        root.onLayout = { [weak self] in self?.placeContents() }
        // The squares' colours are set as layer colours, fixed when set: they are set again when the Mac
        // turns light or dark.
        root.onAppearanceChange = { [weak self] in self?.updateSelectionLook() }
        for backdrop in [iconBackdrop, nameBackdrop] {
            backdrop.wantsLayer = true
            backdrop.layer?.cornerRadius = 8
            backdrop.isHidden = true
            root.addSubview(backdrop)
        }
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.setAccessibilityElement(false)
        nameField.alignment = .center
        nameField.maximumNumberOfLines = 2
        nameField.lineBreakMode = .byWordWrapping
        infoField.lineBreakMode = .byTruncatingTail
        infoField.alignment = .center
        infoField.textColor = .systemBlue
        infoField.isHidden = true
        root.addSubview(iconView)
        root.addSubview(nameField)
        root.addSubview(infoField)
        view = root
    }

    /// Shows a file: its type's icon at once, its own icon and then a thumbnail of its contents as they
    /// arrive.
    /// `dimmed`: the item cannot be selected here (a file in the folder dialog); it is drawn as a hidden file
    /// is.
    func show(_ file: FileItem, iconSize: CGFloat, textSize: CGFloat, icons: any IconProviding, scale: CGFloat,
              showsThumbnail: Bool = true, dimmed: Bool = false) {
        _ = view
        thumbnail?.cancel()
        let keepsEdit = nameEditor.isEditing && self.file?.url == file.url
        if nameEditor.isEditing, !keepsEdit { nameEditor.cancel() }
        self.file = file
        self.iconSize = iconSize
        self.textSize = textSize
        if !keepsEdit { nameField.stringValue = file.displayName }
        nameField.font = .systemFont(ofSize: textSize)
        infoField.font = Self.infoFont(textSize: textSize)
        nameField.toolTip = file.displayName
        view.alphaValue = file.isHidden || dimmed ? 0.5 : 1
        view.setAccessibilityLabel(file.displayName)
        loader.load(file, pointSize: iconSize, scale: scale, from: icons) { [weak self] image in
            self?.iconView.image = image
        }
        let url = file.url
        guard showsThumbnail, !file.isDirectory else {
            updateSelectionLook()
            placeContents()
            return
        }
        thumbnail = Task { [weak self] in
            let image = await icons.thumbnail(for: file, pointSize: CGSize(width: iconSize, height: iconSize), scale: scale)
            guard let self, !Task.isCancelled, let image, self.file?.url == url else { return }
            self.loader.cancel()
            self.iconView.image = image
        }
        updateSelectionLook()
        placeContents()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        nameEditor.cancel()
        loader.cancel()
        thumbnail?.cancel()
        thumbnail = nil
        file = nil
        iconView.image = nil
        info = nil
        springFlashIsOff = false
    }

    override var isSelected: Bool {
        didSet { updateSelectionLook() }
    }

    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { updateSelectionLook() }
    }

    /// True for the moments in which the system flashes the folder before a drag springs it open. The square
    /// behind the icon goes for them and the name stays as it is, as in Finder (macOS 26.7.3, in a screen
    /// recording of a drag resting on a folder's icon: the square goes and comes back twice, about a tenth of
    /// a second each, and the folder opens a tenth after the last).
    var springFlashIsOff = false {
        didSet { if springFlashIsOff != oldValue { updateSelectionLook() } }
    }

    /// Whether the square behind the icon and the selection colour behind the name are shown.
    var showsSelectionSquare: Bool { !iconBackdrop.isHidden }
    var showsNameSelected: Bool { !nameBackdrop.isHidden }

    /// The picture that follows the pointer while the item is dragged: its icon, and its name as a selected
    /// item's name is shown, in white on the selection colour, as in Finder. (Left to the system, the picture is
    /// what the item's view draws by itself: the icon and the name in the colour of an unselected one, the
    /// colour behind a selected name being a layer's.)
    override var draggingImageComponents: [NSDraggingImageComponent] {
        guard let picture = iconView.image, iconView.frame.width > 0, picture.size.width > 0, picture.size.height > 0 else {
            return super.draggingImageComponents
        }
        // (The parts are placed in the item's room counted from its bottom edge, whichever way its view counts.)
        let height = view.bounds.height
        func fromBelow(_ frame: NSRect) -> NSRect {
            view.isFlipped ? NSRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height) : frame
        }
        let icon = NSDraggingImageComponent(key: .icon)
        icon.contents = picture
        icon.frame = fromBelow(Self.fitted(picture.size, in: iconView.frame))
        guard showsName, nameField.frame.width > 0, let font = nameField.font else { return [icon] }
        let label = NSDraggingImageComponent(key: .label)
        label.contents = draggedName(font: font)
        label.frame = fromBelow(nameBackdrop.frame)
        return [icon, label]
    }

    /// Where a picture of `size` lies in `room` when it is shown as large as fits, in the middle.
    static func fitted(_ size: NSSize, in room: NSRect) -> NSRect {
        let scale = min(room.width / size.width, room.height / size.height)
        let fitted = NSSize(width: size.width * scale, height: size.height * scale)
        return NSRect(x: room.midX - fitted.width / 2, y: room.midY - fitted.height / 2, width: fitted.width, height: fitted.height)
    }

    /// The name as a selected item's is drawn: the lines the item shows, in white on the selection colour.
    private func draggedName(font: NSFont) -> NSImage {
        let room = nameBackdrop.frame.size
        let text = NSRect(x: nameField.frame.minX - nameBackdrop.frame.minX, y: nameField.frame.minY - nameBackdrop.frame.minY,
                          width: nameField.frame.width, height: nameField.frame.height)
        let lines = IconLabelCell.lines(of: nameField.stringValue, font: font, width: max(text.width - 2 * IconLabelCell.sideInset, 1))
        let radius = min(nameBackdrop.layer?.cornerRadius ?? 8, room.height / 2)
        let appearance = view.effectiveAppearance
        return NSImage(size: room, flipped: false) { rect in
            appearance.performAsCurrentDrawingAppearance {
                NSColor.selectedContentBackgroundColor.setFill()
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
                IconLabelCell.draw(lines, font: font, colour: .alternateSelectedControlTextColor, in: text, flipped: false)
            }
            return true
        }
    }

    /// A selected item has a soft rounded square behind its icon and its name on the selection colour, as
    /// in Finder. So has a folder that a drag would be dropped on (Finder on macOS 26.7.3, in a screen
    /// recording: the same square and the same name, from the moment the drag comes over the folder).
    private func updateSelectionLook() {
        let selected = isSelected || highlightState == .forSelection || highlightState == .asDropTarget
        iconBackdrop.isHidden = !selected || springFlashIsOff
        nameBackdrop.isHidden = !selected || !showsName
        // In the gallery's strip Finder's square is a lighter grey, with corners of 5 points (its colour on
        // the strip's ground is that of the tertiary label colour; measured 2026-11-26).
        iconBackdrop.layer?.backgroundColor = showsName
            ? NSColor.unemphasizedSelectedContentBackgroundColor.withAlphaComponent(0.6).cgColor
            : NSColor.tertiaryLabelColor.cgColor
        iconBackdrop.layer?.cornerRadius = showsName ? 8 : 5
        nameBackdrop.layer?.backgroundColor = NSColor.selectedContentBackgroundColor.cgColor
        nameField.textColor = selected ? .alternateSelectedControlTextColor : .labelColor
    }

    /// Names to the right of the icons: the icon at the left, in the middle of the cell's height; the name
    /// and the info line beside it, together in the middle too.
    private func placeBeside() {
        let bounds = view.bounds
        let icon = NSRect(x: Self.topInset, y: ((bounds.height - iconSize) / 2).rounded(), width: iconSize, height: iconSize)
        iconView.frame = icon
        iconBackdrop.frame = icon.insetBy(dx: -4, dy: -4)
        let x = icon.maxX + Self.nameGap
        let infoHeight = info == nil ? 0 : Self.infoHeight(textSize: textSize)
        let room = NSSize(width: max(bounds.width - x - 4, 0), height: max(bounds.height - infoHeight, 0))
        let wanted = nameField.cell?.cellSize(forBounds: NSRect(origin: .zero, size: room)) ?? room
        let text = NSSize(width: min(wanted.width.rounded(.up), room.width), height: min(wanted.height.rounded(.up), room.height))
        let top = ((bounds.height - text.height - infoHeight) / 2).rounded()
        nameField.frame = NSRect(x: x, y: top, width: text.width, height: text.height)
        nameBackdrop.frame = nameField.frame.insetBy(dx: -3, dy: -1)
        infoField.frame = NSRect(x: x, y: nameField.frame.maxY, width: room.width, height: infoHeight)
    }

    /// Places the icon at the top, centred, and the name under it; the selection shapes hug both.
    private func placeContents() {
        let bounds = view.bounds
        guard bounds.width > 0 else { return }
        if showsName, !labelOnBottom {
            placeBeside()
            return
        }
        // The item view is flipped: y grows downwards.
        let icon = NSRect(x: ((bounds.width - iconSize) / 2).rounded(), y: showsName ? Self.topInset : ((bounds.height - iconSize) / 2).rounded(),
                          width: iconSize, height: iconSize)
        iconView.frame = icon
        // Finder's square behind a selected icon is 6.5 points larger all round (117 for a 104-point icon).
        iconBackdrop.frame = showsName ? icon.insetBy(dx: -6.5, dy: -6.5)
            : icon.insetBy(dx: -IconViewController.stripSquareMargin, dy: -IconViewController.stripSquareMargin)
        guard showsName else { return }
        // A cell of 150 points leaves the name 141 of text: where Finder's names break (measured: a line
        // of 140.4 points fits, one of 141.8 does not).
        let room = NSSize(width: bounds.width - 5, height: max(bounds.height - icon.maxY - Self.nameGap, 0))
        let wanted = nameField.cell?.cellSize(forBounds: NSRect(origin: .zero, size: room)) ?? room
        let text = NSSize(width: min(wanted.width.rounded(.up), room.width), height: min(wanted.height.rounded(.up), room.height))
        nameField.frame = NSRect(x: ((bounds.width - text.width) / 2).rounded(), y: icon.maxY + Self.nameGap, width: text.width, height: text.height)
        nameBackdrop.frame = nameField.frame.insetBy(dx: -3, dy: -1)
        // The item info line, under the name.
        if info != nil {
            infoField.frame = NSRect(x: 2, y: nameField.frame.maxY + 1, width: bounds.width - 4, height: Self.infoHeight(textSize: textSize))
        }
    }
}

/// The view of one icon item: flipped, so its contents are placed from the top down.
private final class IconItemView: NSView {
    var onLayout: (() -> Void)?
    var onAppearanceChange: (() -> Void)?
    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }

    override func layout() {
        super.layout()
        onLayout?()
    }
}
