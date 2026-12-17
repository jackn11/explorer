import AppKit
import ExplorerCore

// What every table of files has in common, whether it is a column pane's table or the list view's outline:
// the keys that are looked at before AppKit, Finder's right-click rule, dragging rows out (or selecting
// by dragging), and the look.

/// The hooks a file table offers its owner. `FileTableView` and `FileOutlineView` both have them; the
/// owner sets them once.
public protocol FileTable: NSTableView {
    /// Sees every key press first (see `FileViewKeyHandler`).
    var keys: FileViewKeyHandler? { get set }
    /// Keys only this kind of view handles (Left and Right between column panes). Returns true when taken.
    var extraKeys: ((NSEvent) -> Bool)? { get set }
    /// Asked for the menu of a right-click, after the clicked row has been selected by Finder's rule. The
    /// argument is the clicked row, -1 for empty space.
    var contextMenu: ((Int) -> NSMenu?)? { get set }
    /// Called when the table gets the keyboard.
    var didBecomeFirstResponder: (() -> Void)? { get set }
    /// The mouse-down being handled right now (a click's modifier keys are read from it).
    var mouseDownEvent: NSEvent? { get }
    /// Called a moment after the name of the one selected row was clicked once more: Finder's way of
    /// starting a rename with the mouse. Nil: no rename by clicking.
    var renameOnClick: (() -> Void)? { get set }
}

/// Waits out the time in which a second click would make a double-click, then starts the rename, unless
/// something else happened in between.
public final class SlowClickRename {
    /// How long to wait: the system's double-click time. Tests set their own.
    public static var delay: TimeInterval { NSEvent.doubleClickInterval }
    private var pending: Task<Void, Never>?

    public init() {}

    /// Starts the wait. `stillHolds` is asked when it is over: is the same row still the only selection,
    /// in a table that still has the keyboard?
    public func schedule(after delay: TimeInterval = SlowClickRename.delay, stillHolds: @escaping () -> Bool, begin: @escaping () -> Void) {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, stillHolds() else { return }
            begin()
        }
    }

    /// Another click, a key or a change of selection: the wait is over without a rename.
    public func cancel() {
        pending?.cancel()
        pending = nil
    }

    public var isWaiting: Bool { pending != nil && pending?.isCancelled == false }
}

/// What file tables share. Functions, because a table and an outline view cannot share a superclass of
/// ours.
public enum FileTables {
    /// The look and the rules every file table has: Finder's inset rows with the rounded selection, rows
    /// of one fixed height, several rows selectable, rows draggable to other apps.
    public static func configure(_ table: NSTableView, metrics: FileRowMetrics) {
        table.style = .inset
        table.rowSizeStyle = .custom
        table.usesAutomaticRowHeights = false
        applyMetrics(metrics, to: table)
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsTypeSelect = true
        // Rows can be dragged to other apps. (A table lets nothing leave the app until it is told to.)
        table.setDraggingSourceOperationMask(FileDrags.allowedOutsideTheApp, forLocal: false)
        // Files can be dropped on it: on a folder row, or anywhere else for the folder the table shows.
        table.registerForDraggedTypes(FileDrops.draggedTypes)
        table.draggingDestinationFeedbackStyle = .regular
    }

    /// Rows are one fixed height: the row height and no extra space between rows.
    public static func applyMetrics(_ metrics: FileRowMetrics, to table: NSTableView) {
        table.intercellSpacing = NSSize(width: table.intercellSpacing.width, height: 0)
        table.rowHeight = metrics.rowHeight
    }

    /// What a row writes to the pasteboard when it is dragged: the file's URL.
    public static func pasteboardWriter(for item: FileItem) -> any NSPasteboardWriting {
        item.url as NSURL
    }

    /// Finder's rule for a right-click: on a row that is not selected, just that row is selected first; on
    /// a selected row the selection stays; on empty space nothing changes. Returns the clicked row, -1 for
    /// empty space.
    public static func prepareForMenu(_ table: NSTableView, event: NSEvent) -> Int {
        let point = table.convert(event.locationInWindow, from: nil)
        let row = table.row(at: point)
        guard row >= 0, canSelect(row, in: table) else { return -1 }
        if !table.selectedRowIndexes.contains(row) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        return row
    }

    /// False for a row the table's delegate lets nobody select: a group heading. (Selecting in code does
    /// not ask the delegate, so whoever selects for the user asks here first.)
    public static func canSelect(_ row: Int, in table: NSTableView) -> Bool {
        if let outline = table as? NSOutlineView {
            guard let item = outline.item(atRow: row) else { return false }
            return outline.delegate?.outlineView?(outline, shouldSelectItem: item) ?? true
        }
        return table.delegate?.tableView?(table, shouldSelectRow: row) ?? true
    }

    /// The rows a double-click opens: the whole selection when the clicked row is part of it, else just
    /// the clicked row. Empty for a double-click on empty space.
    public static func rowsToOpen(in table: NSTableView) -> IndexSet {
        let row = table.clickedRow
        guard row >= 0 else { return IndexSet() }
        return table.selectedRowIndexes.contains(row) ? table.selectedRowIndexes : IndexSet(integer: row)
    }

    /// True when `event` is the click that starts a rename in Finder: a plain single click on the text of
    /// the name of the one selected row, in a table that already has the keyboard. (A click on the icon,
    /// or on a row that the click itself selects, is an ordinary click.)
    public static func isClickOnSelectedName(_ table: NSTableView, event: NSEvent, nameColumn: Int) -> Bool {
        guard event.clickCount == 1, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              table.window?.firstResponder === table, table.numberOfSelectedRows == 1, nameColumn >= 0 else { return false }
        let point = table.convert(event.locationInWindow, from: nil)
        let row = table.row(at: point)
        guard row >= 0, table.selectedRowIndexes.contains(row),
              let cell = table.view(atColumn: nameColumn, row: row, makeIfNecessary: false) as? FileNameCellView else { return false }
        return writtenName(of: cell, in: table).contains(point)
    }

    /// Where a row's name is written, in the table's coordinates: the name's text, not the empty rest of
    /// its column.
    static func writtenName(of cell: FileNameCellView, in table: NSTableView) -> NSRect {
        let field = cell.nameField
        var frame = field.convert(field.bounds, to: table)
        let textWidth = field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: field.bounds.height)).width ?? frame.width
        frame.size.width = min(frame.width, textWidth)
        return frame
    }

    /// Whether a press at `point` picks rows up to be dragged, as in Finder's list and columns. On a row
    /// that is selected every press does, wherever it lands in the row, so that a selection is dragged out
    /// by any part of its rows (Finder's tables leave such a press to the system's table); with Command
    /// alone held, though, such a press adds rows and takes them away, as on any other row. On a row that is
    /// not selected only a press on the item's icon or on the text of its name does. A press anywhere else
    /// in such a row (beside the name, in another column) selects instead: moved with the button held, it
    /// selects every row from the one pressed to the one under the pointer (AppKit's drag selection, which
    /// the table does whenever it cannot drag, as it does from under the last row). `modifiers`: the keys
    /// held when the press was made.
    public static func pressPicksUpRows(in table: NSTableView, at point: NSPoint, nameColumn: Int,
                                        modifiers: NSEvent.ModifierFlags = []) -> Bool {
        let row = table.row(at: point)
        guard row >= 0 else { return false }
        if table.isRowSelected(row), modifiers.intersection([.command, .option, .control, .shift]) != [.command] { return true }
        guard nameColumn >= 0,
              let cell = table.view(atColumn: nameColumn, row: row, makeIfNecessary: false) as? FileNameCellView else { return false }
        let icon = cell.iconView
        return icon.convert(icon.bounds, to: table).contains(point) || writtenName(of: cell, in: table).contains(point)
    }

    /// What a force click means in a file table, as in Finder: on the text of an item's name the name is
    /// edited, anywhere else on an item Quick Look shows it. (A firm press on the trackpad, or a tap with
    /// three fingers where that is the system's setting: AppKit reports both as `quickLook(with:)`.)
    public nonisolated enum ForceClick: Equatable, Sendable {
        case rename
        case preview
    }

    /// Where a force click landed: the row, and what it asks for there. Nil on empty space.
    public static func forceClick(in table: NSTableView, at point: NSPoint, nameColumn: Int) -> (row: Int, action: ForceClick)? {
        let row = table.row(at: point)
        guard row >= 0 else { return nil }
        guard nameColumn >= 0, let cell = table.view(atColumn: nameColumn, row: row, makeIfNecessary: false) as? FileNameCellView else {
            return (row, .preview)
        }
        return (row, writtenName(of: cell, in: table).contains(point) ? .rename : .preview)
    }

    /// Carries a force click out in a file table: the row is selected alone when it was not selected, then
    /// its name is edited or Quick Look opens. Returns false on empty space and on a row nobody can select
    /// (nothing is done).
    @discardableResult
    static func performForceClick(in table: any FileTable, at point: NSPoint, nameColumn: Int) -> Bool {
        guard let hit = forceClick(in: table, at: point, nameColumn: nameColumn), canSelect(hit.row, in: table) else { return false }
        if !table.selectedRowIndexes.contains(hit.row) || (hit.action == .rename && table.numberOfSelectedRows != 1) {
            table.selectRowIndexes(IndexSet(integer: hit.row), byExtendingSelection: false)
        }
        switch hit.action {
        case .rename: table.renameOnClick?()
        case .preview: table.keys?.responder?.toggleQuickLook()
        }
        return true
    }

    /// Whether a click in a window that is not the active one acts at once, as in Finder: on a row it does
    /// (the row is selected, or dragged, by the very click that brings the window forward); on empty space
    /// it only brings the window forward, so that the selection stays as it was. (AppKit by itself lets
    /// no table act on such a click: the first one only makes the window the active one.)
    static func actsOnFirstClick(in table: NSTableView, event: NSEvent?) -> Bool {
        guard let event else { return false }
        return table.row(at: table.convert(event.locationInWindow, from: nil)) >= 0
    }

    /// The view that answers for a click, given the one it landed on (`hit`: what `hitTest` found inside
    /// `container`, a file table or the icon view's collection view). AppKit asks the view under the pointer
    /// whether it takes the click that brings its window forward (`acceptsFirstMouse`), and inside a row
    /// that view is a label or a picture, which says no. So while such a click is the event being handled
    /// (a press of the main button on this window, which is not the one with the keyboard), the container
    /// stands in for the plain parts of its rows and is asked itself. A button and text that is being typed
    /// into keep their own clicks, and at every other time the view found is the one returned.
    static func viewAnswering(for hit: NSView?, in container: NSView, event: NSEvent?, windowIsKey: Bool) -> NSView? {
        guard let hit, hit !== container, !windowIsKey, let event, event.type == .leftMouseDown,
              let window = container.window, event.windowNumber == window.windowNumber,
              !takesClicksItself(hit) else { return hit }
        return container
    }

    /// Lets AppKit's table deal with a click (`handle`). The click that brought the window forward reaches
    /// the table before the window has become the key window, and a table ignores a plain click in a window
    /// that is not: while such a click is dealt with, the window says that it is the key window
    /// (`ExplorerWindow.isTakingFirstClick`), so the click selects, extends or drags as any other does.
    static func handOver(firstClick: Bool, in window: NSWindow?, _ handle: () -> Void) {
        guard firstClick, let window = window as? ExplorerWindow else { return handle() }
        window.isTakingFirstClick = true
        defer { window.isTakingFirstClick = false }
        handle()
    }

    /// A button, or text that is being typed into: what handles a click by itself.
    static func takesClicksItself(_ view: NSView) -> Bool {
        if view is NSButton || view is NSText { return true }
        if let field = view as? NSTextField { return field.isEditable || field.currentEditor() != nil }
        return false
    }

    /// Whether a mouse-down is one that may end in a rename: a click on the name of the one selected row
    /// (`isClickOnSelectedName`) in a table that renames by clicking, and never the click that brought the
    /// window forward.
    static func mayStartRename(in table: any FileTable, event: NSEvent, nameColumn: Int, broughtWindowForward: Bool) -> Bool {
        !broughtWindowForward && table.renameOnClick != nil && isClickOnSelectedName(table, event: event, nameColumn: nameColumn)
    }

    /// What both kinds of file table do with a mouse-down besides AppKit's own handling: a click on the
    /// selected row's name is remembered, and when the button came up again without a drag the rename is
    /// scheduled; any other click ends a wait that was under way. `broughtWindowForward` is true for the
    /// click that made the window the active one: it selects, and never starts a rename.
    static func trackClick(in table: any FileTable, event: NSEvent, nameColumn: Int, slowClick: SlowClickRename,
                           broughtWindowForward: Bool = false, handle: () -> Void) {
        slowClick.cancel()
        let onName = mayStartRename(in: table, event: event, nameColumn: nameColumn, broughtWindowForward: broughtWindowForward)
        let selectedBefore = table.selectedRowIndexes
        handle()
        // AppKit followed the press to its end: a release means a click, anything else a drag.
        guard onName, NSApp.currentEvent?.type == .leftMouseUp else { return }
        slowClick.schedule(stillHolds: { [weak table] in
            guard let table else { return false }
            return table.selectedRowIndexes == selectedBefore && table.window?.firstResponder === table
        }, begin: { [weak table] in
            table?.renameOnClick?()
        })
    }

    /// The modifier keys held during the click being handled.
    public static func clickModifiers(in table: any FileTable) -> NSEvent.ModifierFlags {
        let flags = (table.mouseDownEvent ?? NSApp.currentEvent)?.modifierFlags ?? []
        return flags.intersection([.command, .option, .control, .shift])
    }
}

/// The table of one column pane.
public final class FileTableView: NSTableView, FileTable {
    /// Folders spring open under a drag (`SpringLoading.swift`).
    let spring = SpringLoader()
    public var keys: FileViewKeyHandler?
    public var extraKeys: ((NSEvent) -> Bool)?
    public var contextMenu: ((Int) -> NSMenu?)?
    public var didBecomeFirstResponder: (() -> Void)?
    public private(set) var mouseDownEvent: NSEvent?
    public var renameOnClick: (() -> Void)?
    let slowClick = SlowClickRename()
    /// When the click that brought the window forward was made, if this table took it (`acceptsFirstMouse`).
    private var firstClickTime: TimeInterval?
    /// When the click AppKit last asked about was made (`acceptsFirstMouse`), taken or not.
    private var firstClickAsked: TimeInterval?

    public override func keyDown(with event: NSEvent) {
        slowClick.cancel()
        if keys?.handle(event) == true { return }
        if extraKeys?(event) == true { return }
        super.keyDown(with: event)
    }

    /// A click on a row in a window that is not the active one selects the row at once, as in Finder.
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        firstClickAsked = event?.timestamp
        let acts = FileTables.actsOnFirstClick(in: self, event: event)
        firstClickTime = acts ? event?.timestamp : nil
        return acts
    }

    /// For the click that brings the window forward, the table answers for the labels and pictures in its
    /// rows (`FileTables.viewAnswering`), until AppKit has put its question (`acceptsFirstMouse`): from
    /// then on, and at every other time, this is AppKit's own answer, so the click itself is dealt with as
    /// any other.
    public override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        let event = NSApp.currentEvent
        guard let event, event.timestamp != firstClickAsked else { return hit }
        return FileTables.viewAnswering(for: hit, in: self, event: event, windowIsKey: window?.isKeyWindow ?? true)
    }

    /// True for the mouse-down `acceptsFirstMouse` was asked about last and took: the click that brings
    /// the window forward.
    func isFirstClick(_ event: NSEvent) -> Bool { firstClickTime == event.timestamp }

    public override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        let first = isFirstClick(event)
        firstClickTime = nil
        defer { mouseDownEvent = nil }
        FileTables.trackClick(in: self, event: event, nameColumn: 0, slowClick: slowClick, broughtWindowForward: first) {
            FileTables.handOver(firstClick: first, in: window) { super.mouseDown(with: event) }
        }
    }

    /// A force click: on a name it renames, elsewhere on an item it previews, as in Finder.
    public override func quickLook(with event: NSEvent) {
        slowClick.cancel()
        if !FileTables.performForceClick(in: self, at: convert(event.locationInWindow, from: nil), nameColumn: 0) {
            super.quickLook(with: event)
        }
    }

    /// Rows are picked up by their icon or their name, and selected rows by any part of them; a press
    /// anywhere else selects by dragging, as in Finder (`FileTables.pressPicksUpRows`, with the keys held
    /// when the press was made).
    public override func canDragRows(with rowIndexes: IndexSet, at mouseDownPoint: NSPoint) -> Bool {
        FileTables.pressPicksUpRows(in: self, at: mouseDownPoint, nameColumn: 0, modifiers: mouseDownEvent?.modifierFlags ?? [])
            && super.canDragRows(with: rowIndexes, at: mouseDownPoint)
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        ContextMenus.shown(contextMenu?(FileTables.prepareForMenu(self, event: event)))
    }

    public override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { didBecomeFirstResponder?() }
        return became
    }
}

/// The list view's outline.
public final class FileOutlineView: DropFollowingOutlineView, FileTable {
    /// Folders spring open under a drag (`SpringLoading.swift`).
    let spring = SpringLoader()
    /// Called when a drag that had been over the list is over, dropped somewhere or cancelled.
    var onDragEnded: (() -> Void)?

    /// The drag ended, here or somewhere else. (One of a drag destination's optional calls: passed on only
    /// where the system's outline view has it.)
    public override func draggingEnded(_ sender: any NSDraggingInfo) {
        if Self.systemOutlineEndsDrags { super.draggingEnded(sender) }
        onDragEnded?()
    }

    /// Whether the system's outline view answers the end of a drag itself.
    static let systemOutlineEndsDrags = NSOutlineView.instancesRespond(to: #selector(NSDraggingDestination.draggingEnded(_:)))
    public var keys: FileViewKeyHandler?
    public var extraKeys: ((NSEvent) -> Bool)?
    public var contextMenu: ((Int) -> NSMenu?)?
    public var didBecomeFirstResponder: (() -> Void)?
    public private(set) var mouseDownEvent: NSEvent?
    public var renameOnClick: (() -> Void)?
    let slowClick = SlowClickRename()
    /// When the click that brought the window forward was made, if this outline took it (`acceptsFirstMouse`).
    private var firstClickTime: TimeInterval?
    /// When the click AppKit last asked about was made (`acceptsFirstMouse`), taken or not.
    private var firstClickAsked: TimeInterval?
    /// How many "expand everything inside" requests are being carried out right now: Option-click on a
    /// triangle, Option-Right, or code asking for it.
    public private(set) var deepExpansions = 0

    /// A click on a row in a window that is not the active one selects the row at once, as in Finder.
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        firstClickAsked = event?.timestamp
        let acts = FileTables.actsOnFirstClick(in: self, event: event)
        firstClickTime = acts ? event?.timestamp : nil
        return acts
    }

    /// For the click that brings the window forward, the table answers for the labels and pictures in its
    /// rows (`FileTables.viewAnswering`), until AppKit has put its question (`acceptsFirstMouse`): from
    /// then on, and at every other time, this is AppKit's own answer, so the click itself is dealt with as
    /// any other.
    public override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        let event = NSApp.currentEvent
        guard let event, event.timestamp != firstClickAsked else { return hit }
        return FileTables.viewAnswering(for: hit, in: self, event: event, windowIsKey: window?.isKeyWindow ?? true)
    }

    public override func keyDown(with event: NSEvent) {
        slowClick.cancel()
        if keys?.handle(event) == true { return }
        if extraKeys?(event) == true { return }
        // AppKit expands everything inside for Option-Right; it reads the key from this event.
        let deep = event.modifierFlags.contains(.option)
        if deep { deepExpansions += 1 }
        defer { if deep { deepExpansions -= 1 } }
        super.keyDown(with: event)
    }

    /// True for the mouse-down `acceptsFirstMouse` was asked about last and took: the click that brings
    /// the window forward.
    func isFirstClick(_ event: NSEvent) -> Bool { firstClickTime == event.timestamp }

    public override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        let first = isFirstClick(event)
        firstClickTime = nil
        defer { mouseDownEvent = nil }
        // The Name column is the outline column, wherever the user dragged the others.
        let nameColumn = outlineTableColumn.map { column(withIdentifier: $0.identifier) } ?? 0
        FileTables.trackClick(in: self, event: event, nameColumn: nameColumn, slowClick: slowClick, broughtWindowForward: first) {
            FileTables.handOver(firstClick: first, in: window) { super.mouseDown(with: event) }
        }
    }

    /// A force click: on a name it renames, elsewhere on an item it previews, as in Finder.
    public override func quickLook(with event: NSEvent) {
        slowClick.cancel()
        let nameColumn = outlineTableColumn.map { column(withIdentifier: $0.identifier) } ?? 0
        if !FileTables.performForceClick(in: self, at: convert(event.locationInWindow, from: nil), nameColumn: nameColumn) {
            super.quickLook(with: event)
        }
    }

    /// Rows are picked up by their icon or their name, and selected rows by any part of them; a press
    /// anywhere else selects by dragging, as in Finder (`FileTables.pressPicksUpRows`, with the keys held
    /// when the press was made).
    public override func canDragRows(with rowIndexes: IndexSet, at mouseDownPoint: NSPoint) -> Bool {
        let nameColumn = outlineTableColumn.map { column(withIdentifier: $0.identifier) } ?? 0
        return FileTables.pressPicksUpRows(in: self, at: mouseDownPoint, nameColumn: nameColumn, modifiers: mouseDownEvent?.modifierFlags ?? [])
            && super.canDragRows(with: rowIndexes, at: mouseDownPoint)
    }

    /// AppKit calls this with `expandChildren` true for an Option-click on a triangle (seen on macOS
    /// 27.0); the delegate then knows the folders that appear later are to be opened as well.
    public override func expandItem(_ item: Any?, expandChildren: Bool) {
        // (The folder a drop was made on stays closed: `performDragOperation`.)
        guard !isTakingDrop else { return }
        if expandChildren { deepExpansions += 1 }
        defer { if expandChildren { deepExpansions -= 1 } }
        super.expandItem(item, expandChildren: expandChildren)
    }

    /// True while the system carries out a drop on the list.
    private var isTakingDrop = false

    /// The system's outline view opens the folder a drop was made on, as it takes the drop. Finder's list
    /// leaves the folder closed (macOS 26.7.3: a file dropped on a closed folder's row goes into the folder,
    /// and the row stays as it was), and so does this one.
    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        isTakingDrop = true
        defer { isTakingDrop = false }
        return super.performDragOperation(sender)
    }

    /// The triangle stands a point higher than AppKit puts it, where Finder's is (measured pixel by pixel
    /// in a list with 17-point text, 2026-11-26). (Half a point here moves it a whole point: a whole point
    /// moved it two.)
    public override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        var frame = super.frameOfOutlineCell(atRow: row)
        guard !frame.isEmpty else { return frame }
        frame.origin.y -= 0.5
        return frame
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        ContextMenus.shown(contextMenu?(FileTables.prepareForMenu(self, event: event)))
    }

    public override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { didBecomeFirstResponder?() }
        return became
    }
}

/// Applies an `ItemList`'s changes to a plain table (one row per item, in the list's order).
///
/// A small change is applied as exactly those rows inside one `beginUpdates` / `endUpdates`, which keeps
/// the selection; the rows whose item changed are reloaded right after, when the table has its new
/// arrangement. A large one, or one where every row may have moved, reloads the table and selects again
/// what was selected, by URL and, for an item whose URL is gone, by file identity. In both cases the
/// first visible row stays where it was.
///
/// The updater keeps its own record of what is selected. By the time a change is reported the list
/// already holds the new items, so the old rows can no longer say which items they were.
public final class FileTableUpdater {
    /// What applying a change did to the selection.
    public struct Outcome {
        /// The selected items are no longer the same ones.
        public var selectionChanged = false
        /// Selected items the list no longer shows.
        public var lost: [ItemRef] = []
        /// True when the lost items were named as removed; false when the whole list was replaced and
        /// they are merely not in it (a new sort order, hidden files switched off, a fresh listing).
        public var lostByRemoval = false
    }

    /// How a table whose rows are not the list's items one to one is followed: a column whose items stand
    /// under group headings. While it is set, a change of the list reloads the table (the rows are worked
    /// out anew first), except one that only changes items where they are.
    public struct RowMapping {
        /// The place in the list of the item a row shows; nil for a row that is no item (a heading).
        public var itemIndex: (Int) -> Int?
        /// The row of the item at a place in the list.
        public var row: (Int) -> Int?
        /// Works the rows out anew for the list as it is now. True when any row is another than before.
        public var rebuild: () -> Bool
        /// Called right before the whole table is reloaded for a change of the list.
        public var willReload: () -> Void

        public init(itemIndex: @escaping (Int) -> Int?, row: @escaping (Int) -> Int?, rebuild: @escaping () -> Bool,
                    willReload: @escaping () -> Void = {}) {
            self.itemIndex = itemIndex
            self.row = row
            self.rebuild = rebuild
            self.willReload = willReload
        }
    }

    /// Nil while every row is one item of the list, in the list's order.
    public var mapping: RowMapping?

    private unowned let table: NSTableView
    private let list: ItemList
    /// The selected items as of the last time the table and the list agreed, in row order.
    public private(set) var selection: [ItemRef] = []
    /// True while a change is being applied, or the selection is being set by code: selection changes
    /// the table reports meanwhile are not the user's.
    public private(set) var isBusy = false
    /// The row whose name is being edited, if any: it is not reloaded for a change of its item's size or
    /// dates (a reload would take the editor away under the user's hands).
    public var rowBeingEdited: (() -> Int?)?

    public init(table: NSTableView, list: ItemList) {
        self.table = table
        self.list = list
    }

    /// Call when the table says its selection changed and `isBusy` is false: the record is brought up to
    /// date.
    public func selectionDidChange() {
        selection = currentSelection()
    }

    /// Selects exactly these rows, as code (not the user) doing it.
    public func select(_ rows: IndexSet) {
        let wasBusy = isBusy
        isBusy = true
        table.selectRowIndexes(rows, byExtendingSelection: false)
        isBusy = wasBusy
        selection = currentSelection()
    }

    /// Reloads every row (their look changed, not the items) and keeps the same rows selected.
    public func reloadKeepingSelection() {
        let rows = table.selectedRowIndexes
        let wasBusy = isBusy
        isBusy = true
        table.reloadData()
        table.selectRowIndexes(rows, byExtendingSelection: false)
        isBusy = wasBusy
    }

    private func currentSelection() -> [ItemRef] {
        let items = list.items
        // (Each item once: under headings an item can have several rows.)
        var seen: Set<Int> = []
        return table.selectedRowIndexes.compactMap { row -> ItemRef? in
            let index: Int?
            if let mapping { index = mapping.itemIndex(row) } else { index = row }
            guard let index, items.indices.contains(index), seen.insert(index).inserted else { return nil }
            return ItemRef(items[index])
        }
    }

    /// The rows of the items at these places in the list.
    private func rows(ofItemsAt places: IndexSet) -> IndexSet {
        guard let mapping else { return places }
        var rows = IndexSet()
        for place in places {
            if let row = mapping.row(place) { rows.insert(row) }
        }
        return rows
    }

    /// Reloads every row and selects these items again (the rows were worked out anew: headings came or
    /// went). Selection changes the table reports meanwhile are not the user's.
    public func reload(selecting refs: [ItemRef]) {
        let wasBusy = isBusy
        isBusy = true
        table.reloadData()
        table.selectRowIndexes(rows(ofItemsAt: ItemLookup.rows(of: refs, in: list).rows), byExtendingSelection: false)
        isBusy = wasBusy
        selection = currentSelection()
    }

    /// Puts one change of the list on screen. `anchorItem` is asked, before a reload, for the item of a
    /// row (the table's cells still know): the first visible row's, to find it again afterwards.
    public func apply(_ update: LiveUpdate, anchorItem: (Int) -> ItemRef?) -> Outcome {
        let before = selection
        let selectedRows = Array(table.selectedRowIndexes)
        let rowsBefore = table.numberOfRows
        let anchor = TableScrollAnchor(of: table)
        var outcome = Outcome()
        isBusy = true
        defer { isBusy = false }

        if let mapping {
            // Rows under headings. The first visible item is noted while the cells still know it.
            let anchorRef = anchor.flatMap { anchorItem($0.row) }
            let rowsChanged = mapping.rebuild()
            if !rowsChanged, update.isExact, update.removed.isEmpty, update.inserted.isEmpty {
                // Items changed where they are, under the same headings: only their rows are drawn again.
                var rows = rows(ofItemsAt: update.updated)
                if let editing = rowBeingEdited?() { rows.remove(editing) }
                if !rows.isEmpty {
                    table.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
                }
            } else {
                mapping.willReload()
                table.reloadData()
                let found = ItemLookup.rows(of: before, in: list)
                table.selectRowIndexes(rows(ofItemsAt: found.rows), byExtendingSelection: false)
                outcome.lost = found.lost
                outcome.lostByRemoval = update.isExact
                if let anchor, let anchorRef, let place = ItemLookup.rows(of: [anchorRef], in: list).rows.first, let row = mapping.row(place) {
                    table.tile()
                    anchor.restore(in: table, row: row)
                }
            }
        } else if update.appliesAsRows {
            table.beginUpdates()
            if !update.removed.isEmpty { table.removeRows(at: update.removed, withAnimation: []) }
            if !update.inserted.isEmpty { table.insertRows(at: update.inserted, withAnimation: []) }
            table.endUpdates()
            if !update.updated.isEmpty {
                var rows = update.updated
                if let editing = rowBeingEdited?() { rows.remove(editing) }
                if !rows.isEmpty {
                    table.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
                }
            }
            // Selected rows that were removed. One that came back under another name in the same change
            // (the same file, renamed) is selected again.
            var lost: [ItemRef] = []
            if !update.removed.isEmpty, before.count == selectedRows.count {
                lost = zip(selectedRows, before).filter { update.removed.contains($0.0) }.map(\.1)
            }
            if !lost.isEmpty, !update.inserted.isEmpty {
                let items = list.items
                var renamed = IndexSet()
                lost.removeAll { ref in
                    guard let identity = ref.identity,
                          let row = update.inserted.first(where: { items.indices.contains($0) && items[$0].identity == identity }) else { return false }
                    renamed.insert(row)
                    return true
                }
                if !renamed.isEmpty { table.selectRowIndexes(renamed, byExtendingSelection: true) }
            }
            outcome.lost = lost
            outcome.lostByRemoval = true
            if let anchor, let row = update.newIndex(ofOldOrNeighbour: anchor.row, count: rowsBefore) {
                anchor.restore(in: table, row: row)
            }
        } else {
            let anchorRef = update.isExact ? nil : anchor.flatMap { anchorItem($0.row) }
            table.reloadData()
            let found = ItemLookup.rows(of: before, in: list)
            table.selectRowIndexes(found.rows, byExtendingSelection: false)
            outcome.lost = found.lost
            outcome.lostByRemoval = update.isExact
            if let anchor {
                // The table sizes itself for its new rows only when it is next laid out; the place to
                // scroll to may lie beyond its old size.
                table.tile()
                if update.isExact {
                    if let row = update.newIndex(ofOldOrNeighbour: anchor.row, count: rowsBefore) { anchor.restore(in: table, row: row) }
                } else if let anchorRef, let row = ItemLookup.rows(of: [anchorRef], in: list).rows.first {
                    anchor.restore(in: table, row: row)
                }
            }
        }
        selection = currentSelection()
        outcome.selectionChanged = selection.map(\.url) != before.map(\.url)
        return outcome
    }
}
