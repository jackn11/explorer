import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

/// The dividers between column panes.
extension UITests {
    @Suite struct ColumnViewResizeTests {
        private typealias Rig = ViewRig<ColumnStripViewController>

        private func makeRig() async throws -> Rig {
            let world = TestWorld()
            Fixtures.tree(in: world)
            world.sources.folders[Fixtures.folder("/fixtures/root")]?.append(
                .fixture("/fixtures/root/a file with quite a long name that does not fit a narrow column.txt", tags: ["Red", "Blue"], file: 8))
            let rig = try ViewRigs.columns(world, size: NSSize(width: 1100, height: 400))
            rig.content.show(Fixtures.place("/fixtures/root/Alpha/Inner"), selecting: [])
            _ = await HiddenWindows.waitUntil { rig.content.summary.state == .loaded }
            rig.display()
            return rig
        }

        private func widths(_ rig: Rig) -> [CGFloat] { rig.content.panes.map(\.view.frame.width) }
        private func origins(_ rig: Rig) -> [CGFloat] { rig.content.panes.map(\.view.frame.minX) }

        private func dragDivider(of pane: ColumnPane, by delta: CGFloat, modifiers: NSEvent.ModifierFlags = []) {
            let handle = pane.resizeHandle
            let start = NSPoint(x: handle.bounds.midX, y: handle.bounds.midY)
            ViewEvents.drag(handle, from: start, to: NSPoint(x: start.x + delta, y: start.y), modifiers: modifiers)
        }

        @Test func newPanesStartAtTheWidthInTheSettings() async throws {
            defer { HiddenWindows.closeAll() }
            var settings = BrowserSettings()
            settings.columnWidth = 310
            let world = TestWorld(settings: settings)
            Fixtures.tree(in: world)
            let rig = try ViewRigs.columns(world, size: NSSize(width: 1100, height: 400))
            rig.content.show(Fixtures.place("/fixtures/root/Alpha"), selecting: [])
            _ = await HiddenWindows.waitUntil { rig.content.summary.state == .loaded }
            rig.display()
            #expect(widths(rig) == [310, 310])
            HiddenWindows.click(rig.content.panes[1].table, at: rig.content.panes[1].table.center(ofRow: 0))
            rig.display()
            #expect(widths(rig) == [310, 310, 310])
            // The divider sits on the pane's right edge, over the table's edge, full height.
            let pane = rig.content.panes[0]
            #expect(pane.resizeHandle.frame.maxX == pane.view.bounds.maxX)
            #expect(pane.resizeHandle.frame.height == pane.view.bounds.height)
            #expect(pane.scrollView.frame.maxX == pane.view.bounds.maxX - 1)
            // The table's one column fills the pane.
            #expect(abs(pane.table.frame.width - pane.scrollView.contentView.bounds.width) <= 1)
            #expect(pane.table.tableColumns[0].width > 250)
        }

        @Test func draggingADividerChangesThatPanesWidthOnly() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try await makeRig()
            #expect(widths(rig) == [245, 245, 245])
            dragDivider(of: rig.content.panes[1], by: 80)
            rig.display()
            #expect(widths(rig) == [245, 325, 245])
            // The panes after it move along; nothing overlaps.
            #expect(origins(rig) == [0, 245, 570])
            #expect(rig.content.scrollView.documentView?.frame.width == 815)
            // The table inside follows its pane.
            let pane = rig.content.panes[1]
            #expect(pane.scrollView.frame.width == 324)
            #expect(abs(pane.table.frame.width - pane.scrollView.contentView.bounds.width) <= 1)
            // Narrower again, and never narrower than the least a pane may be.
            dragDivider(of: rig.content.panes[1], by: -30)
            #expect(widths(rig) == [245, 295, 245])
            dragDivider(of: rig.content.panes[0], by: -500)
            #expect(widths(rig) == [ColumnPane.minimumWidth, 295, 245])
            #expect(ColumnPane.minimumWidth == 120)
            // Dragging a divider is not browsing, and the setting for new columns is left alone.
            #expect(rig.spy.moves.isEmpty)
            #expect(rig.world.settings.current.columnWidth == 245)
            #expect(rig.content.panes.map { $0.selectedItems.map(\.name) } == [["Alpha"], ["Inner"], []])
        }

        @Test func optionDraggingADividerGivesEveryPaneThatWidthAndNewPanesToo() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try await makeRig()
            dragDivider(of: rig.content.panes[1], by: -45, modifiers: [.option])
            rig.display()
            #expect(widths(rig) == [200, 200, 200])
            #expect(origins(rig) == [0, 200, 400])
            #expect(rig.world.settings.current.columnWidth == 200)
            // A pane opened afterwards starts at that width.
            HiddenWindows.click(rig.content.panes[2].table, at: rig.content.panes[2].table.center(ofRow: 0))
            #expect(widths(rig) == [200, 200, 200, 200])
        }

        @Test func doubleClickingADividerFitsThePaneToItsWidestName() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try await makeRig()
            let first = rig.content.panes[0]
            let handle = first.resizeHandle
            HiddenWindows.click(handle, at: NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), clickCount: 2)
            rig.display()
            let fitted = widths(rig)
            #expect(fitted[0] > 400)
            #expect(fitted[1] == 245 && fitted[2] == 245)
            // Fitted means: the widest name is shown whole, and not much room is left over.
            let longRow = try #require(first.list.items.firstIndex { $0.name.hasPrefix("a file with quite") })
            let cell = try #require(first.table.view(atColumn: 0, row: longRow, makeIfNecessary: true) as? FileNameCellView)
            cell.layoutSubtreeIfNeeded()
            let needed = cell.nameField.cell?.cellSize.width ?? .infinity
            #expect(cell.nameField.frame.width >= needed)
            #expect(cell.nameField.frame.width <= needed + 8)
            // The marks still have their room.
            #expect(cell.tagDots.colors.count == 2)
            #expect(cell.nameField.frame.maxX <= cell.tagDots.frame.minX)

            // A pane of short names shrinks to them, but not below the least width.
            let third = rig.content.panes[2]
            HiddenWindows.click(third.resizeHandle, at: NSPoint(x: 3, y: 20), clickCount: 2)
            #expect(widths(rig)[2] >= ColumnPane.minimumWidth)
            #expect(widths(rig)[2] < 160, "\(widths(rig))")
            #expect(widths(rig)[0] == fitted[0])
        }

        /// Finder's "Resize columns to fit filenames" (View Options): switched on, every column takes the
        /// width its longest name needs, and so does a column that fills later; switched off, the columns
        /// stay as they are.
        @Test func withResizeToFitOnEveryColumnIsAsWideAsItsNamesNeed() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try await makeRig()
            let before = widths(rig)
            let fitted = rig.content.panes.map { min($0.widthToFitNames(), ColumnStripViewController.widestFittedColumn) }
            #expect(before != fitted)
            rig.world.settings.update { $0.columnResizesToFitNames = true }
            rig.display()
            #expect(widths(rig) == fitted)
            // The long name's column is wider than the others, and no column is wider than the most a
            // column is made by itself.
            #expect(widths(rig)[0] > widths(rig)[1])
            #expect(widths(rig).allSatisfy { $0 <= ColumnStripViewController.widestFittedColumn })
            // A longer name arrives in a column: the column follows.
            let alpha = try #require(rig.world.sources.latest(for: Fixtures.place("/fixtures/root/Alpha")))
            let narrow = widths(rig)[1]
            alpha.send(.added([.fixture("/fixtures/root/Alpha/minutes of the meeting in March.txt", file: 90)]))
            #expect(await HiddenWindows.waitUntil { self.widths(rig)[1] > narrow })
            // Switched off: nothing moves.
            let kept = widths(rig)
            rig.world.settings.update { $0.columnResizesToFitNames = false }
            alpha.send(.added([.fixture("/fixtures/root/Alpha/an even longer name than the minutes of the meeting had.txt", file: 91)]))
            _ = await HiddenWindows.waitUntil(0.5) { self.widths(rig) != kept }
            #expect(widths(rig) == kept)
        }

        @Test func optionDoubleClickingADividerFitsEveryPaneToItsOwnNames() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try await makeRig()
            let handle = rig.content.panes[1].resizeHandle
            HiddenWindows.click(handle, at: NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), clickCount: 2, modifiers: [.option])
            rig.display()
            let fitted = widths(rig)
            #expect(fitted[0] > 400)
            #expect(fitted[1] >= ColumnPane.minimumWidth && fitted[1] < 160, "\(fitted)")
            #expect(fitted[2] >= ColumnPane.minimumWidth && fitted[2] < 160, "\(fitted)")
            #expect(origins(rig) == [0, fitted[0], fitted[0] + fitted[1]])
            // Fitting is not a new width for columns to come.
            #expect(rig.world.settings.current.columnWidth == 245)
        }

        @Test func theWidestNameIsFoundAmongManyWithoutMeasuringThemAll() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            var many = Fixtures.many(5_000, in: "/fixtures/big")
            many.append(.fixture("/fixtures/big/the one name in this folder that is far longer than all of the others.txt", file: 77_777))
            world.sources.folders[Fixtures.folder("/fixtures/big")] = many
            world.places.roots = [Fixtures.folder("/fixtures/big")]
            let rig = try ViewRigs.columns(world)
            rig.content.show(Fixtures.place("/fixtures/big"), selecting: [])
            #expect(await HiddenWindows.waitUntil(10) { rig.content.summary == ContentSummary(state: .loaded, itemCount: 5_001, selectedCount: 0) })
            rig.display()
            let pane = rig.content.panes[0]
            let clock = ContinuousClock()
            let began = clock.now
            let width = pane.widthToFitNames()
            let took = clock.now - began
            print("fitting a pane of 5,001 names took \(took)")
            let text = ("the one name in this folder that is far longer than all of the others.txt" as NSString)
                .size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
            #expect(width > text + 40)
            #expect(width < text + 90)
            #expect(took < .milliseconds(500))
            // Under headings the column takes the same width for its names (it came out narrower by the
            // rows' insets: the first row is then a heading, which is as wide as the table).
            rig.content.group = .kind
            rig.display()
            #expect(pane.rowMap != nil)
            #expect(abs(pane.widthToFitNames() - width) <= 1, "\(pane.widthToFitNames()) under headings, \(width) without")
        }
    }
}
