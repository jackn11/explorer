import AppKit
import ExplorerCore

/// The columns of the list view, in the order Finder's header menu lists them.
public nonisolated enum ListColumn: String, CaseIterable, Sendable {
    // The raw values are the identifiers Finder itself stores for these columns.
    case name
    case dateModified
    case dateCreated
    case dateLastOpened
    case dateAdded
    case size
    case kind
    case version
    case comments
    case tags = "label"
    // The three columns Finder offers in iCloud Drive (their identifiers are Explorer's own).
    case iCloudStatus
    case sharedBy
    case lastModifiedBy

    /// A column of dates.
    public var isDate: Bool {
        switch self {
        case .dateModified, .dateCreated, .dateLastOpened, .dateAdded: return true
        case .name, .size, .kind, .version, .comments, .tags, .iCloudStatus, .sharedBy, .lastModifiedBy: return false
        }
    }

    /// The columns that are no part of a listing: each is read item by item, off the main thread, for the
    /// rows that are drawn.
    public var isReadPerRow: Bool {
        switch self {
        case .version, .comments, .sharedBy, .lastModifiedBy: return true
        default: return false
        }
    }

    /// The columns Finder offers only in iCloud Drive.
    public var isForCloudFolders: Bool { self == .iCloudStatus || self == .sharedBy || self == .lastModifiedBy }

    /// False for the columns the list cannot be put in the order of: the ones read per row, and iCloud
    /// Status, for which Finder's Sort By has no key.
    public var isSortable: Bool { !isReadPerRow && self != .iCloudStatus }

    public var title: String {
        switch self {
        case .name: return "Name"
        case .dateModified: return "Date Modified"
        case .dateCreated: return "Date Created"
        case .dateLastOpened: return "Date Last Opened"
        case .dateAdded: return "Date Added"
        case .size: return "Size"
        case .kind: return "Kind"
        case .version: return "Version"
        case .comments: return "Comments"
        case .tags: return "Tags"
        case .iCloudStatus: return "iCloud Status"
        case .sharedBy: return "Shared By"
        case .lastModifiedBy: return "Last Modified By"
        }
    }

    /// What clicking the column's header sorts by.
    public var sortKey: SortKey {
        switch self {
        case .name: return .name
        case .dateModified: return .dateModified
        case .dateCreated: return .dateCreated
        case .dateLastOpened: return .dateLastOpened
        case .dateAdded: return .dateAdded
        case .size: return .size
        case .kind: return .kind
        case .tags: return .tags
        // (Not sortable: `isSortable`.)
        case .version, .comments, .iCloudStatus, .sharedBy, .lastModifiedBy: return .name
        }
    }

    /// The column whose header shows a sort key; nil for relevance, which no column stands for.
    public init?(sortKey: SortKey) {
        switch sortKey {
        case .name: self = .name
        case .dateModified: self = .dateModified
        case .dateCreated: self = .dateCreated
        case .dateLastOpened: self = .dateLastOpened
        case .dateAdded: self = .dateAdded
        case .size: self = .size
        case .kind: self = .kind
        case .tags: self = .tags
        case .relevance: return nil
        }
    }

    /// The width a column starts with: Finder's own defaults (Date Added, which Finder's saved settings
    /// do not list, gets the width of the other dates).
    public var defaultWidth: CGFloat {
        switch self {
        case .name: return 300
        case .dateModified, .dateCreated, .dateAdded: return 181
        case .dateLastOpened: return 200
        case .size: return 97
        // Finder's last column is 5 points wider than the width it saves (115 for Kind), measured.
        case .kind: return 120
        case .version: return 75
        case .comments: return 300
        case .tags: return 100
        case .iCloudStatus, .sharedBy, .lastModifiedBy: return 150
        }
    }

    /// Finder shows Name, Date Modified, Size and Kind until told otherwise.
    public var isShownByDefault: Bool {
        switch self {
        case .name, .dateModified, .size, .kind: return true
        case .dateCreated, .dateLastOpened, .dateAdded, .version, .comments, .tags, .iCloudStatus, .sharedBy, .lastModifiedBy: return false
        }
    }

    var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }
}

/// Which columns the list starts with, and where its own arrangement of them is kept. Folders have one set;
/// the places that are searches (Recents, Shared, a tag, a search) another, as in Finder, whose Recents
/// window lists Name, Kind and Date Last Opened (seen side by side, 2026-11-25).
nonisolated enum ListColumnSet: Equatable, Sendable {
    case folders
    case searches

    init(for location: Location) {
        self = location.isSearch ? .searches : .folders
    }

    /// The key in `services.store` under which the set's order, widths and hidden columns are kept.
    /// (The 2: widths saved before the columns were made to touch, as Finder's do, are not read.)
    var layoutKey: String {
        switch self {
        case .folders: return "ListViewColumns2"
        case .searches: return "ListViewColumnsSearches1"
        }
    }

    /// The columns shown until told otherwise, in their order.
    var shown: [ListColumn] {
        switch self {
        case .folders: return ListColumn.allCases.filter(\.isShownByDefault)
        case .searches: return [.name, .kind, .dateLastOpened]
        }
    }

    /// The width a column starts with in this set (measured in Finder's Recents window for the searches:
    /// Kind 115 points, Date Last Opened to the window's edge).
    func defaultWidth(of column: ListColumn) -> CGFloat {
        switch (self, column) {
        case (.searches, .kind): return 115
        case (.searches, .dateLastOpened): return 217
        default: return column.defaultWidth
        }
    }
}

/// One row of the list view: an item and, while its folder is open, the list of what is in it.
final class ListNode: NSObject {
    var item: FileItem
    weak var parent: ListNode?
    /// The folder's contents, while its triangle is open.
    var list: ItemList?
    /// One node per item of `list`, in the list's order.
    var children: [ListNode] = []
    /// True when the folder was opened with "everything inside": folders that appear in it are opened
    /// as well.
    var expandsDeeply = false
    /// For a row that shows an item a second time (under another of its tags, in a list grouped by tags):
    /// the item's own row.
    weak var standsFor: ListNode?

    init(item: FileItem, parent: ListNode?) {
        self.item = item
        self.parent = parent
    }
}

/// A heading row of a grouped list: one of Finder's groups ("Today", "Images") and the rows under it.
final class ListGroupNode: NSObject {
    let title: String
    /// The rows under the heading, in the list's order (the same nodes the folder shown has).
    var nodes: [ListNode] = []

    init(title: String) {
        self.title = title
    }
}

/// The view of a heading row.
final class ListGroupHeadingView: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("ListGroupHeading")
    let label = NSTextField(labelWithString: "")
    /// Where the heading starts, from the row's left edge: under the icons of the names.
    var inset: CGFloat = 8 { didSet { needsLayout = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier
        label.lineBreakMode = .byTruncatingTail
        label.textColor = .secondaryLabelColor
        addSubview(label)
        textField = label
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let height = label.intrinsicContentSize.height
        label.frame = NSRect(x: inset, y: ((bounds.height - height) / 2).rounded(), width: max(0, bounds.width - inset - 8), height: height)
    }
}

/// A cell of one of the text columns (dates, size, kind, tags).
final class ListTextCellView: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("ListTextCell")
    let label = NSTextField(labelWithString: "")
    /// The whole value. The label shows it, or Finder's cut of it when it is too long for the column
    /// (`FinderTruncation`: "TrueT…lection" for "TrueType® font collection").
    var text = "" {
        didSet {
            guard text != oldValue else { return }
            label.stringValue = text
            needsLayout = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier
        // Cut in the middle, as Finder cuts a value too long for its column ("TrueT…ction").
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        label.textColor = .secondaryLabelColor
        label.allowsExpansionToolTips = true
        addSubview(label)
        textField = label
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let height = (label.cell?.cellSize.height ?? 16).rounded(.up)
        // Finder's values start 8 points after the column's line and sit a point above the middle
        // (measured); a label in its cell would start at 10. A value at the right (sizes) ends a point
        // further right than a label in its cell would end it (measured pixel by pixel, 2026-11-26).
        let lead: CGFloat = label.alignment == .right ? 0 : 2
        let trail: CGFloat = label.alignment == .right ? 1 : 0
        label.frame = NSRect(x: -lead, y: ((bounds.height - height) / 2).rounded() + 1, width: bounds.width + lead + trail, height: height)
        let shown = FinderTruncation.middle(text, font: label.font ?? .systemFont(ofSize: 13), room: label.frame.width - 4)
        if label.stringValue != shown { label.stringValue = shown }
        label.toolTip = shown == text ? nil : text
        // VoiceOver reads the whole value, not the cut one shown.
        label.setAccessibilityValue(text)
    }
}

/// The list's header. Its headings stand a point left of their columns: the short line AppKit draws at a
/// heading's right edge then falls where Finder's does (a point left of where it stood; measured pixel by
/// pixel, 2026-11-26). The titles and the arrow are placed a point further in to make up for it.
final class ListHeaderView: NSTableHeaderView {
    /// A column's border can lie on the window's own edge: the header's pointer for dragging it is set only
    /// short of the strip the window is resized from, which keeps its resize arrows.
    override func addCursorRect(_ rect: NSRect, cursor: NSCursor) {
        let own = clearOfTheWindowsEdges(rect)
        guard !own.isEmpty else { return }
        super.addCursorRect(own, cursor: cursor)
    }

    override func headerRect(ofColumn column: Int) -> NSRect {
        var rect = super.headerRect(ofColumn: column)
        guard !rect.isEmpty else { return rect }
        rect.origin.x -= 1
        return rect
    }
}

/// A heading of the list, drawn as Finder draws its headings (measured in a Finder window, 2026-11-25):
/// 11-point text starting 4 points into the column, grey; the heading of the column the list is sorted by
/// is bold and white with an arrow at its right end; the Name heading starts where the names do. (A header
/// cell by itself draws every title alike and 10 points in.) Only the title and the arrow are drawn here:
/// the ground and the short lines between headings stay the header's own. A cell that draws all of itself
/// loses the header's look under the toolbar (seen: rows showed sharp behind the toolbar), and a table
/// that is told its sort draws a line before the first heading too, which Finder does not have, so the
/// list keeps the table's own sort descriptors empty (see `sortDescriptorsDidChange`).
///
/// AppKit copies cells bit for bit (a header cell is copied while the header is drawn), and a copy made
/// that way does not own what a Swift property refers to: a closure or a string kept here was released
/// once too often and brought the app down. So this class keeps plain numbers and switches only, and reads
/// everything else from the header it is drawn in.
final class ListHeaderCell: NSTableHeaderCell {
    /// (The headings' frames stand a point left of their columns, see `ListHeaderView`: these are a point
    /// more, so that the titles and the arrow keep Finder's places.)
    static let titleInset: CGFloat = 5
    /// The arrow is 7 points wide and 5 high and ends 8 points before the column does.
    static let arrowSize = NSSize(width: 7, height: 5)
    static let arrowTrailing: CGFloat = 7

    /// nil unless the list is sorted by this column; then whether the order is ascending.
    var sortedAscending: Bool?
    /// Where the title starts, in the header's own coordinates; less than nothing for `titleInset` into
    /// the column. The list sets it for the Name heading.
    var titleStart: CGFloat = -1

    var titleFont: NSFont { .systemFont(ofSize: 11, weight: sortedAscending == nil ? .regular : .bold) }
    /// Finder's grey headings are the system's secondary label colour, which the header draws vibrant (their
    /// brightest pixels 160; the header's text colour made half transparent drew 201, measured pixel by
    /// pixel 2026-11-26); the heading the list is sorted by is the header's text colour.
    var titleColor: NSColor { sortedAscending == nil ? NSColor.secondaryLabelColor : .headerTextColor }

    /// Where the title and the arrow go in a cell: the title's rectangle (nil when there is no room) and
    /// the arrow's (nil when the list is not sorted by this column).
    func layout(in cellFrame: NSRect) -> (title: NSRect?, arrow: NSRect?) {
        let usual = cellFrame.minX + Self.titleInset
        let start = max(titleStart, usual)
        var end = cellFrame.maxX - Self.titleInset
        var arrow: NSRect?
        if sortedAscending != nil {
            let box = NSRect(x: cellFrame.maxX - Self.arrowTrailing - Self.arrowSize.width, y: cellFrame.midY - 3,
                             width: Self.arrowSize.width, height: Self.arrowSize.height)
            arrow = box
            end = box.minX - 4
        }
        let height = NSAttributedString(string: "X", attributes: [.font: titleFont]).size().height
        guard end > start else { return (nil, arrow) }
        return (NSRect(x: start, y: cellFrame.midY - height / 2, width: end - start, height: height), arrow)
    }

    /// True when `frame` is one of the strips beside the columns (left of the first, right of the last),
    /// not a column's own heading.
    static func isBesideTheColumns(_ frame: NSRect, in controlView: NSView) -> Bool {
        guard let header = controlView as? NSTableHeaderView else { return false }
        return header.column(at: NSPoint(x: frame.midX, y: header.bounds.midY)) < 0
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        // A table's header fills the strips beside its columns (ten points at each side of an inset table)
        // by drawing copies of a heading's cell there, with an empty title. A copy keeps this cell's
        // switches, so the copy of the heading the list is sorted by drew the arrow again, in its strip:
        // sorted by its last column the list showed two arrows, ten points apart (Date Last Opened in
        // Recents; seen in a picture of the real list, and in a trace of these calls, 2026-11-25), and
        // sorted by its first one a sliver of an arrow at the header's left edge. Nothing of a heading
        // belongs in those strips.
        if stringValue.isEmpty || Self.isBesideTheColumns(cellFrame, in: controlView) { return }
        let places = layout(in: cellFrame)
        if let arrow = places.arrow, let ascending = sortedAscending {
            // Up for ascending, as Finder's. The header is flipped: its y grows downwards.
            let pointsUp = ascending == controlView.isFlipped
            let low = pointsUp ? arrow.maxY - 0.75 : arrow.minY + 0.75
            let high = pointsUp ? arrow.minY + 0.75 : arrow.maxY - 0.75
            let path = NSBezierPath()
            path.move(to: NSPoint(x: arrow.minX + 0.75, y: low))
            path.line(to: NSPoint(x: arrow.midX, y: high))
            path.line(to: NSPoint(x: arrow.maxX - 0.75, y: low))
            path.lineWidth = 1.5
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            NSColor.headerTextColor.setStroke()
            path.stroke()
        }
        guard let rect = places.title else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let title = NSAttributedString(string: stringValue, attributes: [.font: titleFont, .foregroundColor: titleColor, .paragraphStyle: style])
        // Finder draws its headings without font smoothing: lighter strokes (its grey headings' brightest
        // pixels are 161, smoothed ones 197; measured pixel by pixel, 2026-11-26).
        let context = NSGraphicsContext.current?.cgContext
        context?.saveGState()
        context?.setShouldSmoothFonts(false)
        title.draw(in: rect)
        context?.restoreGState()
    }

    /// The arrow is drawn with the title, in `drawInterior`.
    override func drawSortIndicator(withFrame cellFrame: NSRect, in controlView: NSView, ascending: Bool, priority: Int) {}
}

/// List view: Finder's list, an outline with a column per attribute and a triangle on every folder.
///
/// Each open folder has an `ItemList` of its own, started when its triangle opens and stopped when it
/// closes or the view goes away. The sort and the hidden-files switch apply to every open folder. The place
/// shown never changes from inside this view (it follows its folder when that is renamed or moved).
public final class ListViewController: NSViewController, BrowserContentView, NSOutlineViewDataSource,
    NSOutlineViewDelegate, FileViewKeyResponder {
    public weak var delegate: (any BrowserContentDelegate)?
    public var viewController: NSViewController { self }
    public private(set) var location: Location = .computer

    /// Applies to the folder shown and to every folder that is open in it. The header shows it.
    public var sort: SortRule {
        didSet {
            guard sort != oldValue else { return }
            rootList?.sort = sort
            forEachOpenNode { $0.list?.sort = sort }
            showSortInHeader()
        }
    }

    /// What the rows are grouped by: Finder's View > Use Groups and Group By. Under headings the folder
    /// shown is listed group by group and folders have no triangles, as in Finder's grouped list.
    public var group: GroupKey = .none {
        didSet {
            guard group != oldValue, isViewLoaded else { return }
            regroup()
        }
    }

    /// The heading rows, while the rows are under headings.
    private(set) var groupNodes: [ListGroupNode] = []
    /// True when the grouping in use makes headings (grouping by name makes none).
    private var showsHeadings: Bool { Grouping(key: group).makesHeadings }
    /// The outline's own step per level, put back when the headings go (under headings the rows are a
    /// level down and must not be indented for it).
    private var plainIndentation: CGFloat?

    /// Applies to the folder shown and to every folder that is open in it.
    public var showsHidden: Bool {
        didSet {
            guard showsHidden != oldValue else { return }
            rootList?.showsHidden = showsHidden
            forEachOpenNode { $0.list?.showsHidden = showsHidden }
        }
    }

    /// Which items can be selected, where not every item can (the folder dialog's files): the others are
    /// drawn dimmed and passed by. Nil: every item.
    public var canSelectItem: ((FileItem) -> Bool)? {
        didSet { if isViewLoaded { outline.reloadData() } }
    }

    /// The key in `services.store` under which the columns' order, widths and visibility are kept for
    /// folders (the places that are searches have a set of their own: `ListColumnSet`).
    static let layoutKey = ListColumnSet.folders.layoutKey
    /// The set of columns in use: the one of the place shown.
    private(set) var columnSet = ListColumnSet.folders
    /// The space between two columns' cells. Finder's saved width of a column is the distance from its
    /// start to the next column's, with the text 6 points in from each end (measured in a Finder window),
    /// so a column here is that width less this space.
    static let columnSpacing: CGFloat = 12

    private let services: AppServices
    let outline = FileOutlineView()
    let scrollView = NSScrollView()
    /// The line shown in place of rows when the place could not be listed.
    let message = FileViewMessages.makeLabel()
    private let keys = FileViewKeyHandler()
    private var metrics: FileRowMetrics
    private var formatter: FileValueFormatter
    /// The form each date column's dates are written in (see `dateStyle(of:)`).
    private var dateStyles: [ListColumn: FileValueFormatter.DateStyle] = [:]
    /// Where a top-level name cell starts (see `nameTitleStart`).
    private var nameCellStart: CGFloat = 25
    /// The width the Name column was last fitted to (see `fitNameColumn`).
    private var fittedWidth: CGFloat = -1
    private var rootList: ItemList?
    private var rootNodes: [ListNode] = []
    /// Items the window asked to have selected and that have not all been listed yet.
    private var wanted: [URL] = []
    /// True while code changes the selection, the sort descriptors or the columns: what the outline
    /// reports meanwhile is not the user's doing.
    private var isBusy = false
    private var reportedSummary: ContentSummary?
    private var isClosed = false
    /// The cell whose name is being edited, if any.
    private weak var renamingCell: FileNameCellView?

    /// A list view for a window. The sort starts by name, with folders first if the settings say so, and
    /// hidden files show as the settings say; the window changes both through `sort` and `showsHidden`.
    public init(services: AppServices) {
        self.services = services
        let settings = services.settings.current
        sort = SortRule(key: .name, foldersFirst: settings.keepsFoldersOnTop)
        showsHidden = settings.showsHiddenFiles
        metrics = FileRowMetrics(textSize: settings.listTextSize, kind: .list)
        formatter = FileValueFormatter(usesRelativeDates: settings.usesRelativeDates)
        shownThumbnails = settings.listShowsThumbnails
        super.init(nibName: nil, bundle: nil)
        services.settings.observe(self) { [weak self] _ in self?.takeSettings() }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }

    public override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))

        for column in ListColumn.allCases {
            let tableColumn = NSTableColumn(identifier: column.identifier)
            tableColumn.title = column.title
            tableColumn.width = column.defaultWidth - Self.columnSpacing
            tableColumn.minWidth = column == .name ? 120 : 50
            tableColumn.isHidden = !column.isShownByDefault
            // A click on the header sorts by the column, starting in the direction Finder starts in.
            if column.isSortable {
                tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: column.sortKey.startsAscending)
            }
            tableColumn.headerCell = ListHeaderCell(textCell: column.title)
            outline.addTableColumn(tableColumn)
        }
        outline.outlineTableColumn = outline.tableColumn(withIdentifier: ListColumn.name.identifier)
        restoreLayout()

        FileTables.configure(outline, metrics: metrics)
        if let header = outline.headerView, !(header is ListHeaderView) {
            outline.headerView = ListHeaderView(frame: header.frame)
        }
        outline.intercellSpacing = NSSize(width: Self.columnSpacing, height: 0)
        outline.usesAlternatingRowBackgroundColors = true
        // As in Finder, the Name column takes up the width the other columns leave (measured in a Finder
        // window: 342 points in a window 920 wide, with 300 saved).
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.allowsColumnReordering = true
        outline.allowsColumnResizing = true
        outline.autoresizesOutlineColumn = false
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked(_:))
        outline.keys = keys
        keys.view = outline
        // A drag that rests on a folder's row opens the folder in place, its rows under its own. Dropped in the
        // window, the folder stays open; cancelled or dropped somewhere else, it is closed again (the window is
        // told how, and when: `SpringBack`).
        outline.spring.target = { [weak self] point in
            guard let self else { return nil }
            let row = self.outline.row(at: point)
            guard row >= 0, let node = self.outline.item(atRow: row) as? ListNode, node.item.isFolder, !node.item.isPackage,
                  !self.outline.isItemExpanded(node) else { return nil }
            return node.item.url.path
        }
        outline.spring.open = { [weak self] folder in
            guard let self, let path = folder as? String else { return }
            for row in 0..<self.outline.numberOfRows {
                if let node = self.outline.item(atRow: row) as? ListNode, node.item.url.path == path {
                    self.outline.expandItem(node)
                    self.delegate?.content(self, dragSprangOpenInPlace: { [weak self, weak node] in
                        guard let self, let node, self.outline.row(forItem: node) >= 0, self.outline.isItemExpanded(node) else { return }
                        self.outline.collapseItem(node)
                    })
                    return
                }
            }
        }
        outline.onDragEnded = { [weak self] in
            guard let self else { return }
            self.delegate?.content(self, dragEndedWithDrop: false)
        }
        keys.responder = self
        keys.returnOpens = { [weak self] in self?.services.settings.current.returnOpens ?? true }
        outline.contextMenu = { [weak self] row in self?.menu(forRow: row) }
        outline.renameOnClick = { [weak self] in self?.beginRename(with: nil) }
        outline.setAccessibilityLabel("Files")

        scrollView.documentView = outline
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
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
        applyGroupIndentation()
        // Now that the view is there (the sort is shown only in a loaded view): the heading of the sort
        // column gets its look. (Called before `view` was set, this did nothing, and no heading showed the
        // sort.)
        showSortInHeader()
    }

    // MARK: BrowserContentView

    public func show(_ location: Location, selecting urls: [URL]) {
        guard !isClosed else { return }
        loadViewIfNeeded()
        closeEverything()
        self.location = location
        // The place's columns: its own, or the arrangement of its set.
        let set = ListColumnSet(for: location)
        let setChanged = set != columnSet
        columnSet = set
        if setChanged || (storedLayout() as NSArray?) != appliedLayout { applyColumnSet() }
        wanted = urls
        rootNodes = []
        groupNodes = []
        extraTexts = [:]
        whileBusy { outline.reloadData() }
        // And the options its list has of its own, or the general ones (with no rows left to make again).
        settingsChanged(services.settings.inForce(at: location, in: .list))
        FileViewMessages.show(.loading, in: message)
        let list = services.sources.list(for: location, sort: sort, showsHidden: showsHidden)
        list.showsLastOpened = showsLastOpenedColumn
        rootList = list
        list.onChange = { [weak self, weak list] change in
            guard let self, let list, list === self.rootList else { return }
            self.listChanged(change, in: nil, list: list)
        }
        list.onRelocated = { [weak self, weak list] url in
            guard let self, let list, list === self.rootList else { return }
            self.relocated(to: url)
        }
        list.start()
        reportSummaryIfChanged(always: true)
    }

    public var selectedItems: [FileItem] {
        guard !standIns.isEmpty else { return outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? ListNode)?.item } }
        // Each item once: by tags, an item with several tags has a row under each of them.
        var seen: Set<ObjectIdentifier> = []
        return outline.selectedRowIndexes.compactMap { row -> FileItem? in
            guard let node = outline.item(atRow: row) as? ListNode else { return nil }
            return seen.insert(ObjectIdentifier(node.standsFor ?? node)).inserted ? node.item : nil
        }
    }

    public func select(_ urls: [URL]) {
        wanted = urls
        if urls.isEmpty {
            guard !outline.selectedRowIndexes.isEmpty else { return }
            whileBusy { outline.deselectAll(nil) }
            selectionChanged()
        } else if selectWanted() {
            selectionChanged()
        }
    }

    /// The folder shown: how many items it lists (not counting what is inside open folders), how many
    /// rows are selected, and whether it is still being read.
    public var summary: ContentSummary {
        let state: ContentSummary.State
        switch rootList?.state ?? .loading {
        case .loading: state = .loading
        case .loaded: state = .loaded
        case .failed(let failure): state = .failed(failure)
        }
        return ContentSummary(state: state, itemCount: rootNodes.count, selectedCount: standIns.isEmpty ? outline.numberOfSelectedRows : selectedItems.count)
    }

    public func focus() {
        view.window?.makeFirstResponder(outline)
    }

    public func screenFrame(for url: URL) -> NSRect? {
        guard let window = view.window, let node = node(for: url) else { return nil }
        let row = outline.row(forItem: node)
        guard row >= 0 else { return nil }
        let visible = outline.rect(ofRow: row).intersection(outline.visibleRect)
        guard !visible.isEmpty else { return nil }
        // Quick Look grows out of the icon when the row is drawn, else out of the row.
        // (A view that does not clip reports the visible part of its nearest clipping ancestor, here the
        // whole row: only the part inside the icon's own bounds is the icon.)
        if let icon = nameCell(atRow: row)?.iconView {
            let shown = icon.bounds.intersection(icon.visibleRect)
            if !shown.isEmpty { return window.convertToScreen(icon.convert(shown, to: nil)) }
        }
        return window.convertToScreen(outline.convert(visible, to: nil))
    }

    public func displayedIcon(for url: URL) -> NSImage? {
        guard let node = node(for: url) else { return nil }
        return nameCell(atRow: outline.row(forItem: node))?.iconView.image
    }

    public func handleKey(_ event: NSEvent) -> Bool {
        guard FileViewKeyHandler.isViewKey(event) else { return false }
        outline.keyDown(with: event)
        return true
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        closeEverything()
    }

    // MARK: Nodes

    private func children(of parent: ListNode?) -> [ListNode] {
        parent?.children ?? rootNodes
    }

    private func setChildren(_ nodes: [ListNode], of parent: ListNode?) {
        if let parent { parent.children = nodes } else { rootNodes = nodes }
    }

    /// Calls `body` for every node whose folder is open, at any depth.
    private func forEachOpenNode(_ body: (ListNode) -> Void) {
        func visit(_ nodes: [ListNode]) {
            for node in nodes where node.list != nil {
                body(node)
                visit(node.children)
            }
        }
        visit(rootNodes)
    }

    /// The node showing `url`: in the folder shown, or in a folder that is open.
    private func node(for url: URL) -> ListNode? {
        if let row = rootList?.index(of: url), rootNodes.indices.contains(row) { return rootNodes[row] }
        var found: ListNode?
        forEachOpenNode { node in
            guard found == nil, let row = node.list?.index(of: url), node.children.indices.contains(row) else { return }
            found = node.children[row]
        }
        return found
    }

    private func nameCell(atRow row: Int) -> FileNameCellView? {
        let column = outline.column(withIdentifier: ListColumn.name.identifier)
        guard row >= 0, row < outline.numberOfRows, column >= 0 else { return nil }
        return outline.view(atColumn: column, row: row, makeIfNecessary: false) as? FileNameCellView
    }

    /// True when the outline shows `parent`'s children as rows: the folder shown always, an open folder
    /// once its triangle has finished opening.
    private func showsChildren(of parent: ListNode?) -> Bool {
        guard let parent else { return true }
        return outline.isItemExpanded(parent) && outline.row(forItem: parent) >= 0
    }

    /// Stops listing a folder and everything open inside it, and forgets its rows.
    private func closeFolder(_ node: ListNode) {
        node.list?.stop()
        node.list = nil
        node.expandsDeeply = false
        for child in node.children { closeFolder(child) }
        node.children = []
    }

    private func closeEverything() {
        rootList?.stop()
        rootList = nil
        for node in rootNodes { closeFolder(node) }
    }

    /// Opens a folder's list. Its rows arrive through `listChanged`.
    private func openFolder(_ node: ListNode) {
        guard node.list == nil, !isClosed else { return }
        let list = services.sources.list(for: .folder(node.item.url), sort: sort, showsHidden: showsHidden)
        list.showsLastOpened = showsLastOpenedColumn
        node.list = list
        list.onChange = { [weak self, weak node, weak list] change in
            guard let self, let node, let list, node.list === list else { return }
            self.listChanged(change, in: node, list: list)
        }
        list.start()
    }

    // MARK: Following the lists

    private func listChanged(_ change: ItemList.Change, in parent: ListNode?, list: ItemList) {
        guard let update = LiveUpdate(change) else {
            if parent == nil { rootStateChanged() }
            return
        }
        let items = list.items
        let old = children(of: parent)
        var nodes: [ListNode]
        var removedNodes: [ListNode] = []
        var insertedNodes: [ListNode] = []

        if update.isExact {
            removedNodes = update.removed.compactMap { old.indices.contains($0) ? old[$0] : nil }
            if update.appliesAsRows {
                nodes = old
                for index in update.removed.reversed() where nodes.indices.contains(index) { nodes.remove(at: index) }
                for index in update.inserted where index <= nodes.count && items.indices.contains(index) {
                    let node = ListNode(item: items[index], parent: parent)
                    nodes.insert(node, at: index)
                    insertedNodes.append(node)
                }
            } else {
                // Many rows at once: one pass that takes the rows that stay in their order and makes
                // the new ones where the list has them.
                nodes = []
                nodes.reserveCapacity(items.count)
                var staying = old.indices.makeIterator()
                for index in items.indices {
                    if update.inserted.contains(index) {
                        let node = ListNode(item: items[index], parent: parent)
                        nodes.append(node)
                        insertedNodes.append(node)
                        continue
                    }
                    while let next = staying.next() {
                        if update.removed.contains(next) { continue }
                        nodes.append(old[next])
                        break
                    }
                }
            }
            for index in update.updated where nodes.indices.contains(index) && items.indices.contains(index) {
                nodes[index].item = items[index]
                forgetExtras(of: items[index].url)
            }
        } else {
            // Everything may be somewhere else. Nodes that carry something (an open folder, a selected
            // or the first visible row) are found again by URL, or by file identity when the URL is
            // gone; every other row gets a new node.
            var keep = old.filter { $0.list != nil }
            if showsChildren(of: parent) {
                keep += outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? ListNode }.filter { $0.parent === parent }
                if let anchor = TableScrollAnchor(of: outline), let node = outline.item(atRow: anchor.row) as? ListNode, node.parent === parent {
                    keep.append(node)
                }
            }
            var placed: [Int: ListNode] = [:]
            let places = ItemLookup.rows(of: keep.map { ItemRef($0.item) }, in: list).places
            for (node, place) in zip(keep, places) {
                if let place, placed[place] == nil { placed[place] = node }
            }
            nodes = items.indices.map { index in
                if let node = placed[index] {
                    node.item = items[index]
                    return node
                }
                return ListNode(item: items[index], parent: parent)
            }
            let kept = Set(placed.values.map { ObjectIdentifier($0) })
            removedNodes = old.filter { !kept.contains(ObjectIdentifier($0)) }
        }
        setChildren(nodes, of: parent)
        for node in removedNodes { closeFolder(node) }

        if showsChildren(of: parent) {
            present(update, in: parent, removedNodes: removedNodes, insertedNodes: insertedNodes)
        }
        if let parent, parent.expandsDeeply { expandFoldersDeeply(in: parent) }
        if parent == nil {
            if selectWanted() { selectionChanged() }
            reportSummaryIfChanged()
        }
    }

    /// Brings the outline's rows in line with the nodes after a change.
    private func present(_ update: LiveUpdate, in parent: ListNode?, removedNodes: [ListNode], insertedNodes: [ListNode]) {
        let selectedBefore = outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? ListNode }
        let anchor = TableScrollAnchor(of: outline)
        let anchorNode = anchor.flatMap { outline.item(atRow: $0.row) as? ListNode }
        let nodes = children(of: parent)

        whileBusy {
            if parent == nil, showsHeadings || !groupNodes.isEmpty {
                // Under headings: which rows are under which heading is worked out anew. When that is
                // as it was (only what some rows say changed), just those rows are drawn again; otherwise
                // every row is made anew, the headings open as always.
                if rebuildGroups() || !update.appliesAsRows {
                    renamingCell?.cancelRename()
                    outline.reloadData()
                    for group in groupNodes { outline.expandItem(group) }
                } else {
                    var rows = IndexSet()
                    for index in update.updated where nodes.indices.contains(index) {
                        let row = outline.row(forItem: nodes[index])
                        if row >= 0 { rows.insert(row) }
                        // The item's rows under its other tags say the same.
                        for standIn in standIns.values where standIn.standsFor === nodes[index] {
                            let other = outline.row(forItem: standIn)
                            if other >= 0 { rows.insert(other) }
                        }
                    }
                    if let cell = renamingCell, cell.isRenaming {
                        let editing = outline.row(for: cell)
                        if editing >= 0 { rows.remove(editing) }
                    }
                    if !rows.isEmpty {
                        outline.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integersIn: 0..<outline.numberOfColumns))
                    }
                }
            } else if update.appliesAsRows {
                outline.beginUpdates()
                if !update.removed.isEmpty { outline.removeItems(at: update.removed, inParent: parent, withAnimation: []) }
                if !update.inserted.isEmpty { outline.insertItems(at: update.inserted, inParent: parent, withAnimation: []) }
                outline.endUpdates()
                var rows = IndexSet()
                for index in update.updated where nodes.indices.contains(index) {
                    let row = outline.row(forItem: nodes[index])
                    if row >= 0 { rows.insert(row) }
                }
                // The row whose name is being edited keeps its cell (a reload would take the editor away).
                if let cell = renamingCell, cell.isRenaming {
                    let editing = outline.row(for: cell)
                    if editing >= 0 { rows.remove(editing) }
                }
                if !rows.isEmpty {
                    outline.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integersIn: 0..<outline.numberOfColumns))
                }
            } else {
                // Every row is made anew: a name being edited is given up first.
                renamingCell?.cancelRename()
                if let parent {
                    outline.reloadItem(parent, reloadChildren: true)
                } else {
                    outline.reloadData()
                }
            }
            // Selected rows stay selected. One that went and came back under another name in the same
            // change (the same file, renamed) is selected again.
            var rows = IndexSet()
            for node in selectedBefore {
                var row = outline.row(forItem: node)
                if row < 0, let identity = node.item.identity,
                   let renamed = insertedNodes.first(where: { $0.item.identity == identity }) {
                    row = outline.row(forItem: renamed)
                }
                if row >= 0 { rows.insert(row) }
            }
            if rows != outline.selectedRowIndexes {
                outline.selectRowIndexes(rows, byExtendingSelection: false)
            }
            if let anchor {
                outline.tile()
                let row = anchorNode.map { outline.row(forItem: $0) } ?? -1
                anchor.restore(in: outline, row: row >= 0 ? row : min(anchor.row, outline.numberOfRows - 1))
            }
        }
        let selectedAfter = outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? ListNode }
        if selectedAfter != selectedBefore { selectionChanged() }
        selectAwaited()
    }

    // MARK: Groups

    private func makeGrouping() -> Grouping {
        Grouping(key: group, tagOrder: services.tagColors.tagNames, applicationName: services.applicationName, volumePlace: services.volumePlace)
    }

    /// The rows that show an item a second time: by tags, an item with several tags stands under each of
    /// them, as in Finder. Its own node is the row under the first; under each further heading it has a
    /// node of its own, kept here by item and heading so that the row stays the same row while the list
    /// changes around it.
    private var standIns: [StandInKey: ListNode] = [:]

    private struct StandInKey: Hashable {
        let node: ObjectIdentifier
        let heading: String
    }

    /// Works out anew which rows are under which heading. Returns whether that changed.
    private func rebuildGroups() -> Bool {
        var placed: [(title: String, nodes: [ListNode])] = []
        var wanted: [StandInKey: ListNode] = [:]
        if showsHeadings {
            let nodes = rootNodes
            var used: Set<ObjectIdentifier> = []
            placed = makeGrouping().rows(of: nodes.map(\.item)).map { entry in
                (entry.title, entry.rows.map { index -> ListNode in
                    let node = nodes[index]
                    if used.insert(ObjectIdentifier(node)).inserted { return node }
                    let key = StandInKey(node: ObjectIdentifier(node), heading: entry.title)
                    let standIn = standIns[key] ?? ListNode(item: node.item, parent: nil)
                    standIn.item = node.item
                    standIn.standsFor = node
                    wanted[key] = standIn
                    return standIn
                })
            }
        }
        standIns = wanted
        let same = placed.count == groupNodes.count && zip(placed, groupNodes).allSatisfy { new, old in
            new.title == old.title && new.nodes.elementsEqual(old.nodes, by: ===)
        }
        guard !same else { return false }
        var known = Dictionary(groupNodes.map { ($0.title, $0) }, uniquingKeysWith: { first, _ in first })
        groupNodes = placed.map { entry in
            let node = known.removeValue(forKey: entry.title) ?? ListGroupNode(title: entry.title)
            node.nodes = entry.nodes
            return node
        }
        return true
    }

    /// The grouping changed: the headings appear, change or go, with the same rows selected.
    /// Under headings the rows are a level down and must not be indented for it; without headings the
    /// outline's own step is back. (Also when the view is made with grouping already chosen: set only when
    /// the grouping changed, a grouped view that was switched to, or came back with its window, showed its
    /// rows a step in.)
    private func applyGroupIndentation() {
        if showsHeadings {
            if plainIndentation == nil { plainIndentation = outline.indentationPerLevel }
            outline.indentationPerLevel = 0
        } else if let plain = plainIndentation {
            outline.indentationPerLevel = plain
            plainIndentation = nil
        }
    }

    private func regroup() {
        let selectedBefore = outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? ListNode }
        if showsHeadings {
            // No triangles under headings: every open folder closes.
            for node in rootNodes where node.list != nil { closeFolder(node) }
        }
        whileBusy {
            renamingCell?.cancelRename()
            _ = rebuildGroups()
            applyGroupIndentation()
            outline.reloadData()
            for group in groupNodes { outline.expandItem(group) }
            var rows = IndexSet()
            for node in selectedBefore {
                let row = outline.row(forItem: node)
                if row >= 0 { rows.insert(row) }
            }
            outline.selectRowIndexes(rows, byExtendingSelection: false)
            if let first = rows.first { outline.scrollRowToVisible(first) }
        }
        placeNameHeading()
        let selectedAfter = outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? ListNode }
        if selectedAfter != selectedBefore { selectionChanged() }
    }

    private func rootStateChanged() {
        guard let rootList else { return }
        FileViewMessages.show(rootList.state, in: message)
        if rootList.state != .loading {
            // The last try for what the window wanted selected, now that every item is here.
            if selectWanted() { selectionChanged() }
            wanted = []
        }
        reportSummaryIfChanged()
    }

    private func relocated(to url: URL) {
        guard Location.folder(url) != location else { return }
        location = .folder(url)
        delegate?.content(self, didMoveTo: location, because: .relocated)
    }

    // MARK: Selection

    /// Selects the wanted items that are listed by now (see `ColumnPane.selectWanted`).
    private func selectWanted() -> Bool {
        guard !wanted.isEmpty, let rootList else { return false }
        let isComplete = rootList.state != .loading
        let found = ItemLookup.rows(for: wanted, in: rootList, folder: location.folderURL, thorough: isComplete)
        if isComplete { wanted = [] }
        var rows = IndexSet()
        for index in found.rows where rootNodes.indices.contains(index) {
            let row = outline.row(forItem: rootNodes[index])
            if row >= 0 { rows.insert(row) }
        }
        guard rows != outline.selectedRowIndexes, isComplete || !rows.isEmpty else { return false }
        whileBusy { outline.selectRowIndexes(rows, byExtendingSelection: false) }
        if let first = rows.first { outline.scrollRowToVisible(first) }
        return true
    }

    private func selectionChanged() {
        delegate?.contentSelectionDidChange(self)
        reportSummaryIfChanged()
    }

    private func reportSummaryIfChanged(always: Bool = false) {
        let now = summary
        guard always || now != reportedSummary else { return }
        reportedSummary = now
        delegate?.contentSummaryDidChange(self)
    }

    private func whileBusy(_ body: () -> Void) {
        let wasBusy = isBusy
        isBusy = true
        body()
        isBusy = wasBusy
    }

    public func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isBusy else { return }
        wanted = []
        selectionChanged()
    }

    // MARK: Outline data

    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let group = item as? ListGroupNode { return group.nodes.count }
        if item == nil, !groupNodes.isEmpty { return groupNodes.count }
        return children(of: item as? ListNode).count
    }

    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let group = item as? ListGroupNode { return group.nodes[index] }
        if item == nil, !groupNodes.isEmpty { return groupNodes[index] }
        return children(of: item as? ListNode)[index]
    }

    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        if item is ListGroupNode { return true }
        // Under headings a folder has no triangle, as in Finder's grouped list.
        guard groupNodes.isEmpty else { return false }
        return (item as? ListNode)?.item.isFolder ?? false
    }

    // Headings: rows across the whole width, never selected, never closed, without a triangle.
    public func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        item is ListGroupNode
    }

    public func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        if item is ListGroupNode { return false }
        guard let canSelectItem, let node = item as? ListNode else { return true }
        return canSelectItem(node.item)
    }

    /// Every change of the selection the user makes (Shift-click, Select All) leaves out the rows nobody can
    /// select; one that would select only such rows (a click on one) changes nothing.
    public func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        guard !groupNodes.isEmpty || canSelectItem != nil else { return proposed }
        let allowed = proposed.filteredIndexSet { row in
            outlineView.item(atRow: row).map { self.outlineView(outlineView, shouldSelectItem: $0) } ?? false
        }
        return allowed.isEmpty && !proposed.isEmpty ? outlineView.selectedRowIndexes : allowed
    }

    public func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
        !(item is ListGroupNode)
    }

    public func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool {
        !(item is ListGroupNode)
    }

    public func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let group = item as? ListGroupNode {
            let heading = (outlineView.makeView(withIdentifier: ListGroupHeadingView.reuseIdentifier, owner: nil) as? ListGroupHeadingView)
                ?? ListGroupHeadingView(frame: .zero)
            heading.label.font = .systemFont(ofSize: metrics.font.pointSize, weight: .semibold)
            heading.label.stringValue = group.title
            heading.inset = nameCellStart + metrics.leadingPadding
            return heading
        }
        guard let node = item as? ListNode, let tableColumn, let column = ListColumn(rawValue: tableColumn.identifier.rawValue) else { return nil }
        if column == .name {
            let cell = (outlineView.makeView(withIdentifier: FileNameCellView.reuseIdentifier, owner: nil) as? FileNameCellView)
                ?? FileNameCellView(frame: .zero)
            cell.show(node.item, metrics: metrics, showsFolderArrow: false, showsThumbnail: shownThumbnails,
                      showsCloudMark: !location.isSearch, dimmed: !(canSelectItem?(node.item) ?? true),
                      icons: services.icons, tagColors: services.tagColors)
            return cell
        }
        let cell = (outlineView.makeView(withIdentifier: ListTextCellView.reuseIdentifier, owner: nil) as? ListTextCellView)
            ?? ListTextCellView(frame: .zero)
        // Dates and sizes with digits all as wide as each other, as Finder writes them (seen pixel by pixel in
        // its lists of /System/Library and of /System/Library/Fonts, 2026-11-26).
        cell.label.font = column.isDate || column == .size ? metrics.dateFont : metrics.font
        cell.label.alignment = column == .size ? .right : .left
        cell.text = text(for: column, of: node.item)
        cell.needsLayout = true
        return cell
    }

    /// What a text column shows for an item, as Finder writes it.
    func text(for column: ListColumn, of item: FileItem) -> String {
        switch column {
        case .name: return item.displayName
        case .dateModified: return formatter.date(item.modified, style: dateStyle(of: column))
        case .dateCreated: return formatter.date(item.created, style: dateStyle(of: column))
        case .dateLastOpened: return formatter.date(item.lastOpened, style: dateStyle(of: column))
        case .dateAdded: return formatter.date(item.added, style: dateStyle(of: column))
        case .size: return formatter.size(of: item)
        case .kind: return shownKind(formatter.kind(of: item))
        case .tags: return formatter.tags(of: item)
        case .iCloudStatus: return Self.cloudStatus(of: item)
        case .version, .comments, .sharedBy, .lastModifiedBy: return extraText(column, of: item)
        }
    }

    /// Finder's words for where an item in iCloud Drive stands (its `NE88` strings); "--" for an item that
    /// is not kept in iCloud.
    nonisolated static func cloudStatus(of item: FileItem) -> String {
        guard let cloud = item.cloud else { return "--" }
        if cloud.isUploading { return "Uploading" }
        if cloud.isDownloading { return "Downloading" }
        if !cloud.isUploaded { return "Waiting to Upload" }
        switch cloud.download {
        case .notDownloaded: return "In iCloud"
        case .downloaded: return "Waiting to Update"
        case .current: return "Downloaded"
        }
    }

    // MARK: Version and Comments

    /// Reads an item's version or its comment. The app asks Spotlight and the item itself (`InfoReader`);
    /// a test answers from memory.
    var readExtra: @Sendable (ListColumn, URL) -> String = { column, url in
        switch column {
        case .comments: return InfoReader.comment(of: url)
        case .sharedBy: return InfoReader.sharedBy(of: url)
        case .lastModifiedBy: return InfoReader.lastModifiedBy(of: url)
        default: return InfoReader.version(of: url) ?? ""
        }
    }
    /// What the Version and Comments columns say for each item, as far as it has been read. Neither is in
    /// a folder's listing: each is read for the rows that are drawn, off the main thread, and the cell
    /// says Finder's "--" until then and where there is nothing.
    private var extraTexts: [ListColumn: [URL: String]] = [:]
    private var extrasBeingRead: Set<String> = []

    private func extraText(_ column: ListColumn, of item: FileItem) -> String {
        if let known = extraTexts[column]?[item.url] { return known }
        let key = column.rawValue + "\n" + item.url.path
        guard !extrasBeingRead.contains(key) else { return "--" }
        extrasBeingRead.insert(key)
        let url = item.url
        let read = readExtra
        Task { [weak self] in
            let text = await BackgroundWork.run { read(column, url) }
            guard let self, !self.isClosed else { return }
            self.extrasBeingRead.remove(key)
            self.extraTexts[column, default: [:]][url] = text.isEmpty ? "--" : text
            // The cell is drawn again, if its row is still there.
            guard let node = self.node(for: url) else { return }
            let row = self.outline.row(forItem: node), index = self.outline.column(withIdentifier: column.identifier)
            if row >= 0, index >= 0 { self.outline.reloadData(forRowIndexes: [row], columnIndexes: [index]) }
        }
        return "--"
    }

    /// An item changed (its comment may have, in Get Info): what was read about it is read again.
    private func forgetExtras(of url: URL) {
        for column in ListColumn.allCases where column.isReadPerRow { extraTexts[column]?[url] = nil }
    }

    /// What the Kind column writes for each kind at the width it has now (see `shownKind`). Emptied when
    /// that width or the text size changes.
    private var kindTexts: [String: String] = [:]

    /// A kind as the Kind column writes it: the system's name for it when the column has the room, else
    /// the longest of Finder's shorter names for it that fits ("PDF document" becomes "PDF", "MPEG-4
    /// movie" becomes "Movie": `KindNames`), as Finder's own list does. Its Recents window, whose Kind
    /// column is narrow, read "PDF" where Explorer's read "PDF…ument" (seen 2026-11-25).
    func shownKind(_ kind: String) -> String {
        if let known = kindTexts[kind] { return known }
        guard isViewLoaded, let column = outline.tableColumn(withIdentifier: ListColumn.kind.identifier) else { return kind }
        // (Kinds are written in the list's own font; only dates and sizes have digits all as wide.)
        let font = metrics.font
        // A label keeps 2 points free at each side of its text.
        let room = column.width - 4
        let shown = KindNames.fitting(kind) { ($0 as NSString).size(withAttributes: [.font: font]).width.rounded(.up) <= room }
        kindTexts[kind] = shown
        return shown
    }

    /// The Kind column got another width (or other columns): where a kind is now written another way,
    /// the rows in view are written again.
    private func kindTextsMayHaveChanged() {
        let before = kindTexts
        kindTexts = [:]
        guard isViewLoaded, !isClosed, !before.isEmpty else { return }
        guard before.contains(where: { shownKind($0.key) != $0.value }) else { return }
        let index = outline.column(withIdentifier: ListColumn.kind.identifier)
        let rows = outline.rows(in: outline.visibleRect)
        guard index >= 0, rows.length > 0 else { return }
        outline.reloadData(forRowIndexes: IndexSet(integersIn: rows.location..<(rows.location + rows.length)), columnIndexes: IndexSet(integer: index))
    }

    /// Where the Name heading's title starts: 2 points after the names' own text, as in Finder (the icon
    /// and its gap after the start of a top-level name cell, then the 2 points a label keeps free).
    func nameTitleStart() -> CGFloat? {
        guard isViewLoaded else { return nil }
        let column = outline.column(withIdentifier: ListColumn.name.identifier)
        guard column >= 0 else { return nil }
        // The first row is always a top-level one. Without rows: where such a cell was last seen to start
        // (25 points in on macOS 27.0).
        // (Under headings the first row is a heading, which spans the columns: the row after it.)
        let first = groupNodes.isEmpty ? 0 : 1
        if outline.numberOfRows > first { nameCellStart = outline.frameOfCell(atColumn: column, row: first).minX }
        return nameCellStart + metrics.leadingPadding + metrics.iconSize + metrics.iconGap + 4
    }

    /// Tells the Name heading where its title starts. Called whenever that may have changed: the view was
    /// laid out, the text size changed, the sort changed.
    private func placeNameHeading() {
        guard let start = nameTitleStart(),
              let cell = outline.tableColumn(withIdentifier: ListColumn.name.identifier)?.headerCell as? ListHeaderCell,
              cell.titleStart != start else { return }
        cell.titleStart = start
        outline.headerView?.needsDisplay = true
    }

    public override func viewDidLayout() {
        super.viewDidLayout()
        fitNameColumn()
        placeNameHeading()
    }

    /// Makes the Name column take the width the other columns leave, narrower as well as wider, as Finder's
    /// does (in a window 840 points wide Finder's Name column is 262 points; a table by itself only ever
    /// widens its first column, so the Kind column ran off the window's edge). Down to the column's
    /// smallest width; after that the list scrolls sideways.
    private func fitNameColumn(force: Bool = false) {
        let width = scrollView.contentView.bounds.width
        guard width > 0, force || width != fittedWidth, !isBusy else { return }
        fittedWidth = width
        let shown = outline.tableColumns.indices.filter { !outline.tableColumns[$0].isHidden }
        guard let first = shown.first, let last = shown.last,
              let name = outline.tableColumn(withIdentifier: ListColumn.name.identifier) else { return }
        // The columns end as far from the right edge as they start from the left one.
        let margin = outline.rect(ofColumn: first).minX
        let spare = width - margin - outline.rect(ofColumn: last).maxX
        let wanted = max(name.minWidth, (name.width + spare).rounded(.down))
        guard abs(wanted - name.width) >= 0.5 else { return }
        whileBusy { name.width = wanted }
    }

    /// The form a date column's dates are written in: the longest that fits the column as wide as it is
    /// now, as Finder does. Worked out when first asked for and again when the column's width, the text
    /// size or the relative-dates setting changes.
    func dateStyle(of column: ListColumn) -> FileValueFormatter.DateStyle {
        if let known = dateStyles[column] { return known }
        guard isViewLoaded, let tableColumn = outline.tableColumn(withIdentifier: column.identifier) else { return .medium }
        // Measured in the font the dates are written in: digits all as wide (`FileRowMetrics.dateFont`).
        let font = metrics.dateFont
        // A label keeps 2 points free at each side of its text.
        let style = formatter.dateStyle(fitting: tableColumn.width - 4) { ($0 as NSString).size(withAttributes: [.font: font]).width.rounded(.up) }
        dateStyles[column] = style
        return style
    }

    /// Forgets the date forms and, where a shown column's form is now another, writes its rows again.
    private func dateStylesMayHaveChanged() {
        let before = dateStyles
        dateStyles = [:]
        guard isViewLoaded, !isClosed else { return }
        let rows = outline.rows(in: outline.visibleRect)
        guard rows.length > 0 else { return }
        for (column, style) in before where dateStyle(of: column) != style {
            let index = outline.column(withIdentifier: column.identifier)
            guard index >= 0 else { continue }
            outline.reloadData(forRowIndexes: IndexSet(integersIn: rows.location..<(rows.location + rows.length)), columnIndexes: IndexSet(integer: index))
        }
    }

    /// Typing the start of a name selects it: AppKit's own type-select, told what each row is called.
    public func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        guard tableColumn?.identifier == ListColumn.name.identifier, let node = item as? ListNode,
              canSelectItem?(node.item) ?? true else { return nil }
        return node.item.displayName
    }

    /// A dragged row carries its file's URL.
    public func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        (item as? ListNode).map { FileTables.pasteboardWriter(for: $0.item) }
    }

    /// A drag of the list's rows is over, wherever it ended.
    public func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
                            operation: NSDragOperation) {
        dragOutEnded(operation, carrying: session.draggingPasteboard)
    }

    /// What follows a drag of the list's rows: ended on the Trash in the Dock, the dragged items go to the
    /// Trash.
    func dragOutEnded(_ operation: NSDragOperation, carrying pasteboard: NSPasteboard) {
        let trashed = FileDrags.filesDroppedOnTrash(operation: operation, pasteboard: pasteboard)
        if !trashed.isEmpty { delegate?.content(self, draggedToTrash: trashed) }
    }

    // MARK: Drops

    /// Where a drop goes: on a folder's row, into that folder; anywhere else, into the folder the rows
    /// there are in (an open folder's, or the folder shown). The outline is told, so it highlights that.
    private func dropTarget(proposedItem item: Any?, childIndex index: Int) -> (node: ListNode?, folder: URL)? {
        var node = item as? ListNode
        if let row = node, index == NSOutlineViewDropOnItemIndex, !(row.item.isFolder && !row.item.isPackage) {
            node = row.parent
        }
        if let node { return (node, node.item.url) }
        guard let folder = location.folderURL else { return nil }
        return (nil, folder)
    }

    let drops = FileDrops()

    /// The application a drop on a row would open the files with, when that row is an application.
    private func applicationTarget(proposedItem item: Any?, childIndex index: Int) -> ListNode? {
        guard let node = item as? ListNode, index == NSOutlineViewDropOnItemIndex, node.item.isApplication else { return nil }
        return node
    }

    public func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?,
                            proposedChildIndex index: Int) -> NSDragOperation {
        // The folder dialog, and a drag from elsewhere: nothing is moved, and the dialog goes to what is
        // dropped (the whole list is highlighted, and the pointer gets no badge).
        if FileDrops.folderDialog(takingFromElsewhere: info) != nil {
            guard !FileDrops.urls(in: info).isEmpty else { return [] }
            outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .generic
        }
        // On an application: the files are opened with it.
        if let app = applicationTarget(proposedItem: item, childIndex: index), drops.canOpen(info, with: app.item.url) {
            outlineView.setDropItem(app, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .generic
        }
        guard let target = dropTarget(proposedItem: item, childIndex: index) else { return [] }
        let action = drops.action(for: info, into: target.folder)
        guard action != .none else { return [] }
        outlineView.setDropItem(target.node, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return FileDrops.operation(for: action)
    }

    public func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        if let dialog = FileDrops.folderDialog(takingFromElsewhere: info) {
            return dialog.showDropped(FileDrops.urls(in: info))
        }
        if let app = applicationTarget(proposedItem: item, childIndex: index), drops.canOpen(info, with: app.item.url) {
            delegate?.content(self, open: FileDrops.urls(in: info), withApplication: app.item.url)
            return true
        }
        guard let target = dropTarget(proposedItem: item, childIndex: index) else { return false }
        let action = drops.action(for: info, into: target.folder)
        guard action != .none else { return false }
        if drops.carriesPromises(info) {
            drops.receivePromises(info, into: target.folder) { [weak self] urls in
                guard let self else { return }
                self.delegate?.content(self, receivedPromisedFiles: urls)
            }
            // (The files come later; the drop is taken now.)
            delegate?.content(self, dragEndedWithDrop: true)
            return true
        }
        delegate?.content(self, drop: FileDrops.urls(in: info), into: target.folder, action: action)
        return true
    }

    // MARK: Triangles

    public func outlineViewItemWillExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? ListNode else { return }
        // Option-click and Option-Right open everything inside; folders that appear later follow.
        if outline.deepExpansions > 0 { node.expandsDeeply = true }
        openFolder(node)
    }

    public func outlineViewItemDidCollapse(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? ListNode else { return }
        closeFolder(node)
    }

    /// Opens every folder among `parent`'s rows that is still closed, and everything inside it.
    private func expandFoldersDeeply(in parent: ListNode) {
        guard showsChildren(of: parent) else { return }
        for child in parent.children where child.item.isFolder && !outline.isItemExpanded(child) {
            outline.expandItem(child, expandChildren: true)
        }
    }

    // MARK: Header: sorting, columns

    private func showSortInHeader() {
        guard isViewLoaded else { return }
        // (Sorted by relevance, no header shows the order.)
        let column = ListColumn(sortKey: sort.key)
        for tableColumn in outline.tableColumns {
            (tableColumn.headerCell as? ListHeaderCell)?.sortedAscending = tableColumn.identifier == column?.identifier ? sort.ascending : nil
        }
        placeNameHeading()
        outline.headerView?.needsDisplay = true
    }

    /// A click on a header: AppKit has made the clicked column's descriptor the first one. The column
    /// the list is sorted by turns round; another column starts in its own direction (a column chosen
    /// again later starts there too, not in the direction it was last left in).
    ///
    /// The table's own descriptors are emptied again at once: the headings show the sort themselves
    /// (`ListHeaderCell`), and a table that knows its sort draws its header differently from Finder's.
    public func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !isBusy, let first = outlineView.sortDescriptors.first, let key = first.key,
              let column = ListColumn(rawValue: key) else { return }
        let ascending = column.sortKey == sort.key ? !sort.ascending : column.sortKey.startsAscending
        whileBusy { outlineView.sortDescriptors = [] }
        sort = SortRule(key: column.sortKey, ascending: ascending, foldersFirst: sort.foldersFirst)
        showSortInHeader()
        // The window keeps the order with the place: told of it, it shows it in View > Sort By and brings
        // it back after the next folder (untold, the next folder was sorted the old way again and the menu
        // ticked the old key).
        delegate?.content(self, didChooseSort: sort)
    }

    /// The header's own menu (Control-click) shows and hides every column but Name.
    public func outlineView(_ outlineView: NSOutlineView, userCanChangeVisibilityOf column: NSTableColumn) -> Bool {
        guard let listColumn = ListColumn(rawValue: column.identifier.rawValue), listColumn != .name else { return false }
        // The iCloud columns are offered where items are kept in iCloud, as in Finder (and one that is
        // shown can always be hidden again).
        return !listColumn.isForCloudFolders || showsCloudItems || !column.isHidden
    }

    /// True when the folder shown holds items that are kept in iCloud.
    var showsCloudItems: Bool { rootNodes.contains { $0.item.cloud != nil } }

    /// The columns View Options offers under "Show Columns": every one of this list's but Name, the iCloud
    /// ones only where they are offered in the header's menu too.
    public var listColumnChoices: [(id: String, title: String, isShown: Bool)] {
        guard isViewLoaded else { return [] }
        return ListColumn.allCases.compactMap { listColumn in
            guard listColumn != .name, let column = outline.tableColumn(withIdentifier: listColumn.identifier),
                  outlineView(outline, userCanChangeVisibilityOf: column) else { return nil }
            return (listColumn.rawValue, listColumn.title, !column.isHidden)
        }
    }

    public func setListColumn(_ id: String, shown: Bool) {
        guard isViewLoaded, let listColumn = ListColumn(rawValue: id), listColumn != .name,
              let column = outline.tableColumn(withIdentifier: listColumn.identifier), column.isHidden == shown else { return }
        column.isHidden = !shown
        outlineView(outline, userDidChangeVisibilityOf: [column])
    }

    public func outlineView(_ outlineView: NSOutlineView, userDidChangeVisibilityOf columns: [NSTableColumn]) {
        saveLayout(byUser: true)
        columnVisibilityChanged()
        fitNameColumn(force: true)
    }

    /// True while the Date Last Opened column is shown. Its dates are Spotlight's and are loaded only then
    /// (and while the list is sorted by them).
    private var showsLastOpenedColumn: Bool {
        isViewLoaded && outline.tableColumn(withIdentifier: ListColumn.dateLastOpened.identifier)?.isHidden == false
    }

    /// Tells every open list whether the Date Last Opened column is there to be filled.
    func columnVisibilityChanged() {
        let shows = showsLastOpenedColumn
        rootList?.showsLastOpened = shows
        forEachOpenNode { $0.list?.showsLastOpened = shows }
    }

    /// Name stays the first column, as in Finder.
    public func outlineView(_ outlineView: NSOutlineView, shouldReorderColumn columnIndex: Int, toColumn newColumnIndex: Int) -> Bool {
        let nameIndex = outlineView.column(withIdentifier: ListColumn.name.identifier)
        return columnIndex != nameIndex && newColumnIndex != nameIndex
    }

    public func outlineViewColumnDidMove(_ notification: Notification) {
        // (A move the list makes itself happens while it is busy, when nothing is saved.)
        saveLayout(byUser: true)
    }

    public func outlineViewColumnDidResize(_ notification: Notification) {
        // The Name column takes up the width the others leave, by itself; any other column is as wide as
        // the user made it.
        let resized = (notification.userInfo?["NSTableColumn"] as? NSTableColumn)?.identifier
        saveLayout(byUser: resized != nil && resized != ListColumn.name.identifier)
        // Another column got wider or narrower: the Name column makes up for it.
        if !isBusy, (notification.userInfo?["NSTableColumn"] as? NSTableColumn)?.identifier != ListColumn.name.identifier {
            fitNameColumn(force: true)
        }
        // Only a date column's own width decides how its dates are written.
        if let resized = notification.userInfo?["NSTableColumn"] as? NSTableColumn,
           let column = ListColumn(rawValue: resized.identifier.rawValue), dateStyles[column] != nil {
            dateStylesMayHaveChanged()
        }
        // And the Kind column's own width which of a kind's names is written.
        if (notification.userInfo?["NSTableColumn"] as? NSTableColumn)?.identifier == ListColumn.kind.identifier {
            kindTextsMayHaveChanged()
        }
    }

    /// Gives the list the columns of the set in use: the set's own, in its order and at their starting
    /// widths, then whatever arrangement was saved for that set.
    private func applyColumnSet() {
        guard isViewLoaded else { return }
        let shown = columnSet.shown
        whileBusy {
            for (position, column) in (shown + ListColumn.allCases.filter { !shown.contains($0) }).enumerated() {
                let index = outline.column(withIdentifier: column.identifier)
                guard index >= 0 else { continue }
                let tableColumn = outline.tableColumns[index]
                tableColumn.isHidden = !shown.contains(column)
                tableColumn.width = columnSet.defaultWidth(of: column) - Self.columnSpacing
                if index != position { outline.moveColumn(index, toColumn: position) }
            }
        }
        restoreLayout()
        columnVisibilityChanged()
        fitNameColumn(force: true)
        dateStylesMayHaveChanged()
        kindTexts = [:]
        showSortInHeader()
    }

    /// The arrangement last put on or kept (nil: the set's own, nothing being kept): so that a place with
    /// another one, the place's own being taken away, and new general ones are noticed.
    private var appliedLayout: NSArray?

    /// The record of what each place has of its own.
    private var viewMemory: ViewMemory { ViewMemory(store: services.store) }

    /// The arrangement kept for the place shown: its own once the columns were changed there, else the
    /// general one of its set (which "Use as Defaults" sets).
    private func storedLayout() -> [[String: Any]]? {
        guard services.savesInterfaceState else { return nil }
        return viewMemory.columns(of: location) ?? services.store.object(forKey: columnSet.layoutKey) as? [[String: Any]]
    }

    /// Keeps the columns as they are now (order, widths, which are hidden) as the place's own. A change
    /// the user made (a column shown, hidden, moved or made wider) is the place's from then on, as Finder
    /// keeps a folder's columns with the folder; and a place that has its own keeps every later
    /// arrangement. Elsewhere nothing is kept: the place is shown in the general arrangement of its set.
    private func saveLayout(byUser: Bool = false) {
        guard services.savesInterfaceState, !isBusy, ViewMemory.name(of: location) != nil else { return }
        let memory = viewMemory
        guard byUser || memory.columns(of: location) != nil else { return }
        let columns: [[String: Any]] = outline.tableColumns.map {
            ["id": $0.identifier.rawValue, "width": Double($0.width), "hidden": $0.isHidden]
        }
        memory.rememberColumns(columns, of: location)
        appliedLayout = columns as NSArray
    }

    /// Puts the columns back as they were saved for the place, or for its set. Anything missing or
    /// malformed keeps its default.
    private func restoreLayout() {
        appliedLayout = nil
        guard let saved = storedLayout() else { return }
        appliedLayout = saved as NSArray
        whileBusy {
            var position = 0
            for entry in saved {
                guard let id = entry["id"] as? String, ListColumn(rawValue: id) != nil else { continue }
                let index = outline.column(withIdentifier: NSUserInterfaceItemIdentifier(id))
                guard index >= 0 else { continue }
                let column = outline.tableColumns[index]
                if let width = entry["width"] as? Double, width.isFinite, width >= Double(column.minWidth), width <= 4000 {
                    column.width = CGFloat(width)
                }
                if let hidden = entry["hidden"] as? Bool, id != ListColumn.name.rawValue { column.isHidden = hidden }
                if index != position { outline.moveColumn(index, toColumn: position) }
                position += 1
            }
            // Name is always shown, and always first.
            let nameIndex = outline.column(withIdentifier: ListColumn.name.identifier)
            if nameIndex > 0 { outline.moveColumn(nameIndex, toColumn: 0) }
        }
    }

    // MARK: Clicks and keys

    @objc private func doubleClicked(_ sender: Any?) {
        let chosen = FileTables.rowsToOpen(in: outline).compactMap { (outline.item(atRow: $0) as? ListNode)?.item }
        guard !chosen.isEmpty else { return }
        delegate?.content(self, open: chosen, modifiers: FileTables.clickModifiers(in: outline))
    }

    private func menu(forRow row: Int) -> NSMenu? {
        delegate?.content(self, menuFor: row >= 0 ? selectedItems : [])
    }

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

    public func beginRename() {
        beginRename(with: nil)
    }

    @discardableResult
    public func beginRename(with text: String?) -> Bool {
        guard outline.numberOfSelectedRows == 1, let row = outline.selectedRowIndexes.first else { return false }
        let column = outline.column(withIdentifier: ListColumn.name.identifier)
        guard column >= 0 else { return false }
        outline.scrollRowToVisible(row)
        guard let cell = outline.view(atColumn: column, row: row, makeIfNecessary: true) as? FileNameCellView, let item = cell.item else { return false }
        renamingCell = cell
        let opened = cell.beginRename(text: text) { [weak self] typed in
            guard let self else { return }
            self.renamingCell = nil
            // The keyboard goes back to the rows, unless the user took it elsewhere to end the edit.
            if let window = self.outline.window, window.firstResponder === window { window.makeFirstResponder(self.outline) }
            if let typed { self.delegate?.content(self, rename: item, to: typed) }
        }
        if !opened { renamingCell = nil }
        return opened
    }

    /// An item to select as soon as it is listed, whether to rename it then, and how long to wait.
    private var awaited: (url: URL, renames: Bool, until: Date)?

    public func reveal(_ url: URL, renaming: Bool) {
        awaited = (url, renaming, Date().addingTimeInterval(5))
        selectAwaited()
    }

    /// Called whenever rows arrived: selects the awaited item once it is among them.
    private func selectAwaited() {
        guard let awaited else { return }
        guard Date() <= awaited.until else {
            self.awaited = nil
            return
        }
        guard let node = node(for: awaited.url) else { return }
        let row = outline.row(forItem: node)
        guard row >= 0 else { return }
        self.awaited = nil
        if outline.selectedRowIndexes != IndexSet(integer: row) {
            whileBusy { outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
            selectionChanged()
        }
        outline.scrollRowToVisible(row)
        if awaited.renames {
            Task { [weak self] in self?.beginRename(with: nil) }
        }
    }

    public func renameEnded(for url: URL, at newURL: URL?) {
        if let newURL {
            reveal(newURL, renaming: false)
        } else if let node = node(for: url) {
            // The item's own name goes back into its row.
            let row = outline.row(forItem: node)
            let column = outline.column(withIdentifier: ListColumn.name.identifier)
            if row >= 0, column >= 0 {
                outline.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: column))
            }
        }
    }

    /// Tab and Shift-Tab: the next or previous item by name among the rows of the same folder as the
    /// selected row (the folder shown when nothing is selected).
    public func selectAdjacentByName(forward: Bool) {
        let selected = outline.selectedRowIndexes
        let current = (forward ? selected.last : selected.first).flatMap { outline.item(atRow: $0) as? ListNode }
        let siblings = children(of: current?.parent)
        let index = current.flatMap { node in siblings.firstIndex { $0 === node } }
        guard let next = ItemLookup.adjacentByName(to: index, forward: forward, in: siblings.map(\.item), sortedBy: sort,
                                                   selectable: canSelectItem) else { return }
        let row = outline.row(forItem: siblings[next])
        guard row >= 0 else { return }
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        outline.scrollRowToVisible(row)
    }

    // MARK: Settings

    /// "Show icon preview" as the rows in view were last made with it.
    private var shownThumbnails: Bool

    /// The settings changed, the general ones or a place's own: the ones in force for the place shown are
    /// put on. So are the columns kept for it, when they are no longer the ones shown: the place's own
    /// were taken away ("Restore to Defaults"), or the general ones are new ("Use as Defaults").
    private func takeSettings() {
        settingsChanged(services.settings.inForce(at: location, in: .list))
        if !isClosed, isViewLoaded, !isBusy, (storedLayout() as NSArray?) != appliedLayout { applyColumnSet() }
    }

    private func settingsChanged(_ settings: BrowserSettings) {
        guard !isClosed, isViewLoaded else {
            shownThumbnails = settings.listShowsThumbnails
            metrics = FileRowMetrics(textSize: settings.listTextSize, kind: .list)
            formatter = FileValueFormatter(usesRelativeDates: settings.usesRelativeDates)
            return
        }
        let metrics = FileRowMetrics(textSize: settings.listTextSize, kind: .list)
        let relative = settings.usesRelativeDates
        // (View Options' "Show icon preview" too: a row reads it when it is made, so the rows in view are
        // made again; unticked, they kept their pictures until the folder was shown anew.)
        let thumbnails = settings.listShowsThumbnails
        guard metrics != self.metrics || relative != formatter.usesRelativeDates || thumbnails != shownThumbnails else { return }
        shownThumbnails = thumbnails
        self.metrics = metrics
        if relative != formatter.usesRelativeDates { formatter = FileValueFormatter(usesRelativeDates: relative) }
        dateStyles = [:]
        kindTexts = [:]
        placeNameHeading()
        FileTables.applyMetrics(metrics, to: outline)
        let visible = outline.rows(in: outline.visibleRect)
        if visible.length > 0 {
            outline.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<(visible.location + visible.length)),
                               columnIndexes: IndexSet(integersIn: 0..<outline.numberOfColumns))
        }
    }
}
