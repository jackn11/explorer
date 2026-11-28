import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

/// Column view while things change on disk: rows coming and going, folders removed, renamed and moved.
extension UITests {
    @Suite struct ColumnViewLiveTests {
        private typealias Rig = ViewRig<ColumnStripViewController>

        private func makeRig(size: NSSize = NSSize(width: 900, height: 320)) throws -> Rig {
            let world = TestWorld()
            Fixtures.tree(in: world)
            return try ViewRigs.columns(world, size: size)
        }

        private func show(_ rig: Rig, _ path: String, selecting urls: [URL] = []) async {
            rig.content.show(Fixtures.place(path), selecting: urls)
            _ = await HiddenWindows.waitUntil { rig.content.summary.state != .loading }
            rig.display()
        }

        private func places(_ rig: Rig) -> [String] {
            rig.content.panes.map { $0.folderURL?.path ?? "(not a folder)" }
        }

        private func selection(_ rig: Rig) -> [[String]] {
            rig.content.panes.map { $0.selectedItems.map(\.name) }
        }

        private func source(_ rig: Rig, _ path: String) throws -> FakeItemSource {
            try #require(rig.world.sources.latest(for: Fixtures.place(path)))
        }

        // MARK: Rows

        @Test func aRowInsertedAboveTheSelectedFolderLeavesTheLaterPanesAsTheyAre() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            // A second pane long enough to scroll, with something selected far down in it.
            let many = Fixtures.many(300, in: "/fixtures/root/Beta")
            rig.world.sources.folders[Fixtures.folder("/fixtures/root/Beta")] = many
            rig.world.sources.folders[many[250].url] = [.fixture(many[250].url.path + "/inside.txt")]
            await show(rig, many[250].url.path)
            #expect(places(rig) == ["/fixtures/root", "/fixtures/root/Beta", many[250].url.path])
            #expect(selection(rig) == [["Beta"], [many[250].name], []])
            rig.display()
            let panesBefore = rig.content.panes
            let second = panesBefore[1]
            let third = panesBefore[2]
            HiddenWindows.click(third.table, at: third.table.center(ofRow: 0))
            let offsetBefore = second.scrollView.contentView.bounds.origin
            #expect(offsetBefore.y > 1000)
            let widthsBefore = panesBefore.map(\.view.frame)
            let movesBefore = rig.spy.moves.count

            // A file appears in the first pane, above the selected folder.
            try source(rig, "/fixtures/root").send(.added([.fixture("/fixtures/root/Aardvark.txt", file: 99)]))
            rig.display()
            let first = rig.content.panes[0]
            #expect(first.table.visibleNames() == ["Aardvark.txt", "Alpha", "Beta", "Empty", "notes.txt", "zebra.pdf"])
            // The first pane kept its selection (now one row further down)...
            #expect(first.selectedItems.map(\.name) == ["Beta"])
            #expect(first.table.selectedRowIndexes == IndexSet(integer: 2))
            // ...and the others are the same panes, with the same selection, scrolled to the same place.
            #expect(rig.content.panes.count == 3)
            #expect(rig.content.panes[1] === second)
            #expect(rig.content.panes[2] === third)
            #expect(selection(rig) == [["Beta"], [many[250].name], ["inside.txt"]])
            #expect(second.scrollView.contentView.bounds.origin == offsetBefore)
            #expect(rig.content.panes.map(\.view.frame) == widthsBefore)
            #expect(rig.spy.moves.count == movesBefore)
            #expect(rig.content.location == .folder(many[250].url))
            // No pane was asked to list again.
            #expect(rig.world.sources.made.count == 3)
            #expect(rig.world.sources.made.allSatisfy { $0.source.starts == 1 && $0.source.isRunning })
        }

        @Test func rowsComingAndGoingAboveKeepWhatIsOnScreenInPlace() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let many = Fixtures.many(300, in: "/fixtures/big")
            rig.world.sources.folders[Fixtures.folder("/fixtures/big")] = many
            rig.world.places.roots = [Fixtures.folder("/fixtures/big")]
            await show(rig, "/fixtures/big")
            let pane = rig.content.panes[0]
            pane.table.scrollRowToVisible(200)
            rig.content.select([many[191].url, many[195].url])
            rig.display()
            let source = try source(rig, "/fixtures/big")
            func topName() -> String? { pane.table.visibleNames().first }
            let top = try #require(topName())
            let topRowBefore = pane.table.rows(in: pane.table.visibleRect).location

            // One row above what is shown, and one below.
            source.send(.added([.fixture("/fixtures/big/an early file.txt", file: 1001), .fixture("/fixtures/big/zz last.txt", file: 1002)]))
            rig.display()
            #expect(topName() == top)
            #expect(pane.table.rows(in: pane.table.visibleRect).location == topRowBefore + 1)
            #expect(pane.selectedItems.map(\.name) == [many[191].name, many[195].name])
            // Rows above go away.
            source.send(.removed([many[3].url, many[4].url, many[5].url, URL(fileURLWithPath: "/fixtures/big/an early file.txt")]))
            rig.display()
            #expect(topName() == top)
            #expect(pane.table.rows(in: pane.table.visibleRect).location == topRowBefore - 3)
            #expect(pane.selectedItems.map(\.name) == [many[191].name, many[195].name])
            // A row that changes where it is: reloaded in place, selection and position untouched.
            var changed = many[191]
            changed.size = 123_456
            source.send(.updated([changed]))
            rig.display()
            #expect(topName() == top)
            #expect(pane.selectedItems.first?.size == 123_456)
            #expect(pane.selectedItems.map(\.name) == [many[191].name, many[195].name])
            #expect(rig.content.summary == ContentSummary(state: .loaded, itemCount: 298, selectedCount: 2))
            #expect(rig.spy.moves.isEmpty)
        }

        @Test func aBurstOfManyChangesReloadsThePaneAndPutsSelectionAndPositionBack() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let many = Fixtures.many(300, in: "/fixtures/big")
            rig.world.sources.folders[Fixtures.folder("/fixtures/big")] = many
            rig.world.places.roots = [Fixtures.folder("/fixtures/big")]
            await show(rig, "/fixtures/big")
            let pane = rig.content.panes[0]
            pane.table.scrollRowToVisible(220)
            rig.content.select([many[205].url, many[215].url])
            rig.display()
            let source = try source(rig, "/fixtures/big")
            let top = try #require(pane.table.visibleNames().first)
            let selectionChanges = rig.spy.selectionChanges

            // 100 files appear at once, all sorting before everything else.
            let burst = (0..<100).map { FileItem.fixture("/fixtures/big/a new file \($0).txt", file: UInt64(5000 + $0)) }
            source.send(.added(burst))
            #expect(await HiddenWindows.waitUntil { rig.content.summary.itemCount == 400 })
            rig.display()
            #expect(pane.table.numberOfRows == 400)
            #expect(pane.table.visibleNames().first == top)
            #expect(pane.selectedItems.map(\.name) == [many[205].name, many[215].name])
            #expect(pane.table.selectedRowIndexes == IndexSet([305, 315]))
            // The same items are selected as before: nothing to tell the window about the selection.
            #expect(rig.spy.selectionChanges == selectionChanges)

            // A selected file is renamed while a hundred others go, all in one change: it is found again
            // by what it is, not by its URL. (The list folds what arrives while it is busy sorting a large
            // batch into one change, so a large batch goes first.)
            let filler = (0..<1500).map { FileItem.fixture("/fixtures/big/zz filler \($0).txt", file: UInt64(9000 + $0)) }
            let renamed = FileItem.fixture("/fixtures/big/item 000215 renamed.dat", size: 99, file: many[215].identity?.file)
            source.send(.added(filler))
            source.send(.removed(burst.map(\.url) + [many[215].url]))
            source.send(.added([renamed]))
            #expect(await HiddenWindows.waitUntil { rig.content.summary.itemCount == 1800 })
            rig.display()
            #expect(pane.table.visibleNames().first == top)
            #expect(pane.selectedItems.map(\.name) == [many[205].name, "item 000215 renamed.dat"])
            #expect(rig.spy.moves.isEmpty)
        }

        // MARK: Folders going away

        @Test func theSelectedFolderRemovedDropsItsPanesAndReportsTheNewPlace() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root/Alpha/Inner")
            let alphaSource = try source(rig, "/fixtures/root/Alpha")
            let innerSource = try source(rig, "/fixtures/root/Alpha/Inner")
            #expect(places(rig).count == 3)
            try source(rig, "/fixtures/root").send(.removed([Fixtures.folder("/fixtures/root/Alpha")]))
            #expect(places(rig) == ["/fixtures/root"])
            #expect(selection(rig) == [[]])
            #expect(rig.content.location == Fixtures.place("/fixtures/root"))
            #expect(rig.spy.moves.count == 1)
            #expect(rig.spy.moves.last?.location == Fixtures.place("/fixtures/root"))
            // Nobody browsed there: the folder shown is gone.
            #expect(rig.spy.moves.last?.reason == .relocated)
            #expect(!alphaSource.isRunning)
            #expect(!innerSource.isRunning)
            #expect(rig.content.selectedItems.isEmpty)
            #expect(rig.content.summary == ContentSummary(state: .loaded, itemCount: 4, selectedCount: 0))
            rig.display()
            #expect(rig.content.panes[0].table.visibleNames() == ["Beta", "Empty", "notes.txt", "zebra.pdf"])
        }

        @Test func aFolderThatVanishesIsDroppedWithThePanesAfterIt() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root/Alpha/Inner")
            // The folder's own listing notices first: it was there and now there is nothing at its path.
            let gone = Fixtures.folder("/fixtures/root/Alpha")
            try source(rig, "/fixtures/root/Alpha").send(.failed(.notFound(gone)))
            #expect(places(rig) == ["/fixtures/root"])
            #expect(rig.content.location == Fixtures.place("/fixtures/root"))
            #expect(rig.spy.moves.last?.location == Fixtures.place("/fixtures/root"))
            #expect(rig.spy.moves.last?.reason == .relocated)
            // Then the pane before it hears that the row is gone: nothing further happens.
            let moves = rig.spy.moves.count
            try source(rig, "/fixtures/root").send(.removed([gone]))
            #expect(places(rig) == ["/fixtures/root"])
            #expect(rig.spy.moves.count == moves)
            #expect(rig.content.selectedItems.isEmpty)
        }

        @Test func aFileRemovedWhileItIsPreviewedTakesThePreviewWithIt() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root", selecting: [URL(fileURLWithPath: "/fixtures/root/notes.txt")])
            let preview = try #require(rig.world.components.previews.first)
            #expect(preview.shown.last?.map(\.name) == ["notes.txt"])
            // It changes: the preview shows the new state of it.
            var bigger = FileItem.fixture("/fixtures/root/notes.txt", size: 9_000, kind: "Plain Text Document", file: 4)
            bigger.modified = Date(timeIntervalSince1970: 1_700_000_000)
            try source(rig, "/fixtures/root").send(.updated([bigger]))
            #expect(preview.shown.last?.first?.size == 9_000)
            // It goes: so does the preview.
            try source(rig, "/fixtures/root").send(.removed([bigger.url]))
            #expect(rig.content.previewedItem == nil)
            #expect(preview.shown.last?.isEmpty == true)
            #expect(rig.spy.moves.isEmpty)
        }

        // MARK: Folders that move

        @Test func aFolderRenamedInPlaceIsFollowedAndItsPanesAreShownAgainFromTheNewPath() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let renamedInner = [FileItem.fixture("/fixtures/root/Renamed/Inner/Deeper", isDirectory: true, file: 20),
                                .fixture("/fixtures/root/Renamed/Inner/leaf.txt", file: 21)]
            rig.world.sources.folders[Fixtures.folder("/fixtures/root/Renamed/Inner")] = renamedInner
            await show(rig, "/fixtures/root/Alpha/Inner", selecting: [URL(fileURLWithPath: "/fixtures/root/Alpha/Inner/leaf.txt")])
            #expect(selection(rig) == [["Alpha"], ["Inner"], ["leaf.txt"]])
            let rootPane = rig.content.panes[0]
            let alphaPane = rig.content.panes[1]
            let alphaSource = try source(rig, "/fixtures/root/Alpha")
            let oldInnerSource = try source(rig, "/fixtures/root/Alpha/Inner")

            // The folder's own listing says where it is now, and lists itself again from there.
            let renamed = Fixtures.folder("/fixtures/root/Renamed")
            alphaSource.send(.relocated(renamed))
            alphaSource.send(.reset)
            alphaSource.send(.added([.fixture("/fixtures/root/Renamed/Inner", isDirectory: true, file: 10),
                                     .fixture("/fixtures/root/Renamed/one.txt", file: 11)]))
            alphaSource.send(.finishedInitialLoad)
            #expect(places(rig) == ["/fixtures/root", "/fixtures/root/Renamed", "/fixtures/root/Renamed/Inner"])
            // The pane that moved is the same pane, still listing through the same source.
            #expect(rig.content.panes[0] === rootPane)
            #expect(rig.content.panes[1] === alphaPane)
            #expect(alphaSource.isRunning)
            // The pane after it was made again for the new path, with the same things selected.
            #expect(!oldInnerSource.isRunning)
            #expect(selection(rig) == [[], ["Inner"], ["leaf.txt"]])
            #expect(rig.content.location == Fixtures.place("/fixtures/root/Renamed/Inner"))
            #expect(rig.spy.moves.count == 1)
            #expect(rig.spy.moves.last?.location == Fixtures.place("/fixtures/root/Renamed/Inner"))
            #expect(rig.spy.moves.last?.reason == .relocated)

            // A moment later the pane before it lists the folder under its new name: it is selected
            // there, and nothing else changes.
            let rootSource = try source(rig, "/fixtures/root")
            rootSource.send(.removed([Fixtures.folder("/fixtures/root/Alpha")]))
            #expect(places(rig).count == 3)
            rootSource.send(.added([.fixture("/fixtures/root/Renamed", isDirectory: true, file: 1)]))
            #expect(selection(rig) == [["Renamed"], ["Inner"], ["leaf.txt"]])
            #expect(rig.content.panes[1] === alphaPane)
            #expect(rig.spy.moves.count == 1)
            #expect(places(rig) == ["/fixtures/root", "/fixtures/root/Renamed", "/fixtures/root/Renamed/Inner"])
        }

        @Test func aRenameThatArrivesAsOneChangeIsFollowedByFileIdentity() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            rig.world.sources.folders[Fixtures.folder("/fixtures/root/Renamed")] = [
                .fixture("/fixtures/root/Renamed/Inner", isDirectory: true, file: 10),
            ]
            rig.world.sources.folders[Fixtures.folder("/fixtures/root/Renamed/Inner")] = [
                .fixture("/fixtures/root/Renamed/Inner/leaf.txt", file: 21),
            ]
            await show(rig, "/fixtures/root/Alpha/Inner", selecting: [URL(fileURLWithPath: "/fixtures/root/Alpha/Inner/leaf.txt")])
            let rootPane = rig.content.panes[0]
            // The folder above lists the rename before the folder itself has said where it went: the
            // selected row goes and a folder with the same identity arrives, in one change. (The list folds
            // what arrives while it is busy with a large batch into one change, so a large batch goes first.)
            let rootSource = try source(rig, "/fixtures/root")
            let filler = (0..<1500).map { FileItem.fixture("/fixtures/root/zz filler \($0).txt", file: UInt64(9000 + $0)) }
            rootSource.send(.added(filler))
            rootSource.send(.removed([Fixtures.folder("/fixtures/root/Alpha")]))
            rootSource.send(.added([.fixture("/fixtures/root/Renamed", isDirectory: true, file: 1)]))
            #expect(await HiddenWindows.waitUntil { places(rig) == ["/fixtures/root", "/fixtures/root/Renamed", "/fixtures/root/Renamed/Inner"] })
            #expect(await HiddenWindows.waitUntil { selection(rig) == [["Renamed"], ["Inner"], ["leaf.txt"]] })
            #expect(rig.content.panes[0] === rootPane)
            #expect(rig.content.location == Fixtures.place("/fixtures/root/Renamed/Inner"))
            #expect(rig.spy.moves.count == 1)
            #expect(rig.spy.moves.last?.location == Fixtures.place("/fixtures/root/Renamed/Inner"))
            #expect(rig.spy.moves.last?.reason == .relocated)
        }

        @Test func aSelectedFileRenamedInOneChangeStaysSelectedAndPreviewed() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root", selecting: [URL(fileURLWithPath: "/fixtures/root/notes.txt")])
            let pane = rig.content.panes[0]
            #expect(pane.selectedItems.map(\.name) == ["notes.txt"])
            let preview = try #require(rig.world.components.previews.first)
            let rootSource = try source(rig, "/fixtures/root")
            let filler = (0..<1500).map { FileItem.fixture("/fixtures/root/zz filler \($0).txt", file: UInt64(9000 + $0)) }
            rootSource.send(.added(filler))
            rootSource.send(.removed([URL(fileURLWithPath: "/fixtures/root/notes.txt")]))
            rootSource.send(.added([.fixture("/fixtures/root/notes renamed.txt", size: 1_500, kind: "Plain Text Document", file: 4)]))
            #expect(await HiddenWindows.waitUntil { rig.content.summary.itemCount == 1505 })
            #expect(pane.selectedItems.map(\.name) == ["notes renamed.txt"])
            #expect(preview.shown.last?.map(\.name) == ["notes renamed.txt"])
            #expect(rig.content.previewedItem?.name == "notes renamed.txt")
            // Removed without coming back: the selection and the preview go.
            rootSource.send(.removed([URL(fileURLWithPath: "/fixtures/root/notes renamed.txt")]))
            #expect(pane.selectedItems.isEmpty)
            #expect(rig.content.previewedItem == nil)
            #expect(rig.spy.moves.isEmpty)
        }

        @Test func aFolderThatLeavesItsParentIsFollowedToWhereItWent() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            rig.world.sources.folders[Fixtures.folder("/fixtures/root/Beta/Alpha/Inner")] = [
                .fixture("/fixtures/root/Beta/Alpha/Inner/leaf.txt", file: 21),
            ]
            rig.world.sources.folders[Fixtures.folder("/fixtures/root/Beta")] = [
                .fixture("/fixtures/root/Beta/Alpha", isDirectory: true, file: 1),
                .fixture("/fixtures/root/Beta/b1.txt", file: 30),
            ]
            rig.world.sources.folders[Fixtures.folder("/fixtures/root/Beta/Alpha")] = [
                .fixture("/fixtures/root/Beta/Alpha/Inner", isDirectory: true, file: 10),
            ]
            await show(rig, "/fixtures/root/Alpha/Inner")
            let rootPane = rig.content.panes[0]
            // Alpha is moved into Beta.
            try source(rig, "/fixtures/root/Alpha").send(.relocated(Fixtures.folder("/fixtures/root/Beta/Alpha")))
            #expect(places(rig) == ["/fixtures/root", "/fixtures/root/Beta", "/fixtures/root/Beta/Alpha", "/fixtures/root/Beta/Alpha/Inner"])
            #expect(await HiddenWindows.waitUntil { selection(rig) == [["Beta"], ["Alpha"], ["Inner"], []] })
            #expect(rig.content.panes[0] === rootPane)
            #expect(rig.content.location == Fixtures.place("/fixtures/root/Beta/Alpha/Inner"))
            #expect(rig.spy.moves.count == 1)
            #expect(rig.spy.moves.last?.reason == .relocated)
            #expect(rig.spy.moves.last?.location == Fixtures.place("/fixtures/root/Beta/Alpha/Inner"))
        }

        @Test func aPathThroughASymbolicLinkEndsUpAtTheRealFolder() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            // "/fixtures/link" is a link to "/fixtures/root/Alpha": listing it reports where it really is.
            rig.world.places.roots = [Fixtures.folder("/fixtures")]
            rig.world.sources.folders[Fixtures.folder("/fixtures")] = [
                .fixture("/fixtures/root", isDirectory: true, file: 50), .fixture("/fixtures/link", file: 51),
            ]
            rig.world.sources.manual = true
            rig.content.show(Fixtures.place("/fixtures/link"), selecting: [])
            #expect(places(rig) == ["/fixtures", "/fixtures/link"])
            let linkSource = try source(rig, "/fixtures/link")
            rig.world.sources.manual = false
            linkSource.send(.reset)
            linkSource.send(.relocated(Fixtures.folder("/fixtures/root/Alpha")))
            #expect(places(rig) == ["/fixtures", "/fixtures/root", "/fixtures/root/Alpha"])
            #expect(await HiddenWindows.waitUntil { rig.content.summary == ContentSummary(state: .loaded, itemCount: 3, selectedCount: 0) })
            #expect(rig.content.location == Fixtures.place("/fixtures/root/Alpha"))
            #expect(rig.spy.moves.map(\.location) == [Fixtures.place("/fixtures/root/Alpha")])
            #expect(rig.spy.moves.last?.reason == .relocated)
            #expect(!linkSource.isRunning)
        }

        // MARK: Places that cannot be listed

        @Test func aFolderThatCannotBeListedShowsOneLineSayingWhyAndNoRows() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let locked = Fixtures.folder("/fixtures/root/Beta")
            rig.world.sources.failures[.folder(locked)] = .noPermission(locked)
            await show(rig, "/fixtures/root/Beta")
            let pane = rig.content.panes[1]
            #expect(pane.table.numberOfRows == 0)
            #expect(!pane.message.isHidden)
            #expect(pane.message.stringValue == "The folder “Beta” can’t be opened because you don’t have permission to see its contents.")
            #expect(rig.content.summary == ContentSummary(state: .failed(.noPermission(locked)), itemCount: 0, selectedCount: 0))
            // The pane before it is as usual, and the pane stays: the folder is there, it just cannot be read.
            #expect(places(rig) == ["/fixtures/root", "/fixtures/root/Beta"])
            #expect(selection(rig) == [["Beta"], []])
            #expect(rig.content.panes[0].message.isHidden)
            // The line sits in the middle of its pane.
            rig.display()
            #expect(abs(pane.message.frame.midX - pane.view.bounds.midX) <= 1)
            #expect(abs(pane.message.frame.midY - pane.view.bounds.midY) <= 1)
            #expect(pane.message.frame.width <= pane.view.bounds.width)

            // A folder that is not there, shown as the only pane.
            let missing = Fixtures.folder("/fixtures/missing")
            rig.world.places.roots = [missing]
            rig.world.sources.failures[.folder(missing)] = .notFound(missing)
            await show(rig, "/fixtures/missing")
            #expect(rig.content.panes.count == 1)
            #expect(rig.content.panes[0].message.stringValue == "The folder “missing” can’t be found.")
            #expect(rig.content.panes[0].table.numberOfRows == 0)
            #expect(rig.spy.moves.isEmpty)
        }

        @Test func whileAPlaceIsLoadingNothingExtraIsDrawnAndAFailureAfterwardsEmptiesIt() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            rig.world.sources.manual = true
            rig.world.places.roots = [Fixtures.folder("/fixtures/root")]
            rig.content.show(Fixtures.place("/fixtures/root"), selecting: [])
            let pane = rig.content.panes[0]
            let source = try source(rig, "/fixtures/root")
            #expect(rig.content.summary.state == .loading)
            #expect(pane.message.isHidden)
            source.send(.reset)
            source.send(.added([.fixture("/fixtures/root/a.txt"), .fixture("/fixtures/root/b.txt")]))
            #expect(pane.table.numberOfRows == 2)
            #expect(pane.message.isHidden)
            source.send(.finishedInitialLoad)
            #expect(rig.content.summary == ContentSummary(state: .loaded, itemCount: 2, selectedCount: 0))
            // The first pane's folder goes: it has nothing before it to fall back to, so it says so.
            let gone = Fixtures.folder("/fixtures/root")
            source.send(.failed(.notFound(gone)))
            #expect(pane.table.numberOfRows == 0)
            #expect(pane.message.stringValue == "The folder “root” can’t be found.")
            #expect(rig.content.panes.count == 1)
            #expect(rig.content.summary.state == .failed(.notFound(gone)))
            // It is there again: the line goes, the rows come back.
            source.send(.reset)
            source.send(.added([.fixture("/fixtures/root/a.txt")]))
            source.send(.finishedInitialLoad)
            #expect(pane.message.isHidden)
            #expect(pane.table.numberOfRows == 1)
            #expect(rig.content.summary == ContentSummary(state: .loaded, itemCount: 1, selectedCount: 0))
        }
    }
}
