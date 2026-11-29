import AppKit
import Testing
@testable import ExplorerApp
import ExplorerCore

/// A click on a file in a window that is not the active one. The file views take that very click, as
/// Finder's do: it selects the file while it brings the window forward. A click on empty space is left to
/// bring the window forward only, so that the selection stays.
///
/// The tests ask what AppKit asks. It makes the click the event being handled, finds the view under the
/// pointer and asks that view whether it takes the click (`acceptsFirstMouse`). Inside a row the view under
/// the pointer is a label or a picture, which says no, so a table that only answered for itself was never
/// asked: for this click the file views stand in for the plain parts of their rows. The window is never
/// sent the click itself (that would bring it forward).
extension UITests {
    @Suite struct FirstClickTests {
        /// What becomes of a click on `view` at `point` in a window that is not the active one: the view
        /// AppKit asks, its answer, and the event (as AppKit hands it on).
        private func firstClick(on view: NSView, at point: NSPoint) throws -> (asked: NSView?, taken: Bool, event: NSEvent) {
            let press = try #require(ViewEvents.mouse(.leftMouseDown, in: view, at: point))
            // The test windows say they are the active one (`KeyLookingWindow`); for this question, not.
            let window = try #require(view.window as? KeyLookingWindow)
            window.looksKey = false
            defer { window.looksKey = true }
            var asked: NSView?
            var taken = false
            var handled: NSEvent?
            HiddenWindows.nested {
                // Posted and taken off the queue again, the press is the event being handled.
                NSApplication.shared.postEvent(press, atStart: true)
                guard let current = NSApplication.shared.nextEvent(matching: .leftMouseDown, until: nil, inMode: .default, dequeue: true),
                      let content = window.contentView else { return }
                handled = current
                asked = (content.superview ?? content).hitTest(current.locationInWindow)
                taken = asked?.acceptsFirstMouse(for: current) ?? false
            }
            return (asked, taken, try #require(handled))
        }

        private func world() -> TestWorld {
            let world = TestWorld()
            Fixtures.tree(in: world)
            return world
        }

        private func show<Content: BrowserContentView>(_ rig: ViewRig<Content>, selecting urls: [URL] = []) async {
            rig.content.show(Fixtures.place("/fixtures/root"), selecting: urls)
            _ = await HiddenWindows.waitUntil { rig.content.summary.state != .loading }
            rig.display()
        }

        @Test func aColumnTakesTheFirstClickOnARowAndLeavesEmptySpaceToTheWindow() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try ViewRigs.columns(world())
            await show(rig)
            let table = rig.content.panes[0].table
            try #require(table.numberOfRows > 0)
            let cell = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? FileNameCellView)
            cell.layoutSubtreeIfNeeded()
            // On the name, on the icon and on the row beside both: the table is asked and takes the click.
            for (view, point) in [(cell.nameField as NSView, NSPoint(x: 4, y: cell.nameField.bounds.midY)),
                                  (cell.iconView as NSView, NSPoint(x: cell.iconView.bounds.midX, y: cell.iconView.bounds.midY)),
                                  (table as NSView, NSPoint(x: table.rect(ofRow: 0).maxX - 30, y: table.rect(ofRow: 0).midY))] {
                let click = try firstClick(on: view, at: point)
                #expect(click.asked === table, "asked: \(String(describing: click.asked))")
                #expect(click.taken)
                #expect(table.isFirstClick(click.event))
            }
            // Under the last row: the click only brings the window forward.
            let below = NSPoint(x: table.bounds.midX, y: table.rect(ofRow: table.numberOfRows - 1).maxY + 40)
            #expect(!(try firstClick(on: table, at: below)).taken)
            #expect(!table.acceptsFirstMouse(for: nil))
        }

        @Test func theListTakesTheFirstClickOnARowAndLeavesEmptySpaceToTheWindow() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try ViewRigs.list(world())
            await show(rig)
            let outline = rig.content.outline
            try #require(outline.numberOfRows > 0 && outline.numberOfColumns > 1)
            let name = try #require(outline.view(atColumn: 0, row: 0, makeIfNecessary: true) as? FileNameCellView)
            let other = try #require(outline.view(atColumn: 1, row: 0, makeIfNecessary: true))
            name.layoutSubtreeIfNeeded()
            for (view, point) in [(name.nameField as NSView, NSPoint(x: 4, y: name.nameField.bounds.midY)),
                                  (other, NSPoint(x: other.bounds.midX, y: other.bounds.midY))] {
                let click = try firstClick(on: view, at: point)
                #expect(click.asked === outline, "asked: \(String(describing: click.asked))")
                #expect(click.taken)
            }
            let below = NSPoint(x: outline.bounds.midX, y: outline.rect(ofRow: outline.numberOfRows - 1).maxY + 40)
            #expect(!(try firstClick(on: outline, at: below)).taken)
            #expect(!outline.acceptsFirstMouse(for: nil))
        }

        /// A folder's triangle is a button: it keeps its own click, as it does at every other time.
        @Test func aTriangleInTheListKeepsItsOwnClick() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try ViewRigs.list(world())
            await show(rig)
            let outline = rig.content.outline
            let row = try #require((0..<outline.numberOfRows).first { outline.isExpandable(outline.item(atRow: $0)) })
            let rowView = try #require(outline.rowView(atRow: row, makeIfNecessary: true))
            let triangle = try #require(rowView.subviews.compactMap { $0 as? NSButton }.first { $0.identifier == NSOutlineView.disclosureButtonIdentifier })
            let click = try firstClick(on: triangle, at: NSPoint(x: triangle.bounds.midX, y: triangle.bounds.midY))
            #expect(click.asked === triangle || click.asked?.isDescendant(of: triangle) == true, "asked: \(String(describing: click.asked))")
        }

        @Test func theIconViewTakesTheFirstClickOnAnItemAndLeavesEmptySpaceToTheWindow() async throws {
            defer { HiddenWindows.closeAll() }
            let world = world()
            let rig = try ViewRigs.make(IconViewController(services: world.services), in: world, size: NSSize(width: 700, height: 480))
            await show(rig)
            let collection = rig.content.collection
            try #require(collection.numberOfItems(inSection: 0) > 0)
            let first = collection.frameForItem(at: 0)
            // On the picture (the middle of the item) and on the name under it.
            for point in [NSPoint(x: first.midX, y: first.minY + first.height * 0.35), NSPoint(x: first.midX, y: first.maxY - 8)] {
                let click = try firstClick(on: collection, at: point)
                #expect(click.asked === collection, "asked: \(String(describing: click.asked))")
                #expect(click.taken == (collection.indexPathForItem(at: point) != nil))
            }
            #expect((try firstClick(on: collection, at: NSPoint(x: first.midX, y: first.minY + first.height * 0.35))).taken)
            // Under every item, at the view's right edge: nothing is there.
            let last = collection.frameForItem(at: collection.numberOfItems(inSection: 0) - 1)
            let empty = NSPoint(x: collection.bounds.maxX - 4, y: last.maxY + 60)
            #expect(collection.indexPathForItem(at: empty) == nil)
            #expect(!(try firstClick(on: collection, at: empty)).taken)
            #expect(!collection.acceptsFirstMouse(for: nil))
        }

        /// At every other time the view under the pointer is the one AppKit finds: a view stands in only for
        /// a press of the main button on its own window while that window is not the one with the keyboard,
        /// and never for a button or for text that is being typed into.
        @Test func aViewStandsInOnlyForTheClickThatBringsItsWindowForward() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try ViewRigs.columns(world())
            await show(rig)
            let table = rig.content.panes[0].table
            let cell = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? FileNameCellView)
            let label = cell.nameField
            let at = NSPoint(x: 4, y: label.bounds.midY)
            let press = try #require(ViewEvents.mouse(.leftMouseDown, in: label, at: at))
            let release = try #require(ViewEvents.mouse(.leftMouseUp, in: label, at: at))
            let secondary = try #require(ViewEvents.mouse(.rightMouseDown, in: label, at: at))
            #expect(FileTables.viewAnswering(for: label, in: table, event: press, windowIsKey: false) === table)
            #expect(FileTables.viewAnswering(for: label, in: table, event: press, windowIsKey: true) === label)
            #expect(FileTables.viewAnswering(for: label, in: table, event: release, windowIsKey: false) === label)
            #expect(FileTables.viewAnswering(for: label, in: table, event: secondary, windowIsKey: false) === label)
            #expect(FileTables.viewAnswering(for: label, in: table, event: nil, windowIsKey: false) === label)
            #expect(FileTables.viewAnswering(for: nil, in: table, event: press, windowIsKey: false) == nil)
            #expect(FileTables.viewAnswering(for: table, in: table, event: press, windowIsKey: false) === table)
            // A press on another window is none of this table's.
            let elsewhere = try ViewRigs.columns(world())
            await show(elsewhere)
            let other = elsewhere.content.panes[0].table
            let pressElsewhere = try #require(ViewEvents.mouse(.leftMouseDown, in: other, at: other.center(ofRow: 0)))
            #expect(FileTables.viewAnswering(for: label, in: table, event: pressElsewhere, windowIsKey: false) === label)
            // A button, and a name that is being typed.
            let button = NSButton(title: "Open", target: nil, action: nil)
            #expect(FileTables.viewAnswering(for: button, in: table, event: press, windowIsKey: false) === button)
            let typed = NSTextField(string: "name")
            #expect(FileTables.viewAnswering(for: typed, in: table, event: press, windowIsKey: false) === typed)
            #expect(FileTables.viewAnswering(for: NSTextView(), in: table, event: press, windowIsKey: false) is NSTextView)
        }

        /// The click itself, handed over: it selects the row it lands on, in a column and in the list. The
        /// window has not become the active one by then, and a table by itself ignores a plain click in a
        /// window that is not; for the length of this click the window says that it is.
        @Test func theClickThatBringsTheWindowForwardSelectsTheRowItLandsOn() async throws {
            defer { HiddenWindows.closeAll() }
            let columns = try ViewRigs.columns(world())
            await show(columns)
            let list = try ViewRigs.list(world())
            await show(list)
            for table in [columns.content.panes[0].table as NSTableView, list.content.outline as NSTableView] {
                let window = try #require(table.window as? KeyLookingWindow)
                try #require(table.numberOfRows > 1 && table.selectedRowIndexes.isEmpty)
                let cell = try #require(table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? FileNameCellView)
                cell.layoutSubtreeIfNeeded()
                let onName = NSPoint(x: 6, y: cell.nameField.bounds.midY)
                let click = try firstClick(on: cell.nameField, at: onName)
                try #require(click.asked === table && click.taken)
                // Handed over while the window still is not the active one.
                window.looksKey = false
                defer { window.looksKey = true }
                #expect(!window.isKeyWindow)
                HiddenWindows.nested {
                    if let up = ViewEvents.mouse(.leftMouseUp, in: cell.nameField, at: onName) { NSApplication.shared.postEvent(up, atStart: false) }
                    table.mouseDown(with: click.event)
                    while NSApplication.shared.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true) != nil {}
                }
                #expect(table.selectedRowIndexes == IndexSet(integer: 1), "selected: \(Array(table.selectedRowIndexes))")
                // Afterwards the window answers for itself again.
                #expect(!window.isKeyWindow)
                #expect(!window.isTakingFirstClick)
            }
        }

        /// A click on the name of the selected row starts a rename a moment later. The click that brings
        /// the window forward does not, though it lands on the same spot: it only selects.
        @Test func theClickThatBringsTheWindowForwardNeverStartsARename() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try ViewRigs.list(world())
            await show(rig, selecting: [URL(fileURLWithPath: "/fixtures/root/notes.txt")])
            rig.content.focus()
            rig.display()
            let outline = rig.content.outline
            try #require(outline.numberOfSelectedRows == 1)
            let cell = try #require(outline.view(atColumn: 0, row: outline.selectedRow, makeIfNecessary: true) as? FileNameCellView)
            cell.layoutSubtreeIfNeeded()
            let onName = NSPoint(x: 6, y: cell.nameField.bounds.midY)

            // An ordinary click on the name: the one that may end in a rename.
            let ordinary = try #require(ViewEvents.mouse(.leftMouseDown, in: cell.nameField, at: onName))
            #expect(!outline.isFirstClick(ordinary))
            #expect(FileTables.mayStartRename(in: outline, event: ordinary, nameColumn: 0, broughtWindowForward: outline.isFirstClick(ordinary)))

            // The same spot, clicked while the window is not the active one: the outline is asked, takes the
            // click and knows it again when it is handed over.
            let click = try firstClick(on: cell.nameField, at: onName)
            #expect(click.asked === outline && click.taken)
            let first = click.event
            #expect(outline.isFirstClick(first))
            #expect(!FileTables.mayStartRename(in: outline, event: first, nameColumn: 0, broughtWindowForward: outline.isFirstClick(first)))
            // Handed over, it is forgotten: the next click on the name is an ordinary one again.
            HiddenWindows.nested {
                if let up = ViewEvents.mouse(.leftMouseUp, in: cell.nameField, at: onName) { NSApplication.shared.postEvent(up, atStart: false) }
                outline.mouseDown(with: first)
                while NSApplication.shared.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true) != nil {}
            }
            #expect(!outline.slowClick.isWaiting)
            outline.slowClick.cancel()
            #expect(!outline.isFirstClick(first))
            #expect(outline.selectedRowIndexes.count == 1)
        }
    }
}
