import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

/// Column view: which panes there are, what is selected in them, and what the window is told.
extension UITests {
    @Suite struct ColumnViewTests {
        private typealias Rig = ViewRig<ColumnStripViewController>

        private func makeRig(size: NSSize = NSSize(width: 900, height: 520),
                             settings: BrowserSettings = BrowserSettings()) throws -> Rig {
            let world = TestWorld(settings: settings)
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

        private func click(_ pane: ColumnPane, row: Int, modifiers: NSEvent.ModifierFlags = [], count: Int = 1) {
            HiddenWindows.click(pane.table, at: pane.table.center(ofRow: row), clickCount: count, modifiers: modifiers)
        }

        /// Where the middle of a pane's row is, as a drag reports the pointer (in the window).
        private func dragPoint(_ pane: ColumnPane, row: Int) -> NSPoint {
            pane.table.convert(pane.table.center(ofRow: row), to: nil)
        }

        private func clickEmptySpace(_ pane: ColumnPane) {
            HiddenWindows.click(pane.table, at: NSPoint(x: pane.table.bounds.midX, y: pane.table.bounds.maxY - 4))
        }

        // MARK: Spring-loaded folders

        /// A drag that rests on a folder's row in a column springs it open: the row is selected and what
        /// is in it appears in the next column, so the files can go into a folder inside. A file's row
        /// springs nothing, and moving on to another folder starts the wait over.
        @Test func aDragRestingOnAFolderInAColumnOpensItsColumn() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let pane = rig.content.panes[0]
            let drag = FakeDraggingInfo(files: [URL(fileURLWithPath: "/fixtures/elsewhere/x.txt")], sequence: 31)
            // notes.txt: a file.
            drag.draggingLocation = dragPoint(pane, row: 3)
            #expect(pane.table.springLoadingEntered(drag) == [])
            // Alpha: a folder. The wait starts; staying on it keeps it going.
            drag.draggingLocation = dragPoint(pane, row: 0)
            #expect(pane.table.springLoadingUpdated(drag) == .enabled)
            let resets = drag.springLoadingResets
            #expect(pane.table.springLoadingUpdated(drag) == .enabled)
            #expect(drag.springLoadingResets == resets)
            // On to Beta: the wait starts over.
            drag.draggingLocation = dragPoint(pane, row: 1)
            #expect(pane.table.springLoadingUpdated(drag) == .enabled)
            #expect(drag.springLoadingResets == resets + 1)
            // Back on Alpha, and the wait is over: Alpha is selected and its column is there.
            drag.draggingLocation = dragPoint(pane, row: 0)
            _ = pane.table.springLoadingUpdated(drag)
            #expect(rig.content.panes.count == 1)
            pane.table.springLoadingActivated(true, draggingInfo: drag)
            #expect(rig.content.panes.count == 2)
            #expect(rig.content.panes[1].folderURL?.path == "/fixtures/root/Alpha")
            #expect(pane.selectedItems.map(\.name) == ["Alpha"])
            // The drag left: nothing is waiting any more.
            pane.table.springLoadingExited(drag)
            pane.table.springLoadingActivated(true, draggingInfo: drag)
            #expect(rig.content.panes.count == 2)
        }

        // MARK: Building

        /// Finder's Recents shows no cloud mark on its rows, in column view either (seen side by side,
        /// 2026-11-25); a folder's rows keep theirs.
        @Test func rowsOfRecentsCarryNoCloudMarkAndAFoldersDo() async throws {
            defer { HiddenWindows.closeAll() }
            var onlyInCloud = FileItem.fixture("/fixtures/elsewhere/report.pdf")
            onlyInCloud.cloud = CloudState(download: .notDownloaded)
            let world = TestWorld()
            Fixtures.tree(in: world)
            world.sources.places[.recents] = [onlyInCloud]
            world.sources.folders[Fixtures.folder("/fixtures/elsewhere")] = [onlyInCloud]
            let rig = try ViewRigs.columns(world, size: NSSize(width: 900, height: 520))
            func mark() -> CloudMark? {
                guard let pane = rig.content.panes.last, pane.table.numberOfRows > 0 else { return nil }
                return (pane.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? FileNameCellView)?.cloudMark
            }
            rig.content.show(.recents, selecting: [])
            #expect(await HiddenWindows.waitUntil { rig.content.summary.state != .loading })
            rig.display()
            #expect(rig.content.panes.last?.table.visibleNames() == ["report.pdf"])
            #expect(mark() == nil)
            // The width a column takes to fit its names leaves the mark out as well.
            let fitted = try #require(rig.content.panes.last).widthToFitNames()
            await show(rig, "/fixtures/elsewhere")
            #expect(mark() == .notDownloaded)
            #expect(try #require(rig.content.panes.last).widthToFitNames() > fitted)
        }

        @Test func panesAreBuiltFromTheSidebarPlaceDownToTheFolderEachSelectingTheNext() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root/Alpha/Inner")
            #expect(places(rig) == ["/fixtures/root", "/fixtures/root/Alpha", "/fixtures/root/Alpha/Inner"])
            #expect(selection(rig) == [["Alpha"], ["Inner"], []])
            #expect(rig.content.location == Fixtures.place("/fixtures/root/Alpha/Inner"))
            // The window asked for the place: it is not told about it again.
            #expect(rig.spy.moves.isEmpty)
            // What is selected is the folder shown, as in Finder; the summary is about its contents.
            #expect(rig.content.selectedItems.map(\.name) == ["Inner"])
            #expect(rig.content.summary == ContentSummary(state: .loaded, itemCount: 2, selectedCount: 0))
            #expect(rig.world.sources.requested == [Fixtures.place("/fixtures/root"), Fixtures.place("/fixtures/root/Alpha"),
                                                    Fixtures.place("/fixtures/root/Alpha/Inner")])
            // Every pane lists its folder with the arrow on folders, left to right without gaps.
            let panes = rig.content.panes
            #expect(panes[0].table.visibleNames() == ["Alpha", "Beta", "Empty", "notes.txt", "zebra.pdf"])
            #expect(panes[2].table.visibleNames() == ["Deeper", "leaf.txt"])
            #expect(panes[0].view.frame.minX == 0)
            #expect(panes[1].view.frame.minX == panes[0].view.frame.maxX)
            #expect(panes[2].view.frame.minX == panes[1].view.frame.maxX)
            #expect(panes.allSatisfy { $0.view.frame.width == 245 })
            try HiddenWindows.checkNothingVisible()
        }

        @Test func theFirstPaneIsTheSidebarPlaceTheFolderIsIn() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            // No sidebar place contains the folder: the first pane is the top of the disk.
            rig.world.places.roots = []
            await show(rig, "/fixtures/root/Alpha")
            #expect(places(rig) == ["/", "/fixtures", "/fixtures/root", "/fixtures/root/Alpha"])
            // A deeper sidebar place wins over a shallower one.
            rig.world.places.roots = [Fixtures.folder("/fixtures"), Fixtures.folder("/fixtures/root/Alpha")]
            await show(rig, "/fixtures/root/Alpha/Inner")
            #expect(places(rig) == ["/fixtures/root/Alpha", "/fixtures/root/Alpha/Inner"])
            // The folder that is itself a sidebar place stands alone.
            await show(rig, "/fixtures/root/Alpha")
            #expect(places(rig) == ["/fixtures/root/Alpha"])
            #expect(rig.spy.moves.isEmpty)
        }

        @Test func aPlaceThatIsNotAFolderGetsOnePaneWithItsItems() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let recent = [FileItem.fixture("/fixtures/other/report.pdf"), .fixture("/fixtures/root/notes.txt"),
                          .fixture("/fixtures/root/Beta", isDirectory: true)]
            rig.world.sources.places[.recents] = recent
            rig.content.show(.recents, selecting: [recent[0].url])
            #expect(await HiddenWindows.waitUntil { rig.content.summary.state == .loaded })
            rig.display()
            #expect(rig.content.panes.count == 1)
            #expect(rig.content.location == .recents)
            #expect(rig.world.sources.requested == [.recents])
            #expect(rig.content.panes[0].table.visibleNames() == ["Beta", "notes.txt", "report.pdf"])
            // In a place that is not a folder, items are found by their whole path.
            #expect(rig.content.selectedItems.map(\.url) == [recent[0].url])
            rig.content.select([URL(fileURLWithPath: "/somewhere/else/notes.txt")])
            #expect(rig.content.selectedItems.isEmpty)
            // A folder among them opens like any other.
            click(rig.content.panes[0], row: 0)
            #expect(rig.content.panes.count == 2)
            #expect(rig.content.location == Fixtures.place("/fixtures/root/Beta"))
            #expect(rig.spy.moves.map(\.location) == [Fixtures.place("/fixtures/root/Beta")])
        }

        // MARK: Selecting

        /// With a mouse plugged in (scroll bars always shown) Finder gives every column its bar's track, the
        /// bar against the column's right edge and no line between columns; the rows keep their width
        /// (measured pixel by pixel, 2026-11-26). With a trackpad the bars come and go and the line is drawn.
        @Test func withScrollBarsAlwaysShownEveryColumnHasItsTrackAtItsEdge() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let pane = rig.content.panes[0]
            pane.scrollView.scrollerStyle = .overlay
            pane.view.layoutSubtreeIfNeeded()
            #expect(pane.scrollView.autohidesScrollers)
            #expect(pane.resizeHandle.showsLine)
            let rowWidth = pane.table.rect(ofRow: 0).width

            pane.scrollView.scrollerStyle = .legacy
            pane.scrollView.tile()
            pane.view.layoutSubtreeIfNeeded()
            // A short column too: its track is shown.
            #expect(!pane.scrollView.autohidesScrollers)
            let bar = try #require(pane.scrollView.verticalScroller)
            #expect(!bar.isHidden)
            #expect(!pane.resizeHandle.showsLine)
            let barEnd = pane.scrollView.convert(bar.frame, to: pane.view).maxX
            #expect(abs(barEnd - pane.view.bounds.maxX) < 0.5, "bar ends at \(barEnd), column at \(pane.view.bounds.maxX)")
            // The rows are as wide as AppKit makes them beside a bar, not a point wider.
            #expect(pane.table.rect(ofRow: 0).width < rowWidth)
            #expect(pane.scrollView.contentView.frame.maxX <= pane.view.bounds.maxX - 1 - bar.frame.width + 0.5)

            pane.scrollView.scrollerStyle = .overlay
            #expect(pane.scrollView.autohidesScrollers)
            #expect(pane.resizeHandle.showsLine)
        }

        /// Finder's column view browses into a link to a folder, under the link's own path (seen in
        /// /System/Library/Frameworks, 2026-11-26); a link to a file is previewed like the file.
        @Test func selectingALinkToAFolderAddsItsPane() async throws {
            defer { HiddenWindows.closeAll() }
            var settings = BrowserSettings()
            settings.columnShowsPreview = false
            let world = TestWorld(settings: settings)
            Fixtures.tree(in: world)
            var link = FileItem.fixture("/fixtures/root/Linked", file: 40)
            link.isSymbolicLink = true
            link.linksToFolder = true
            world.sources.folders[Fixtures.folder("/fixtures/root")]?.append(link)
            // (The link's URL is a file's, without the folder's "/" at the end: its listing is found under both.)
            let inside: [FileItem] = [.fixture("/fixtures/root/Linked/inside.txt", file: 41)]
            world.sources.folders[Fixtures.folder("/fixtures/root/Linked")] = inside
            world.sources.folders[URL(fileURLWithPath: "/fixtures/root/Linked", isDirectory: false)] = inside
            let rig = try ViewRigs.columns(world, size: NSSize(width: 900, height: 520))
            await show(rig, "/fixtures/root")
            let row = try #require(rig.content.panes[0].list.items.firstIndex { $0.name == "Linked" })
            click(rig.content.panes[0], row: row)
            #expect(places(rig) == ["/fixtures/root", "/fixtures/root/Linked"])
            #expect(await HiddenWindows.waitUntil { rig.content.panes.count == 2 && rig.content.panes[1].list.items.map(\.name) == ["inside.txt"] })
            // The listing says the folder really is where the link leads, as a folder's listing does: the
            // columns stay as they are, under the link's path (they jumped to the target before).
            let source = try #require(rig.world.sources.latest(for: rig.content.panes[1].location))
            source.send(.relocated(URL(fileURLWithPath: "/fixtures/elsewhere/Target", isDirectory: true)))
            await HiddenWindows.settle(0.2)
            #expect(places(rig).first == "/fixtures/root")
            #expect(rig.content.panes.count == 2)
            #expect(rig.content.panes[1].location == .folder(rig.content.panes[0].list.items[row].url))
            #expect(rig.content.panes[0].selectedItems.map(\.name) == ["Linked"])
        }

        @Test func selectingAFolderAddsItsPaneAndReportsBrowsing() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            #expect(rig.content.panes.count == 1)
            click(rig.content.panes[0], row: 0)
            #expect(places(rig) == ["/fixtures/root", "/fixtures/root/Alpha"])
            #expect(rig.content.location == Fixtures.place("/fixtures/root/Alpha"))
            #expect(rig.spy.moves.count == 1)
            #expect(rig.spy.moves.last?.location == Fixtures.place("/fixtures/root/Alpha"))
            #expect(rig.spy.moves.last?.reason == .browsed)
            #expect(rig.spy.selectionChanges >= 1)
            #expect(rig.content.selectedItems.map(\.name) == ["Alpha"])
            #expect(rig.content.summary == ContentSummary(state: .loaded, itemCount: 3, selectedCount: 0))
            let alphaPane = rig.content.panes[1]
            let alphaSource = try #require(rig.world.sources.latest(for: Fixtures.place("/fixtures/root/Alpha")))
            #expect(alphaSource.isRunning)

            // Another folder: the pane after is replaced, and the one that went stops listing.
            rig.window.makeFirstResponder(rig.content.panes[0].table)
            rig.down()
            #expect(places(rig) == ["/fixtures/root", "/fixtures/root/Beta"])
            #expect(rig.content.panes[1] !== alphaPane)
            #expect(!alphaSource.isRunning)
            #expect(rig.spy.moves.count == 2)
            #expect(rig.spy.moves.last?.location == Fixtures.place("/fixtures/root/Beta"))
            #expect(rig.spy.moves.last?.reason == .browsed)
            try HiddenWindows.checkNothingVisible()
        }

        /// A file opened from another app is shown selected in its folder's column. On 2026-11-25 it was
        /// selected but out of sight, far down a long column, where Finder shows it: the table had been
        /// told to scroll before it had its size.
        @Test func aFileSelectedFarDownALongColumnIsBroughtIntoView() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            Fixtures.tree(in: world)
            let long = Fixtures.many(400, in: "/fixtures/long")
            world.sources.folders[Fixtures.folder("/fixtures/long")] = long
            let columns = try ViewRigs.columns(world)
            let wanted = long[321]
            columns.content.show(Fixtures.place("/fixtures/long"), selecting: [wanted.url])
            #expect(await HiddenWindows.waitUntil { columns.content.summary.state == .loaded })
            columns.display()
            let pane = try #require(columns.content.panes.last { $0.folderURL?.path == "/fixtures/long" })
            #expect(pane.selectedItems.map(\.name) == [wanted.name])
            let row = try #require(pane.table.selectedRowIndexes.first)
            #expect(pane.table.visibleRect.intersects(pane.table.rect(ofRow: row)), "row \(row) is not in view: \(pane.table.visibleRect)")
            columns.content.close()
        }

        /// The column with the selection and what comes after it are at the right end of the strip. A window
        /// made narrower cut that end off and kept the first columns (seen in the app, 2026-11-25); Finder
        /// keeps the end in view. A strip that was scrolled back to earlier columns stays where it is.
        @Test func aNarrowerWindowKeepsTheEndOfTheColumnsInView() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig(size: NSSize(width: 900, height: 520))
            await show(rig, "/fixtures/root/Alpha/Inner")
            #expect(rig.content.panes.count == 3)
            let strip = rig.content.scrollView
            let clip = strip.contentView
            func end() -> CGFloat { strip.documentView?.frame.width ?? 0 }
            func resize(to width: CGFloat) {
                var frame = rig.window.frame
                frame.size.width = width
                rig.window.setFrame(frame, display: true)
                rig.display()
            }
            // Three columns of 245 points fit in 900: everything is in view.
            #expect(clip.bounds.minX == 0)
            #expect(end() <= clip.bounds.width)
            // Narrower than the columns: the last one stays in view, the first is cut.
            resize(to: 500)
            #expect(end() > clip.bounds.width)
            #expect(abs(clip.bounds.maxX - end()) <= 1, "the strip shows up to \(clip.bounds.maxX) of \(end())")
            resize(to: 420)
            #expect(abs(clip.bounds.maxX - end()) <= 1)
            // Scrolled back to the first column by hand: a narrower window leaves that alone.
            clip.scroll(to: .zero)
            strip.reflectScrolledClipView(clip)
            rig.display()
            resize(to: 380)
            #expect(clip.bounds.minX == 0)
            // Wider again, as wide as before: everything fits and nothing is cut at either end.
            resize(to: 900)
            #expect(clip.bounds.minX == 0)
            rig.content.close()
        }

        @Test func selectingAFileShowsThePreviewAndThePlaceStays() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            #expect(rig.world.components.previews.isEmpty)
            click(rig.content.panes[0], row: 3)
            #expect(rig.content.panes.count == 1)
            #expect(rig.content.selectedItems.map(\.name) == ["notes.txt"])
            let preview = try #require(rig.world.components.previews.first)
            #expect(preview.shown.map { $0.map(\.name) } == [["notes.txt"]])
            // The preview is the last pane.
            rig.display()
            #expect(preview.viewController.view.frame.minX == rig.content.panes[0].view.frame.maxX)
            #expect(preview.viewController.view.frame.height == rig.content.panes[0].view.frame.height)
            #expect(rig.content.previewedItem?.name == "notes.txt")
            // It takes all the room the columns leave, as Finder's preview column does: its right edge is
            // the window's, not a fixed width away from the column.
            #expect(abs(preview.viewController.view.frame.maxX - rig.content.view.bounds.width) < 1)
            // It is the last of the scrolled columns, as Finder's is.
            #expect(preview.viewController.view.superview === rig.content.scrollView.documentView)
            #expect(abs(rig.content.scrollView.frame.maxX - rig.content.view.bounds.width) < 1)
            #expect(preview.viewController.view.frame.width > BrowserSettings().previewPaneWidth + 100)
            // Nothing new about the place.
            #expect(rig.spy.moves.isEmpty)
            #expect(rig.content.location == Fixtures.place("/fixtures/root"))
            #expect(rig.content.summary.selectedCount == 1)

            // Another file: the same preview shows it.
            click(rig.content.panes[0], row: 4)
            #expect(rig.world.components.previews.count == 1)
            #expect(preview.shown.last?.map(\.name) == ["zebra.pdf"])
            // A folder: the preview goes and lets go of the file.
            click(rig.content.panes[0], row: 0)
            #expect(preview.viewController.view.superview == nil)
            #expect(preview.shown.last?.isEmpty == true)
            #expect(rig.content.previewedItem == nil)
            #expect(rig.content.panes.count == 2)
        }

        /// The preview is the strip's last column, as Finder's is. It takes the room the columns leave, never
        /// less than 240 points; a column dragged wider than the room pushes it past the window's edge, and
        /// nothing before the dragged line moves; scrolled to its end, the strip shows it whole.
        @Test func aColumnDraggedWiderPushesThePreviewPastTheWindowsEdgeAsFindersDoes() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig(size: NSSize(width: 900, height: 520))
            await show(rig, "/fixtures/root")
            click(rig.content.panes[0], row: 3)
            let preview = try #require(rig.world.components.previews.first)
            rig.display()
            let pane = rig.content.panes[0]
            let previewView = preview.viewController.view
            let clip = rig.content.scrollView.contentView
            let document = try #require(rig.content.scrollView.documentView)
            let room = rig.content.view.bounds.width
            #expect(room == 900)
            // One of the scrolled columns: right after the last one, to the room's end.
            #expect(previewView.superview === document)
            #expect(previewView.frame.minX == pane.view.frame.maxX)
            #expect(previewView.frame.width == room - pane.width)
            #expect(document.frame.width == room)
            #expect(!rig.content.scrollView.hasHorizontalScroller)
            // The line dragged to the right: the preview gets narrower...
            rig.content.pane(pane, resizeTo: room - 300, allPanes: false, finished: false)
            #expect(previewView.frame.width == 300)
            #expect(previewView.frame.maxX == room)
            // ...down to 240 points; dragged on, the column is as wide as it is dragged and the preview goes
            // past the window's edge. Nothing scrolls: the column's start stays where it is.
            rig.content.pane(pane, resizeTo: room - 100, allPanes: false, finished: true)
            rig.display()
            #expect(pane.view.frame.width == room - 100)
            #expect(previewView.frame.width == 240)
            #expect(previewView.frame.minX == room - 100)
            #expect(previewView.frame.maxX == room + 140)
            #expect(abs(clip.bounds.minX) < 0.5)
            #expect(rig.content.scrollView.hasHorizontalScroller)
            rig.content.pane(pane, resizeTo: room + 400, allPanes: false, finished: true)
            rig.display()
            #expect(pane.view.frame.width == room + 400)
            #expect(previewView.frame.minX == room + 400 && previewView.frame.width == 240)
            #expect(document.frame.width == room + 640)
            #expect(abs(clip.bounds.minX) < 0.5)
            // Back: the preview has its room again, and the bar is gone.
            rig.content.pane(pane, resizeTo: 245, allPanes: false, finished: true)
            rig.display()
            #expect(previewView.frame.width == room - 245)
            #expect(previewView.frame.minX == pane.view.frame.maxX)
            #expect(!rig.content.scrollView.hasHorizontalScroller)
            // A window too narrow for the column and the preview's 240 points: the strip showed its end, and
            // shows it still, the preview whole and the column's start scrolled out.
            var frame = rig.window.frame
            frame.size.width = 400
            rig.window.setFrame(frame, display: true)
            rig.display()
            let narrow = rig.content.view.bounds.width
            #expect(previewView.frame.width == 240)
            #expect(abs(document.frame.width - 485) < 1)
            #expect(abs(clip.bounds.maxX - document.frame.width) < 1)
            #expect(abs(clip.bounds.minX - (485 - narrow)) < 1)
            // Scrolled back to the column's start, the preview is cut by the window's edge.
            clip.scroll(to: .zero)
            rig.content.scrollView.reflectScrolledClipView(clip)
            rig.display()
            #expect(abs(clip.bounds.minX) < 0.5)
            #expect(previewView.frame.minX == 245 && previewView.frame.width == 240)
            // A folder selected: no preview.
            click(rig.content.panes[0], row: 0)
            rig.display()
            #expect(previewView.superview == nil)
            #expect(abs(rig.content.scrollView.frame.width - rig.content.view.bounds.width) < 1)
            rig.content.close()
        }

        @Test func noPreviewPaneWhenTheSettingIsOff() async throws {
            defer { HiddenWindows.closeAll() }
            var settings = BrowserSettings()
            settings.columnShowsPreview = false
            let rig = try makeRig(settings: settings)
            await show(rig, "/fixtures/root")
            click(rig.content.panes[0], row: 3)
            #expect(rig.content.selectedItems.map(\.name) == ["notes.txt"])
            #expect(rig.world.components.previews.isEmpty)
            #expect(rig.content.previewedItem == nil)
            // Switched on while a file is selected: it appears.
            rig.world.settings.update { $0.columnShowsPreview = true }
            #expect(rig.world.components.previews.first?.shown.last?.map(\.name) == ["notes.txt"])
        }

        @Test func clickingEmptySpaceDeselectsAndDropsThePanesAfter() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root/Alpha/Inner")
            let moves = rig.spy.moves.count
            clickEmptySpace(rig.content.panes[1])
            #expect(places(rig) == ["/fixtures/root", "/fixtures/root/Alpha"])
            #expect(selection(rig) == [["Alpha"], []])
            #expect(rig.content.location == Fixtures.place("/fixtures/root/Alpha"))
            #expect(rig.spy.moves.count == moves + 1)
            #expect(rig.spy.moves.last?.location == Fixtures.place("/fixtures/root/Alpha"))
            #expect(rig.spy.moves.last?.reason == .browsed)
            // Empty space in the last pane with nothing selected: nothing to do, nothing reported.
            clickEmptySpace(rig.content.panes[1])
            #expect(rig.spy.moves.count == moves + 1)
            // Empty space in the first pane: only that pane is left.
            clickEmptySpace(rig.content.panes[0])
            #expect(places(rig) == ["/fixtures/root"])
            #expect(rig.content.selectedItems.isEmpty)
            #expect(rig.spy.moves.last?.location == Fixtures.place("/fixtures/root"))
        }

        @Test func selectingSeveralItemsDropsThePanesAfter() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            click(rig.content.panes[0], row: 0)
            #expect(rig.content.panes.count == 2)
            click(rig.content.panes[0], row: 2, modifiers: [.shift])
            #expect(places(rig) == ["/fixtures/root"])
            #expect(rig.content.selectedItems.map(\.name) == ["Alpha", "Beta", "Empty"])
            #expect(rig.content.summary.selectedCount == 3)
            #expect(rig.spy.moves.map(\.location) == [Fixtures.place("/fixtures/root/Alpha"), Fixtures.place("/fixtures/root")])
            #expect(rig.spy.moves.allSatisfy { $0.reason == .browsed })
            // Two files: still one pane, and no preview for several items.
            click(rig.content.panes[0], row: 3)
            click(rig.content.panes[0], row: 4, modifiers: [.command])
            #expect(rig.content.selectedItems.map(\.name) == ["notes.txt", "zebra.pdf"])
            #expect(rig.content.previewedItem == nil)
            #expect(rig.world.components.previews.first?.shown.last?.isEmpty == true)
        }

        @Test func aClickOnTheFolderThatIsSelectedAlreadyClosesWhatWasOpenInsideIt() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root/Alpha/Inner")
            let alphaPane = rig.content.panes[1]
            click(rig.content.panes[0], row: 0)
            #expect(places(rig) == ["/fixtures/root", "/fixtures/root/Alpha"])
            // The folder's own pane stays the same pane; only what was selected in it is given up.
            #expect(rig.content.panes[1] === alphaPane)
            #expect(selection(rig) == [["Alpha"], []])
            #expect(rig.spy.moves.last?.location == Fixtures.place("/fixtures/root/Alpha"))
            #expect(rig.spy.moves.last?.reason == .browsed)
            // Once more: nothing left to close, nothing reported.
            let moves = rig.spy.moves.count
            click(rig.content.panes[0], row: 0)
            #expect(rig.spy.moves.count == moves)
            #expect(rig.content.panes.count == 2)
        }

        @Test func aFolderSelectedForTheUserDoesNotOpenUntilItIsClickedOrEntered() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            // What Enclosing Folder does: the folder above, with the folder just left selected.
            await show(rig, "/fixtures/root", selecting: [Fixtures.folder("/fixtures/root/Alpha")])
            #expect(places(rig) == ["/fixtures/root"])
            #expect(rig.content.selectedItems.map(\.name) == ["Alpha"])
            #expect(rig.content.location == Fixtures.place("/fixtures/root"))
            #expect(rig.spy.moves.isEmpty)
            // The Right key goes into it.
            rig.window.makeFirstResponder(rig.content.panes[0].table)
            rig.right()
            #expect(places(rig) == ["/fixtures/root", "/fixtures/root/Alpha", "/fixtures/root/Alpha/Inner"])
            #expect(rig.window.firstResponder === rig.content.panes[1].table)

            // And so does a click on it.
            await show(rig, "/fixtures/root", selecting: [Fixtures.folder("/fixtures/root/Beta")])
            #expect(places(rig) == ["/fixtures/root"])
            click(rig.content.panes[0], row: 1)
            #expect(places(rig) == ["/fixtures/root", "/fixtures/root/Beta"])
            #expect(rig.spy.moves.last?.location == Fixtures.place("/fixtures/root/Beta"))
        }

        @Test func selectPicksListedItemsByNameAndLeavesThePlaceAlone() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            // The folder part of a URL may be spelled another way (a symbolic link): the name decides.
            rig.content.select([URL(fileURLWithPath: "/another/spelling/notes.txt"), Fixtures.folder("/fixtures/root").appendingPathComponent("zebra.pdf"),
                                URL(fileURLWithPath: "/fixtures/root/missing.txt")])
            #expect(rig.content.selectedItems.map(\.name) == ["notes.txt", "zebra.pdf"])
            #expect(rig.content.previewedItem == nil)
            rig.content.select([Fixtures.folder("/fixtures/root/Beta")])
            #expect(rig.content.selectedItems.map(\.name) == ["Beta"])
            #expect(rig.content.panes.count == 1)
            rig.content.select([URL(fileURLWithPath: "/fixtures/root/notes.txt")])
            #expect(rig.content.previewedItem?.name == "notes.txt")
            rig.content.select([])
            #expect(rig.content.selectedItems.isEmpty)
            #expect(rig.content.previewedItem == nil)
            #expect(rig.spy.moves.isEmpty)
            #expect(rig.spy.selectionChanges == 4)
        }

        @Test func selectScrollsTheFirstItemIntoView() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let many = Fixtures.many(400, in: "/fixtures/big")
            rig.world.sources.folders[Fixtures.folder("/fixtures/big")] = many
            rig.world.places.roots = [Fixtures.folder("/fixtures/big")]
            rig.content.show(Fixtures.place("/fixtures/big"), selecting: [])
            #expect(await HiddenWindows.waitUntil { rig.content.summary == ContentSummary(state: .loaded, itemCount: 400, selectedCount: 0) })
            rig.display()
            let pane = rig.content.panes[0]
            #expect(rig.content.screenFrame(for: many[350].url) == nil)
            rig.content.select([many[350].url])
            rig.display()
            #expect(pane.selectedItems.map(\.name) == [many[350].name])
            #expect(pane.table.visibleRect.contains(pane.table.rect(ofRow: 350)))
            #expect(rig.content.screenFrame(for: many[350].url) != nil)
        }

        @Test func itemsAskedForInShowAreSelectedOnceTheyAreListed() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            rig.world.sources.manual = true
            let root = Fixtures.place("/fixtures/root")
            rig.content.show(root, selecting: [Fixtures.folder("/fixtures/root").appendingPathComponent("zebra.pdf")])
            #expect(rig.content.summary.state == .loading)
            #expect(rig.content.selectedItems.isEmpty)
            let source = try #require(rig.world.sources.latest(for: root))
            source.send(.reset)
            source.send(.added([.fixture("/fixtures/root/apple.txt")]))
            #expect(rig.content.selectedItems.isEmpty)
            source.send(.added([.fixture("/fixtures/root/zebra.pdf")]))
            #expect(rig.content.selectedItems.map(\.name) == ["zebra.pdf"])
            source.send(.finishedInitialLoad)
            #expect(rig.content.summary == ContentSummary(state: .loaded, itemCount: 2, selectedCount: 1))
            #expect(rig.content.previewedItem?.name == "zebra.pdf")
        }

        // MARK: Keys between panes

        @Test func rightAndLeftMoveTheKeyboardBetweenPanes() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            rig.content.focus()
            #expect(rig.window.firstResponder === rig.content.panes[0].table)
            // Right with nothing selected, and Right on a file: nowhere to go.
            rig.right()
            #expect(rig.window.firstResponder === rig.content.panes[0].table)
            click(rig.content.panes[0], row: 3)
            rig.right()
            #expect(rig.window.firstResponder === rig.content.panes[0].table)
            #expect(rig.content.panes.count == 1)

            // On a folder: into its pane, selecting the first row, which opens in turn when it is a folder.
            click(rig.content.panes[0], row: 0)
            rig.right()
            #expect(rig.window.firstResponder === rig.content.panes[1].table)
            #expect(selection(rig) == [["Alpha"], ["Inner"], []])
            #expect(rig.content.location == Fixtures.place("/fixtures/root/Alpha/Inner"))
            rig.right()
            #expect(rig.window.firstResponder === rig.content.panes[2].table)
            #expect(selection(rig) == [["Alpha"], ["Inner"], ["Deeper"], []])
            // The folder entered is empty: the keyboard stays where it is.
            rig.right()
            #expect(rig.window.firstResponder === rig.content.panes[2].table)

            // Left gives up what is selected here and goes back one pane.
            rig.left()
            #expect(rig.window.firstResponder === rig.content.panes[1].table)
            #expect(selection(rig) == [["Alpha"], ["Inner"], []])
            #expect(rig.content.location == Fixtures.place("/fixtures/root/Alpha/Inner"))
            rig.left()
            #expect(rig.window.firstResponder === rig.content.panes[0].table)
            #expect(selection(rig) == [["Alpha"], []])
            #expect(rig.content.location == Fixtures.place("/fixtures/root/Alpha"))
            // In the first pane Left has nowhere to go; the key is still taken.
            rig.left()
            #expect(rig.window.firstResponder === rig.content.panes[0].table)
            #expect(selection(rig) == [["Alpha"], []])
            #expect(rig.sink.leftovers.isEmpty)
            #expect(rig.spy.moves.map(\.location) == [
                Fixtures.place("/fixtures/root/Alpha"), Fixtures.place("/fixtures/root/Alpha/Inner"),
                Fixtures.place("/fixtures/root/Alpha/Inner/Deeper"), Fixtures.place("/fixtures/root/Alpha/Inner"),
                Fixtures.place("/fixtures/root/Alpha"),
            ])
            // The keyboard comes back to the pane it was last in.
            rig.right()
            #expect(rig.window.firstResponder === rig.content.panes[1].table)
            rig.window.makeFirstResponder(nil)
            #expect(rig.window.firstResponder === rig.window)
            rig.content.focus()
            #expect(rig.window.firstResponder === rig.content.panes[1].table)
        }

        @Test func upAndDownSelectWithinThePaneThatHasTheKeyboard() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            rig.content.focus()
            rig.down()
            #expect(selection(rig) == [["Alpha"], []])
            rig.down()
            rig.down()
            rig.down()
            #expect(selection(rig) == [["notes.txt"]])
            #expect(rig.content.previewedItem?.name == "notes.txt")
            rig.up()
            #expect(selection(rig) == [["Empty"], []])
            #expect(rig.content.previewedItem == nil)
            #expect(rig.sink.leftovers.isEmpty)
        }

        // MARK: Groups

        /// A pane's rows as they stand: headings in brackets, items by name.
        private func groupedRows(_ pane: ColumnPane) -> [String] {
            (0..<pane.table.numberOfRows).map { row in
                if let heading = pane.rowMap?.heading(atRow: row) { return "[\(heading)]" }
                return pane.item(atRow: row)?.name ?? "?"
            }
        }

        /// Finder's Use Groups in column view: every column's items stand under Finder's headings, each
        /// group in the sort order. A heading is a row across the column that nobody can select and the
        /// arrow keys step over; selecting, the next column and the keys work as they do without headings.
        @Test func groupedColumnsShowTheirRowsUnderFindersHeadings() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            rig.content.select([URL(fileURLWithPath: "/fixtures/root/notes.txt")])
            let first = try #require(rig.content.panes.first)
            #expect(groupedRows(first) == ["Alpha", "Beta", "Empty", "notes.txt", "zebra.pdf"])

            rig.content.group = .size
            #expect(groupedRows(first) == ["[From 1 MB to 100 MB]", "zebra.pdf", "[Under 10 KB]", "notes.txt", "[---]", "Alpha", "Beta", "Empty"])
            #expect(selection(rig).first == ["notes.txt"])
            #expect(rig.content.summary.itemCount == 5)
            // A heading: a row across the column with Finder's words, never selected, with no name to type to.
            #expect(first.tableView(first.table, isGroupRow: 0) && !first.tableView(first.table, shouldSelectRow: 0))
            #expect(!first.tableView(first.table, isGroupRow: 1) && first.tableView(first.table, shouldSelectRow: 1))
            let heading = try #require(first.tableView(first.table, viewFor: nil, row: 0) as? ListGroupHeadingView)
            #expect(heading.label.stringValue == "From 1 MB to 100 MB")
            #expect(first.tableView(first.table, typeSelectStringFor: nil, row: 0) == nil)
            #expect(first.tableView(first.table, typeSelectStringFor: nil, row: 1) == "zebra.pdf")
            #expect(first.row(of: URL(fileURLWithPath: "/fixtures/root/Alpha")) == 5)
            #expect(!FileTables.canSelect(4, in: first.table) && FileTables.canSelect(5, in: first.table))

            // The arrow keys step over a heading, down and up.
            rig.content.select([URL(fileURLWithPath: "/fixtures/root/zebra.pdf")])
            rig.content.focus()
            rig.down()
            #expect(selection(rig).first == ["notes.txt"])
            rig.down()
            #expect(selection(rig).first == ["Alpha"])
            rig.up()
            rig.up()
            #expect(selection(rig).first == ["zebra.pdf"])
            #expect(rig.sink.leftovers.isEmpty)

            // A click on a folder's row opens its column, which stands under headings too.
            click(first, row: 5)
            #expect(await HiddenWindows.waitUntil { self.places(rig) == ["/fixtures/root", "/fixtures/root/Alpha"] })
            let second = try #require(rig.content.panes.last)
            #expect(await HiddenWindows.waitUntil { self.groupedRows(second) == ["[Under 10 KB]", "one.txt", "two.txt", "[---]", "Inner"] })
            #expect(selection(rig) == [["Alpha"], []])
            // Into it with the Right key: its first item is selected, not its heading.
            rig.right()
            #expect(selection(rig).last == ["one.txt"])

            // Another key: other headings, the same selection. The sort applies inside each group.
            rig.content.group = .tags
            #expect(groupedRows(first) == ["[Red]", "zebra.pdf", "[No Tags]", "Alpha", "Beta", "Empty", "notes.txt"])
            #expect(selection(rig).first == ["Alpha"])
            rig.content.sort = SortRule(key: .name, ascending: false)
            #expect(await HiddenWindows.waitUntil { self.groupedRows(first) == ["[Red]", "zebra.pdf", "[No Tags]", "notes.txt", "Empty", "Beta", "Alpha"] })
            #expect(selection(rig).first == ["Alpha"])
            rig.content.sort = SortRule(key: .name)
            #expect(await HiddenWindows.waitUntil { self.groupedRows(first).last == "notes.txt" })

            // By name, and without groups: the plain columns, the same selection.
            rig.content.group = .name
            #expect(first.rowMap == nil)
            #expect(groupedRows(first) == ["Alpha", "Beta", "Empty", "notes.txt", "zebra.pdf"])
            rig.content.group = .tags
            rig.content.group = .none
            #expect(groupedRows(first) == ["Alpha", "Beta", "Empty", "notes.txt", "zebra.pdf"])
            #expect(selection(rig).first == ["Alpha"])
        }

        /// By tags, an item with several tags has a row under each of them, as in Finder; selected under
        /// both it is one item, and it is found at the first of its rows.
        @Test func aGroupedColumnListsAnItemUnderEachOfItsTags() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let root = try #require(rig.world.sources.latest(for: Fixtures.place("/fixtures/root")))
            root.send(.added([.fixture("/fixtures/root/both.txt", tags: ["Red", "Work"], file: 90)]))
            #expect(await HiddenWindows.waitUntil { rig.content.summary.itemCount == 6 })
            rig.content.group = .tags
            let first = try #require(rig.content.panes.first)
            #expect(groupedRows(first) == ["[Red]", "both.txt", "zebra.pdf", "[Work]", "both.txt", "[No Tags]", "Alpha", "Beta", "Empty", "notes.txt"])
            #expect(first.row(of: URL(fileURLWithPath: "/fixtures/root/both.txt")) == 1)
            first.table.selectRowIndexes([1, 4], byExtendingSelection: false)
            #expect(first.selectedItems.map(\.name) == ["both.txt"])
            #expect(first.selectedCount == 1)
            // The folder changes around it: both rows are there again, and the item is still selected.
            root.send(.added([.fixture("/fixtures/root/apple.txt", tags: ["Red"], file: 91)]))
            #expect(await HiddenWindows.waitUntil { self.groupedRows(first).contains("apple.txt") })
            #expect(groupedRows(first) == ["[Red]", "apple.txt", "both.txt", "zebra.pdf", "[Work]", "both.txt", "[No Tags]", "Alpha", "Beta", "Empty",
                                           "notes.txt"])
            #expect(first.selectedItems.map(\.name) == ["both.txt"])
        }

        /// A grouped column follows its folder: a new file appears under its heading (a new heading when it
        /// is the first of its group), a removed one goes, and a heading left without rows goes with it.
        @Test func aGroupedColumnFollowsItsFolder() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            rig.content.group = .tags
            let first = try #require(rig.content.panes.first)
            #expect(groupedRows(first) == ["[Red]", "zebra.pdf", "[No Tags]", "Alpha", "Beta", "Empty", "notes.txt"])
            rig.content.select([URL(fileURLWithPath: "/fixtures/root/notes.txt")])
            #expect(selection(rig).first == ["notes.txt"])
            let root = try #require(rig.world.sources.latest(for: Fixtures.place("/fixtures/root")))
            root.send(.added([.fixture("/fixtures/root/plan.txt", tags: ["Work"], file: 70), .fixture("/fixtures/root/apple.txt", tags: ["Red"], file: 71)]))
            #expect(await HiddenWindows.waitUntil { self.groupedRows(first).contains("plan.txt") })
            #expect(groupedRows(first) == ["[Red]", "apple.txt", "zebra.pdf", "[Work]", "plan.txt", "[No Tags]", "Alpha", "Beta", "Empty", "notes.txt"])
            #expect(selection(rig).first == ["notes.txt"])
            root.send(.removed([URL(fileURLWithPath: "/fixtures/root/plan.txt")]))
            #expect(await HiddenWindows.waitUntil { !self.groupedRows(first).contains("[Work]") })
            #expect(groupedRows(first) == ["[Red]", "apple.txt", "zebra.pdf", "[No Tags]", "Alpha", "Beta", "Empty", "notes.txt"])
            #expect(selection(rig).first == ["notes.txt"])
            // The selected item goes: said as lost, like without headings.
            root.send(.removed([URL(fileURLWithPath: "/fixtures/root/notes.txt")]))
            #expect(await HiddenWindows.waitUntil { !self.groupedRows(first).contains("notes.txt") })
            #expect(selection(rig).first == [])
            // Another folder shown: its columns are grouped from the start.
            await show(rig, "/fixtures/root/Alpha")
            let last = try #require(rig.content.panes.last)
            #expect(await HiddenWindows.waitUntil { self.groupedRows(last) == ["[No Tags]", "Inner", "one.txt", "two.txt"] })
        }

        // MARK: The rest of the contract

        @Test func screenFrameIsInsideTheWindowAndTheDisplayedIconIsTheCells() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root/Alpha")
            let inFirstPane = try #require(rig.content.screenFrame(for: Fixtures.folder("/fixtures/root/Beta")))
            let inSecondPane = try #require(rig.content.screenFrame(for: URL(fileURLWithPath: "/fixtures/root/Alpha/two.txt")))
            #expect(rig.window.frame.contains(inFirstPane))
            #expect(rig.window.frame.contains(inSecondPane))
            // It is the icon's frame: a square of the icon size, the second pane's to the right of the first's.
            #expect(inFirstPane.size == NSSize(width: 16, height: 16))
            #expect(inSecondPane.minX > inFirstPane.minX + 200)
            #expect(rig.content.screenFrame(for: URL(fileURLWithPath: "/fixtures/root/Alpha/nothing-here")) == nil)
            #expect(rig.content.displayedIcon(for: Fixtures.folder("/fixtures/root/Beta")) === rig.world.icons.blank)
            #expect(rig.content.displayedIcon(for: URL(fileURLWithPath: "/fixtures/nowhere")) == nil)
        }

        @Test func sortAndHiddenFilesApplyToEveryPaneAndTheSummaryIsTheLastPanes() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root/Alpha")
            #expect(rig.content.panes[0].table.visibleNames() == ["Alpha", "Beta", "Empty", "notes.txt", "zebra.pdf"])
            #expect(rig.content.panes[1].table.visibleNames() == ["Inner", "one.txt", "two.txt"])
            rig.content.sort = SortRule(key: .name, ascending: false)
            #expect(await HiddenWindows.waitUntil { rig.content.panes[1].table.visibleNames() == ["two.txt", "one.txt", "Inner"] })
            #expect(rig.content.panes[0].table.visibleNames() == ["zebra.pdf", "notes.txt", "Empty", "Beta", "Alpha"])
            // The selection came through the new order, so the panes are the same ones.
            #expect(selection(rig) == [["Alpha"], []])
            #expect(places(rig) == ["/fixtures/root", "/fixtures/root/Alpha"])
            rig.content.sort = SortRule(key: .name, ascending: false, foldersFirst: true)
            #expect(await HiddenWindows.waitUntil { rig.content.panes[1].table.visibleNames() == ["Inner", "two.txt", "one.txt"] })
            #expect(rig.content.panes[0].table.visibleNames() == ["Empty", "Beta", "Alpha", "zebra.pdf", "notes.txt"])
            let changes = rig.spy.summaryChanges
            rig.content.showsHidden = true
            #expect(await HiddenWindows.waitUntil { rig.content.panes[0].table.visibleNames().contains(".secret") })
            // The summary is the last pane's, which has no hidden files: nothing new to report.
            #expect(rig.content.summary == ContentSummary(state: .loaded, itemCount: 3, selectedCount: 0))
            #expect(rig.spy.summaryChanges == changes)
            #expect(selection(rig) == [["Alpha"], []])
            #expect(rig.spy.moves.isEmpty)
            // A pane made later starts with the same sort and the same switch.
            click(rig.content.panes[0], row: 0)
            #expect(places(rig) == ["/fixtures/root", "/fixtures/root/Empty"])
            #expect(rig.content.panes[1].sort == SortRule(key: .name, ascending: false, foldersFirst: true))
            #expect(rig.content.panes[1].showsHidden)
        }

        @Test func aHiddenFolderHasItsPaneThoughThePaneBeforeDoesNotListIt() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            rig.world.sources.folders[Fixtures.folder("/fixtures/root")]?.append(.fixture("/fixtures/root/.cache", isDirectory: true, isHidden: true, file: 7))
            rig.world.sources.folders[Fixtures.folder("/fixtures/root/.cache")] = [.fixture("/fixtures/root/.cache/data.bin")]
            await show(rig, "/fixtures/root/.cache")
            #expect(places(rig) == ["/fixtures/root", "/fixtures/root/.cache"])
            #expect(selection(rig) == [[], []])
            // Hidden files switched on: the folder is listed, and selected as the folder the next pane shows.
            rig.content.showsHidden = true
            #expect(await HiddenWindows.waitUntil { selection(rig) == [[".cache"], []] })
            // Switched off again: its row goes, its pane stays.
            rig.content.showsHidden = false
            #expect(await HiddenWindows.waitUntil { selection(rig) == [[], []] })
            #expect(places(rig) == ["/fixtures/root", "/fixtures/root/.cache"])
            #expect(rig.content.location == Fixtures.place("/fixtures/root/.cache"))
            #expect(rig.spy.moves.isEmpty)
        }

        @Test func theStripIsABrowserWhoseColumnsAreLists() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root/Alpha")
            #expect(rig.content.scrollView.accessibilityRole() == .browser)
            #expect(rig.content.panes.map { $0.table.accessibilityRole() } == [.list, .list])
            #expect(rig.content.panes.map { $0.table.accessibilityLabel() } == ["root", "Alpha"])
        }

        /// View Options' "Show icon preview" applies to the rows in view at once (a row reads it when it is
        /// made).
        @Test func showIconPreviewAppliesToTheRowsInViewAtOnce() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            rig.world.settings.update { $0.columnShowsThumbnails = false }
            await show(rig, "/fixtures/root")
            await HiddenWindows.settle(0.2)
            let before = rig.world.icons.thumbnailRequests.count
            rig.world.settings.update { $0.columnShowsThumbnails = true }
            rig.display()
            #expect(await HiddenWindows.waitUntil { rig.world.icons.thumbnailRequests.count > before })
        }

        @Test func aNewPaneIsScrolledIntoView() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig(size: NSSize(width: 520, height: 400))
            await show(rig, "/fixtures/root")
            let clip = rig.content.scrollView.contentView
            #expect(clip.bounds.minX == 0)
            click(rig.content.panes[0], row: 0)
            rig.display()
            click(rig.content.panes[1], row: 0)
            rig.display()
            // Three panes of 245 points do not fit in 520: the strip has scrolled to show the last.
            #expect(rig.content.panes.count == 3)
            let last = rig.content.panes[2].view
            #expect(last.frame.maxX == 735)
            #expect(clip.bounds.maxX == last.frame.maxX)
            // (A view that does not clip reports more than its own bounds as visible.)
            #expect(last.visibleRect.intersection(last.bounds).width == last.bounds.width)
            // A file selected in it: the preview is the strip's last column, at its least width, and the
            // strip has scrolled to its end: the preview and the column before it are in view.
            click(rig.content.panes[2], row: 1)
            rig.display()
            let preview = try #require(rig.world.components.previews.first?.viewController.view)
            #expect(preview.frame.minX == last.frame.maxX && preview.frame.width == 240)
            #expect(abs(clip.bounds.width - 520) < 1)
            #expect(abs(clip.bounds.maxX - preview.frame.maxX) < 1)
            #expect(clip.bounds.minX <= last.frame.minX)
        }

        @Test func aSidewaysScrollOverAPaneMovesTheStripAndAnUpDownOneMovesThePane() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig(size: NSSize(width: 520, height: 300))
            rig.world.sources.folders[Fixtures.folder("/fixtures/root/Alpha/Inner")] = Fixtures.many(200, in: "/fixtures/root/Alpha/Inner")
            await show(rig, "/fixtures/root/Alpha/Inner")
            let strip = rig.content.scrollView.contentView
            let pane = rig.content.panes[2]
            let paneClip = pane.scrollView.contentView
            rig.content.scrollView.contentView.scroll(to: .zero)
            let paneStart = paneClip.bounds.minY
            // The rule itself.
            #expect(ColumnPaneScrollView.isMostlySideways(deltaX: 5, deltaY: 1))
            #expect(!ColumnPaneScrollView.isMostlySideways(deltaX: 3, deltaY: -4))
            #expect(!ColumnPaneScrollView.isMostlySideways(deltaX: 0, deltaY: 0))
            // Sideways: handed to the strip, which moves; the pane stays.
            let sideways = try #require(ViewEvents.scroll(deltaX: -60, deltaY: 4))
            pane.scrollView.scrollWheel(with: sideways)
            #expect(pane.scrollView.eventsSentToStrip == 1)
            #expect(await HiddenWindows.waitUntil(1) { strip.bounds.minX > 0 })
            #expect(paneClip.bounds.minY == paneStart)
            let stripAfter = strip.bounds.minX
            // Up and down: kept by the pane (AppKit's own scrolling), nothing goes to the strip. Whether
            // the pane then moves cannot be seen here: AppKit times a scroll by the display the window is
            // on, and a test window is on none (a gesture event even raises an exception there).
            let downwards = try #require(ViewEvents.scroll(deltaX: 3, deltaY: -80))
            pane.scrollView.scrollWheel(with: downwards)
            #expect(pane.scrollView.eventsSentToStrip == 1)
            await HiddenWindows.settle(0.3)
            #expect(strip.bounds.minX == stripAfter)
        }

        @Test func closingStopsEveryListAndLetsGoOfThePreview() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root/Alpha/Inner")
            click(rig.content.panes[2], row: 1)
            let sources = rig.world.sources.made.map(\.source)
            #expect(sources.count == 3)
            #expect(sources.allSatisfy { $0.isRunning })
            let preview = try #require(rig.world.components.previews.first)
            #expect(preview.shown.last?.map(\.name) == ["leaf.txt"])
            #expect(preview.closeCount == 0)
            rig.content.close()
            #expect(sources.allSatisfy { !$0.isRunning })
            #expect(preview.closeCount == 1)
            // Nothing happens after that, whatever arrives or is asked for.
            let moves = rig.spy.moves.count
            sources[0].send(.removed([Fixtures.folder("/fixtures/root/Alpha")]))
            rig.content.close()
            rig.content.show(Fixtures.place("/fixtures/root/Beta"), selecting: [])
            #expect(rig.spy.moves.count == moves)
            #expect(preview.closeCount == 1)
            #expect(rig.world.sources.made.count == 3)
        }
    }
}
