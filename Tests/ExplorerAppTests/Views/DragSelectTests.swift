import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

/// Selecting by dragging over files, as in Finder. In the list and in a column, a press on an item's icon or
/// on the text of its name picks the items up, and so does a press anywhere on a selected row; a press
/// anywhere else in a row or in another column selects instead: moved with the button held, it selects
/// every row from the one pressed to the one under the pointer, and the list scrolls on when the pointer
/// leaves it.
///
/// Before, a press anywhere in a row picked the row up, so rows could not be selected by dragging over
/// them, in a folder or in the matches of a search.
///
/// The drags go through the window as a mouse's do: the moves and the release are put in the app's queue
/// before the press is sent, and AppKit's own tracking of the press takes them from there.
extension UITests {
    @Suite struct DragSelectTests {
        private static let folder = "/fixtures/many"

        private func world(_ count: Int) -> TestWorld {
            let world = TestWorld()
            world.places.roots = [Fixtures.folder(Self.folder)]
            world.sources.folders[Fixtures.folder(Self.folder)] = Fixtures.many(count, in: Self.folder)
            return world
        }

        private func show<Content: BrowserContentView>(_ rig: ViewRig<Content>) async {
            rig.content.show(Fixtures.place(Self.folder), selecting: [])
            _ = await HiddenWindows.waitUntil { rig.content.summary.state != .loading }
            rig.display()
        }

        /// Presses at `from` in `view`, moves in `steps` to `to`, stays there for `hold` more moves (a
        /// pointer held outside a list scrolls it on) and lets go.
        static func drag(in view: NSView, from: NSPoint, to: NSPoint, modifiers: NSEvent.ModifierFlags = [],
                         steps: Int = 6, hold: Int = 0) {
            guard let window = view.window else { return }
            let start = view.convert(from, to: nil)
            let end = view.convert(to, to: nil)
            func event(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                   context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
            }
            guard let down = event(.leftMouseDown, at: start) else { return }
            var rest: [NSEvent] = []
            for step in 1...steps {
                let fraction = CGFloat(step) / CGFloat(steps)
                let point = NSPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
                if let moved = event(.leftMouseDragged, at: point) { rest.append(moved) }
            }
            for _ in 0..<hold {
                if let moved = event(.leftMouseDragged, at: end) { rest.append(moved) }
            }
            if let up = event(.leftMouseUp, at: end) { rest.append(up) }
            HiddenWindows.nested {
                for moved in rest { NSApplication.shared.postEvent(moved, atStart: false) }
                window.sendEvent(down)
                // Whatever the press did not take must not be found later.
                while let left = NSApplication.shared.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: nil,
                                                                 inMode: .default, dequeue: true) {
                    window.sendEvent(left)
                }
            }
        }

        /// Points in a row of a file table: on the icon, on the written name, beside the name in its column.
        private func points(inRow row: Int, of table: NSTableView, nameColumn: Int) throws -> (icon: NSPoint, name: NSPoint, beside: NSPoint) {
            let cell = try #require(table.view(atColumn: nameColumn, row: row, makeIfNecessary: true) as? FileNameCellView)
            cell.layoutSubtreeIfNeeded()
            let icon = cell.iconView.convert(cell.iconView.bounds, to: table)
            let name = FileTables.writtenName(of: cell, in: table)
            let column = table.rect(ofColumn: nameColumn)
            let beside = NSPoint(x: min(name.maxX + 30, column.maxX - 4), y: table.rect(ofRow: row).midY)
            #expect(beside.x > name.maxX + 4, "no room beside the name: \(name) in \(column)")
            return (NSPoint(x: icon.midX, y: icon.midY), NSPoint(x: name.midX, y: name.midY), beside)
        }

        private func nameColumn(of outline: NSOutlineView) -> Int {
            outline.outlineTableColumn.map { outline.column(withIdentifier: $0.identifier) } ?? 0
        }

        /// A column other than Name that is shown (some of the list's columns are hidden, with no width).
        private func otherColumn(of outline: NSOutlineView) throws -> Int {
            let name = nameColumn(of: outline)
            return try #require((0..<outline.numberOfColumns).last { $0 != name && outline.rect(ofColumn: $0).width > 40 })
        }

        @Test func theListPicksRowsUpByTheirIconOrNameOnly() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try ViewRigs.list(world(12))
            await show(rig)
            let outline = rig.content.outline
            try #require(outline.numberOfRows == 12 && outline.numberOfColumns > 1)
            let name = nameColumn(of: outline)
            let at = try points(inRow: 3, of: outline, nameColumn: name)
            let other = outline.rect(ofColumn: try otherColumn(of: outline))
            let rows = IndexSet(integer: 3)
            #expect(outline.canDragRows(with: rows, at: at.icon))
            #expect(outline.canDragRows(with: rows, at: at.name))
            #expect(!outline.canDragRows(with: rows, at: at.beside))
            #expect(!outline.canDragRows(with: rows, at: NSPoint(x: other.midX, y: outline.rect(ofRow: 3).midY)))
            let below = NSPoint(x: outline.bounds.midX, y: outline.rect(ofRow: 11).maxY + 30)
            #expect(!outline.canDragRows(with: rows, at: below))
        }

        @Test func dragsBesideTheNamesSelectTheRowsTheyCross() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try ViewRigs.list(world(12))
            await show(rig)
            let outline = rig.content.outline
            let name = nameColumn(of: outline)
            let other = try otherColumn(of: outline)
            let start = try points(inRow: 2, of: outline, nameColumn: name)
            let end = try points(inRow: 6, of: outline, nameColumn: name)
            // Beside the name, and in another column: straight down, and down and to the side.
            let column = outline.rect(ofColumn: other)
            let paths = [(start.beside, end.beside),
                         (NSPoint(x: column.midX, y: start.beside.y), NSPoint(x: column.midX - 40, y: end.beside.y))]
            for (from, to) in paths {
                outline.deselectAll(nil)
                // (Were the press one that picks rows up, the drag would leave the window: never sent.)
                try #require(!outline.canDragRows(with: IndexSet(integer: 2), at: from))
                Self.drag(in: outline, from: from, to: to)
                #expect(outline.selectedRowIndexes == IndexSet(2...6), "from \(from): \(Array(outline.selectedRowIndexes))")
            }
            // Upwards, from beside the sixth name to the second.
            outline.deselectAll(nil)
            Self.drag(in: outline, from: end.beside, to: start.beside)
            #expect(outline.selectedRowIndexes == IndexSet(2...6), "\(Array(outline.selectedRowIndexes))")
            // The view reports the selection to the window as after a click.
            #expect(rig.content.summary.selectedCount == 5)
        }

        @Test func aDragPastTheBottomOfTheListScrollsItOnAndSelectsOn() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try ViewRigs.list(world(300))
            await show(rig)
            let outline = rig.content.outline
            let name = nameColumn(of: outline)
            let visible = outline.rows(in: outline.visibleRect)
            let lastVisible = visible.location + visible.length - 1
            try #require(lastVisible < 200)
            let start = try points(inRow: 1, of: outline, nameColumn: name).beside
            // Below the list's visible part, held there.
            let outside = NSPoint(x: start.x, y: outline.visibleRect.maxY + 30)
            Self.drag(in: outline, from: start, to: outside, hold: 40)
            let selected = outline.selectedRowIndexes
            #expect(selected.first == 1)
            #expect((selected.last ?? 0) > lastVisible, "last visible \(lastVisible), selected up to \(selected.last ?? -1)")
            #expect(outline.visibleRect.minY > 0)
        }

        @Test func aColumnPicksRowsUpByTheirIconOrNameAndSelectsByDraggingElsewhere() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try ViewRigs.columns(world(12))
            await show(rig)
            let table = rig.content.panes[0].table
            try #require(table.numberOfRows == 12)
            let start = try points(inRow: 2, of: table, nameColumn: 0)
            let end = try points(inRow: 6, of: table, nameColumn: 0)
            let rows = IndexSet(integer: 2)
            #expect(table.canDragRows(with: rows, at: start.icon))
            #expect(table.canDragRows(with: rows, at: start.name))
            #expect(!table.canDragRows(with: rows, at: start.beside))
            table.deselectAll(nil)
            try #require(!table.canDragRows(with: rows, at: start.beside))
            Self.drag(in: table, from: start.beside, to: end.beside)
            #expect(table.selectedRowIndexes == IndexSet(2...6), "\(Array(table.selectedRowIndexes))")
        }

        /// A selection is picked up by any part of one of its rows, as in Finder, whose list and columns
        /// leave a press on a selected row to the system's table (which drags from anywhere in a row): rows
        /// selected by dragging beside their names are then dragged out from beside a name, where the
        /// selecting began. Only on a row that is not selected does such a press start a new selection.
        @Test func aSelectionIsPickedUpByAnyPartOfItsRows() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try ViewRigs.list(world(12))
            await show(rig)
            let outline = rig.content.outline
            let name = nameColumn(of: outline)
            let other = outline.rect(ofColumn: try otherColumn(of: outline))
            let start = try points(inRow: 2, of: outline, nameColumn: name)
            Self.drag(in: outline, from: start.beside, to: try points(inRow: 6, of: outline, nameColumn: name).beside)
            try #require(outline.selectedRowIndexes == IndexSet(2...6))
            let selection = outline.selectedRowIndexes
            let inside = try points(inRow: 4, of: outline, nameColumn: name)
            #expect(outline.canDragRows(with: selection, at: inside.beside))
            #expect(outline.canDragRows(with: selection, at: NSPoint(x: other.midX, y: outline.rect(ofRow: 4).midY)))
            #expect(outline.canDragRows(with: selection, at: inside.name))
            let outside = try points(inRow: 8, of: outline, nameColumn: name)
            #expect(!outline.canDragRows(with: IndexSet(integer: 8), at: outside.beside))
            #expect(outline.canDragRows(with: IndexSet(integer: 8), at: outside.icon))

            let columns = try ViewRigs.columns(world(12))
            await show(columns)
            let table = columns.content.panes[0].table
            let first = try points(inRow: 2, of: table, nameColumn: 0)
            Self.drag(in: table, from: first.beside, to: try points(inRow: 6, of: table, nameColumn: 0).beside)
            try #require(table.selectedRowIndexes == IndexSet(2...6))
            #expect(table.canDragRows(with: table.selectedRowIndexes, at: try points(inRow: 4, of: table, nameColumn: 0).beside))
            #expect(!table.canDragRows(with: IndexSet(integer: 8), at: try points(inRow: 8, of: table, nameColumn: 0).beside))
        }

        /// Rows of files that give nothing to be dragged: a press that picks rows up asks for them, finds none
        /// and drags nothing out of the window. The rows it was asked for are noted.
        private final class NothingToDrag: NSObject, NSTableViewDataSource, NSTableViewDelegate {
            let items = Fixtures.many(12, in: DragSelectTests.folder)
            let metrics = FileRowMetrics(textSize: 13, kind: .column)
            var asked: [Int] = []

            func numberOfRows(in tableView: NSTableView) -> Int { items.count }

            func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
                let cell = FileNameCellView(frame: .zero)
                cell.show(items[row], metrics: metrics, showsFolderArrow: true, icons: FakeIcons(), tagColors: FakeTagColors())
                return cell
            }

            func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
                asked.append(row)
                return nil
            }
        }

        /// A press beside the name of a selected row goes by the keys held when it is made, which AppKit's
        /// own tracking of the press asks the table about: alone it picks the selected rows up; with Command it
        /// adds rows and takes them away by dragging, as on any other row.
        @Test func aPressBesideASelectedNameGoesByTheKeysHeld() async throws {
            defer { HiddenWindows.closeAll() }
            let source = NothingToDrag()
            let size = NSSize(width: 500, height: 400)
            let window = KeyLookingWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
                                          backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let table = FileTableView()
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
            column.width = size.width - 40
            table.addTableColumn(column)
            table.headerView = nil
            FileTables.configure(table, metrics: source.metrics)
            table.dataSource = source
            table.delegate = source
            let scroll = NSScrollView(frame: NSRect(origin: .zero, size: size))
            scroll.documentView = table
            window.contentView = scroll
            try HiddenWindows.show(window, .offDisplay)
            table.reloadData()
            scroll.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let beside = try points(inRow: 5, of: table, nameColumn: 0).beside
            let below = NSPoint(x: beside.x, y: table.rect(ofRow: 9).midY)
            for (keys, picksUp) in [(NSEvent.ModifierFlags(), true), (NSEvent.ModifierFlags.command, false)] {
                table.selectRowIndexes(IndexSet([2, 5]), byExtendingSelection: false)
                source.asked = []
                Self.drag(in: table, from: beside, to: below, modifiers: keys)
                #expect(!source.asked.isEmpty == picksUp, "keys \(keys.rawValue): asked for rows \(source.asked)")
            }
        }
    }
}
