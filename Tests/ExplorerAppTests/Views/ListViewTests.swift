import AppKit
import ExplorerCore
import ExplorerSearch
import Testing
@testable import ExplorerApp

/// List view: Finder's columns, sorting from the header, folders opened in place, values as Finder writes
/// them, and rows that follow the folder.
extension UITests {
    @Suite struct ListViewTests {
        private typealias Rig = ViewRig<ListViewController>

        private func makeRig(_ prepare: (TestWorld) -> Void = { _ in }) throws -> Rig {
            let world = TestWorld()
            Fixtures.tree(in: world)
            prepare(world)
            return try ViewRigs.list(world)
        }

        private func show(_ rig: Rig, _ path: String, selecting urls: [URL] = []) async {
            rig.content.show(Fixtures.place(path), selecting: urls)
            _ = await HiddenWindows.waitUntil { rig.content.summary.state != .loading }
            rig.display()
        }

        /// The rows from top to bottom, each with as many dashes in front as it is levels deep.
        private func rows(_ rig: Rig) -> [String] {
            let outline = rig.content.outline
            return (0..<outline.numberOfRows).compactMap { row in
                guard let node = outline.item(atRow: row) as? ListNode else { return nil }
                return String(repeating: "-", count: outline.level(forRow: row)) + node.item.name
            }
        }

        private func node(_ rig: Rig, named name: String) -> ListNode? {
            let outline = rig.content.outline
            return (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? ListNode }.first { $0.item.name == name }
        }

        private func tableColumn(_ rig: Rig, _ column: ListColumn) throws -> NSTableColumn {
            try #require(rig.content.outline.tableColumn(withIdentifier: column.identifier))
        }

        // MARK: Spring-loaded folders

        /// A drag that rests on a folder's row in the list opens its triangle; an open folder and a file
        /// spring nothing.
        @Test func aDragRestingOnAFolderInTheListOpensItsTriangle() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let outline = rig.content.outline
            func point(_ name: String) throws -> NSPoint {
                let row = outline.row(forItem: try #require(node(rig, named: name)) as ListNode)
                let rect = outline.rect(ofRow: row)
                return outline.convert(NSPoint(x: rect.minX + 40, y: rect.midY), to: nil)
            }
            let drag = FakeDraggingInfo(files: [URL(fileURLWithPath: "/fixtures/elsewhere/x.txt")], sequence: 32)
            drag.draggingLocation = try point("notes.txt")
            #expect(outline.springLoadingEntered(drag) == [])
            drag.draggingLocation = try point("Alpha")
            #expect(outline.springLoadingUpdated(drag) == .enabled)
            outline.springLoadingActivated(true, draggingInfo: drag)
            let alpha = try #require(node(rig, named: "Alpha"))
            #expect(outline.isItemExpanded(alpha))
            #expect(await HiddenWindows.waitUntil { self.rows(rig).contains("-one.txt") })
            // Open already: nothing more to spring.
            drag.draggingLocation = try point("Alpha")
            #expect(outline.springLoadingUpdated(drag) == [])

            // The window is handed what closes the folder again (it calls it when the drag ends without a drop
            // in the window), and is told when the drag is over.
            #expect(rig.spy.sprungInPlace.count == 1)
            outline.draggingEnded(drag)
            #expect(rig.spy.dragsEnded == [false])
            #expect(outline.isItemExpanded(alpha))
            rig.spy.sprungInPlace[0]()
            #expect(!outline.isItemExpanded(alpha))
            // Closed by hand in the meantime, or no longer in the list: nothing to close.
            rig.spy.sprungInPlace[0]()
            #expect(!outline.isItemExpanded(alpha))
            #expect(!self.rows(rig).contains("-one.txt"))
        }

        /// The list scrolls under a drag held still (near its top or its foot it scrolls by itself): the folder
        /// shown as the place of the drop is the one under the pointer now. The system's outline view kept the
        /// folder from before the scroll, and the files let go there went into it (`DropFollowingOutlineView`).
        @Test func theFolderADropGoesIntoFollowsTheListAsItScrollsUnderTheDrag() async throws {
            defer { HiddenWindows.closeAll() }
            // Folders that are on the disk, since what takes a drop is read from the disk; a window too low for
            // the five of them, so that the list scrolls.
            let scratch = try ScratchFolder()
            let shown = scratch.url.appendingPathComponent("Shown", isDirectory: true)
            let names = ["Alpha", "Beta", "Delta", "Gamma", "Omega"]
            for name in names { try FileManager.default.createDirectory(at: shown.appendingPathComponent(name), withIntermediateDirectories: true) }
            let file = scratch.url.appendingPathComponent("x.txt")
            FileManager.default.createFile(atPath: file.path, contents: Data("x".utf8))
            let world = TestWorld()
            world.places.roots = [Fixtures.folder(shown.path)]
            world.sources.folders[Fixtures.folder(shown.path)] = names.enumerated().map { number, name in
                .fixture(shown.appendingPathComponent(name).path, isDirectory: true, file: UInt64(number + 1))
            }
            let rig = try ViewRigs.list(world, size: NSSize(width: 900, height: 100))
            await show(rig, shown.path)
            rig.content.drops.modifiers = { [] }
            let outline = rig.content.outline
            let scroll = try #require(outline.enclosingScrollView)
            let clip = scroll.contentView
            let alpha = outline.row(forItem: try #require(node(rig, named: "Alpha")) as ListNode)
            let beta = outline.row(forItem: try #require(node(rig, named: "Beta")) as ListNode)
            let pitch = outline.rect(ofRow: beta).minY - outline.rect(ofRow: alpha).minY
            let top = clip.bounds.origin
            func isTarget(_ row: Int) -> Bool { outline.rowView(atRow: row, makeIfNecessary: false)?.isTargetForDropOperation ?? false }
            // Held over Alpha, and told of it twice, as the system tells a list over and over.
            let drag = FakeDraggingInfo(files: [file], sequence: 41)
            let rect = outline.rect(ofRow: alpha)
            drag.draggingLocation = outline.convert(NSPoint(x: rect.minX + 40, y: rect.midY), to: nil)
            let over = outline.draggingEntered(drag)
            try #require(!over.isEmpty && outline.draggingUpdated(drag) == over && isTarget(alpha))
            // One row on: Beta is under the pointer.
            clip.scroll(to: NSPoint(x: top.x, y: top.y + pitch))
            scroll.reflectScrolledClipView(clip)
            try #require(clip.bounds.origin.y == top.y + pitch)
            #expect(outline.draggingUpdated(drag) == over)
            #expect(isTarget(beta) && !isTarget(alpha))
            outline.draggingExited(drag)
            #expect(!isTarget(beta) && !isTarget(alpha))
        }

        /// A file dropped on a closed folder's row goes into the folder and the row stays closed, as in Finder's
        /// list. (The system's outline view opens the folder a drop was made on, as it takes the drop.)
        @Test func aFolderStaysClosedWhenAFileIsDroppedOnItsRow() async throws {
            defer { HiddenWindows.closeAll() }
            // On the disk, since what takes a drop is read from the disk.
            let scratch = try ScratchFolder()
            let shown = scratch.url.appendingPathComponent("Shown", isDirectory: true)
            let folder = shown.appendingPathComponent("Alpha", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = scratch.url.appendingPathComponent("x.txt")
            FileManager.default.createFile(atPath: file.path, contents: Data("x".utf8))
            let world = TestWorld()
            world.places.roots = [Fixtures.folder(shown.path)]
            world.sources.folders[Fixtures.folder(shown.path)] = [.fixture(folder.path, isDirectory: true, file: 1)]
            let rig = try ViewRigs.list(world)
            await show(rig, shown.path)
            rig.content.drops.modifiers = { [] }
            let outline = rig.content.outline
            let alpha = try #require(node(rig, named: "Alpha"))
            let rect = outline.rect(ofRow: outline.row(forItem: alpha))
            let drag = FakeDraggingInfo(files: [file], sequence: 51)
            drag.draggingLocation = outline.convert(NSPoint(x: rect.minX + 40, y: rect.midY), to: nil)
            let over = outline.draggingEntered(drag)
            try #require(!over.isEmpty && outline.draggingUpdated(drag) == over)
            #expect(outline.performDragOperation(drag))
            #expect(rig.spy.drops.count == 1)
            #expect(rig.spy.drops.first?.urls == [file] && rig.spy.drops.first?.folder.path == folder.path)
            #expect(!outline.isItemExpanded(alpha))
            // Its triangle opens it as ever.
            outline.expandItem(alpha)
            #expect(outline.isItemExpanded(alpha))
        }

        /// A folder opens in place under a drag held on its row, and the drag is let go right there: the files go
        /// into that folder, and it stays open. (Under a real drag the system's outline view, with the folder's
        /// rows shown under its own, no longer had any place for the drop until the pointer moved, and nothing was
        /// dropped. Under a test's stand-in for a drag it keeps the place, so what is checked here is that the list
        /// looks anew at the drag once a folder has been opened under it: `freshLooks`.)
        @Test func filesLetGoOnAFolderThatSprangOpenUnderTheDragGoIntoIt() async throws {
            defer { HiddenWindows.closeAll() }
            // On the disk, since what takes a drop is read from the disk.
            let scratch = try ScratchFolder()
            let shown = scratch.url.appendingPathComponent("Shown", isDirectory: true)
            let folder = shown.appendingPathComponent("Alpha", isDirectory: true)
            let empty = shown.appendingPathComponent("Blank", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
            let file = scratch.url.appendingPathComponent("x.txt")
            FileManager.default.createFile(atPath: file.path, contents: Data("x".utf8))
            let world = TestWorld()
            world.places.roots = [Fixtures.folder(shown.path)]
            world.sources.folders[Fixtures.folder(shown.path)] = [
                .fixture(folder.path, isDirectory: true, file: 1), .fixture(empty.path, isDirectory: true, file: 2),
            ]
            world.sources.folders[Fixtures.folder(folder.path)] = [
                .fixture(folder.appendingPathComponent("one.txt").path, file: 3), .fixture(folder.appendingPathComponent("two.txt").path, file: 4),
            ]
            world.sources.folders[Fixtures.folder(empty.path)] = []
            let rig = try ViewRigs.list(world)
            await show(rig, shown.path)
            rig.content.drops.modifiers = { [] }
            let outline = rig.content.outline
            func isTarget(_ node: ListNode) -> Bool {
                outline.rowView(atRow: outline.row(forItem: node), makeIfNecessary: false)?.isTargetForDropOperation ?? false
            }
            for (number, name) in ["Alpha", "Blank"].enumerated() {
                let node = try #require(self.node(rig, named: name))
                let rect = outline.rect(ofRow: outline.row(forItem: node))
                let drag = FakeDraggingInfo(files: [file], sequence: 60 + number)
                drag.draggingLocation = outline.convert(NSPoint(x: rect.minX + 40, y: rect.midY), to: nil)
                let over = outline.draggingEntered(drag)
                try #require(!over.isEmpty && outline.draggingUpdated(drag) == over && isTarget(node))
                // Held still: the system asks again and again, and the list has nothing to look at anew.
                let looks = outline.freshLooks
                #expect(outline.draggingUpdated(drag) == over && outline.freshLooks == looks)
                // The rest is over: the folder opens in place (an empty one too, which changes no row), and at
                // the system's next asking the list looks anew, once.
                #expect(outline.springLoadingUpdated(drag) == .enabled)
                outline.springLoadingActivated(true, draggingInfo: drag)
                #expect(outline.isItemExpanded(node))
                if name == "Alpha" { #expect(await HiddenWindows.waitUntil { self.rows(rig).contains("-one.txt") }) }
                #expect(outline.draggingUpdated(drag) == over)
                #expect(outline.freshLooks == looks + 1)
                #expect(outline.draggingUpdated(drag) == over && outline.freshLooks == looks + 1)
                #expect(isTarget(node), "\(name) is the place of the drop")
                // Let go there.
                #expect(outline.performDragOperation(drag))
                #expect(rig.spy.drops.count == number + 1)
                #expect(rig.spy.drops.last?.urls == [file] && rig.spy.drops.last?.folder.path == node.item.url.path)
                #expect(outline.isItemExpanded(node))
            }

            // Let go at once after the folder opened, before the system asked again: dropped all the same.
            outline.collapseItem(try #require(node(rig, named: "Alpha")) as ListNode)
            let alpha = try #require(node(rig, named: "Alpha"))
            let rect = outline.rect(ofRow: outline.row(forItem: alpha))
            let drag = FakeDraggingInfo(files: [file], sequence: 70)
            drag.draggingLocation = outline.convert(NSPoint(x: rect.minX + 40, y: rect.midY), to: nil)
            _ = outline.draggingEntered(drag)
            _ = outline.draggingUpdated(drag)
            _ = outline.springLoadingUpdated(drag)
            outline.springLoadingActivated(true, draggingInfo: drag)
            #expect(outline.isItemExpanded(alpha))
            let looks = outline.freshLooks
            #expect(outline.performDragOperation(drag))
            #expect(outline.freshLooks == looks + 1)
            #expect(rig.spy.drops.count == 3 && rig.spy.drops.last?.folder.path == folder.path)
        }

        // MARK: Columns

        @Test func theColumnsAreFindersWithFourShownAtFirst() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let outline = rig.content.outline
            #expect(Set(outline.tableColumns.map(\.title)) == ["Name", "Date Modified", "Date Created", "Date Last Opened", "Date Added",
                                                                 "Size", "Kind", "Version", "Comments", "Tags",
                                                                 "iCloud Status", "Shared By", "Last Modified By"])
            #expect(outline.tableColumns.filter { !$0.isHidden }.map(\.title) == ["Name", "Date Modified", "Size", "Kind"])
            #expect(outline.tableColumns.first?.title == "Name")
            // Every column can be shown and hidden from the header's menu, except Name.
            #expect(!rig.content.outlineView(outline, userCanChangeVisibilityOf: try tableColumn(rig, .name)))
            #expect(rig.content.outlineView(outline, userCanChangeVisibilityOf: try tableColumn(rig, .tags)))
            // Name stays first.
            #expect(!rig.content.outlineView(outline, shouldReorderColumn: 0, toColumn: 2))
            #expect(!rig.content.outlineView(outline, shouldReorderColumn: 2, toColumn: 0))
            // View Options' "Show Columns": the same columns with a box each, in Finder's order (no iCloud
            // columns here: nothing in this folder is kept in iCloud).
            #expect(rig.content.listColumnChoices.map(\.title) == ["Date Modified", "Date Created", "Date Last Opened", "Date Added", "Size", "Kind",
                                                                 "Version", "Comments", "Tags"])
            #expect(rig.content.listColumnChoices.filter(\.isShown).map(\.title) == ["Date Modified", "Size", "Kind"])
            rig.content.setListColumn(ListColumn.tags.rawValue, shown: true)
            rig.content.setListColumn(ListColumn.size.rawValue, shown: false)
            rig.content.setListColumn(ListColumn.name.rawValue, shown: false)
            #expect(outline.tableColumns.filter { !$0.isHidden }.map(\.title) == ["Name", "Date Modified", "Kind", "Tags"])
            #expect(rig.content.listColumnChoices.filter(\.isShown).map(\.title) == ["Date Modified", "Kind", "Tags"])
        }

        /// Finder's three columns for iCloud Drive: iCloud Status in Finder's words from where each item
        /// stands, Shared By and Last Modified By read for the rows that are drawn. They are offered in the
        /// header's menu only where items are kept in iCloud, and none of them sorts.
        @Test func theICloudColumnsSayWhereEachItemStandsAndWhoSharesIt() async throws {
            defer { HiddenWindows.closeAll() }
            func item(_ name: String, _ state: CloudState?) -> FileItem {
                var item = FileItem.fixture("/fixtures/cloud/" + name)
                item.cloud = state
                return item
            }
            #expect(ListViewController.cloudStatus(of: item("a", nil)) == "--")
            #expect(ListViewController.cloudStatus(of: item("a", CloudState(download: .current))) == "Downloaded")
            #expect(ListViewController.cloudStatus(of: item("a", CloudState(download: .notDownloaded))) == "In iCloud")
            #expect(ListViewController.cloudStatus(of: item("a", CloudState(download: .downloaded))) == "Waiting to Update")
            #expect(ListViewController.cloudStatus(of: item("a", CloudState(download: .current, isUploaded: false))) == "Waiting to Upload")
            #expect(ListViewController.cloudStatus(of: item("a", CloudState(download: .current, isUploading: true, isUploaded: false))) == "Uploading")
            #expect(ListViewController.cloudStatus(of: item("a", CloudState(download: .notDownloaded, isDownloading: true))) == "Downloading")

            let rig = try makeRig { world in
                world.sources.folders[Fixtures.folder("/fixtures/cloud")] = [
                    item("plan.pages", CloudState(download: .current, isShared: true)), item("old.zip", CloudState(download: .notDownloaded)),
                ]
            }
            rig.content.readExtra = { column, url in
                guard url.lastPathComponent == "plan.pages" else { return "" }
                return column == .sharedBy ? "Me" : (column == .lastModifiedBy ? "Ada Lovelace" : "")
            }
            // In a folder with nothing in iCloud the three are not offered.
            await show(rig, "/fixtures/root")
            let status = try tableColumn(rig, .iCloudStatus), sharedBy = try tableColumn(rig, .sharedBy), editor = try tableColumn(rig, .lastModifiedBy)
            #expect(status.isHidden && sharedBy.isHidden && editor.isHidden)
            #expect(!rig.content.outlineView(rig.content.outline, userCanChangeVisibilityOf: status))
            #expect(status.sortDescriptorPrototype == nil && sharedBy.sortDescriptorPrototype == nil)
            await show(rig, "/fixtures/cloud")
            #expect(rig.content.outlineView(rig.content.outline, userCanChangeVisibilityOf: status))
            #expect(rig.content.outlineView(rig.content.outline, userCanChangeVisibilityOf: sharedBy))
            for column in [status, sharedBy, editor] { column.isHidden = false }
            rig.display()
            let plan = item("plan.pages", CloudState(download: .current, isShared: true)), old = item("old.zip", CloudState(download: .notDownloaded))
            #expect(rig.content.text(for: .iCloudStatus, of: old) == "In iCloud")
            #expect(await HiddenWindows.waitUntil { rig.content.text(for: .sharedBy, of: plan) == "Me" })
            #expect(await HiddenWindows.waitUntil { rig.content.text(for: .lastModifiedBy, of: plan) == "Ada Lovelace" })
            #expect(await HiddenWindows.waitUntil { rig.content.text(for: .sharedBy, of: old) == "--" })
            // Shown, a column can be hidden again wherever the list is.
            await show(rig, "/fixtures/root")
            #expect(rig.content.outlineView(rig.content.outline, userCanChangeVisibilityOf: status))
        }

        /// What was read, noted from whichever thread read it.
        private nonisolated final class Asked: @unchecked Sendable {
            private let lock = NSLock()
            private var names: [String] = []
            func add(_ name: String) {
                lock.lock()
                names.append(name)
                lock.unlock()
            }
            var all: [String] {
                lock.lock()
                defer { lock.unlock() }
                return names
            }
        }

        /// Finder's Version and Comments columns: hidden until asked for; neither is part of a listing, so
        /// each is read for the rows that are drawn (the cell says Finder's "--" until then, and where
        /// there is nothing), and a click on their headings does not sort.
        @Test func versionAndCommentsAreReadForTheRowsThatAreDrawn() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let asked = Asked()
            rig.content.readExtra = { column, url in
                asked.add(column.rawValue + " " + url.lastPathComponent)
                if column == .comments { return url.lastPathComponent == "notes.txt" ? "For the meeting" : "" }
                return url.lastPathComponent == "zebra.pdf" ? "2.1" : ""
            }
            await show(rig, "/fixtures/root")
            let comments = try tableColumn(rig, .comments), version = try tableColumn(rig, .version)
            #expect(comments.isHidden && version.isHidden)
            #expect(comments.sortDescriptorPrototype == nil && version.sortDescriptorPrototype == nil)
            #expect(try tableColumn(rig, .kind).sortDescriptorPrototype != nil)
            // Hidden columns read nothing.
            #expect(asked.all.isEmpty)
            comments.isHidden = false
            version.isHidden = false
            rig.display()
            let notes = FileItem.fixture("/fixtures/root/notes.txt"), zebra = FileItem.fixture("/fixtures/root/zebra.pdf")
            #expect(await HiddenWindows.waitUntil { rig.content.text(for: .comments, of: notes) == "For the meeting" })
            #expect(await HiddenWindows.waitUntil { rig.content.text(for: .version, of: zebra) == "2.1" })
            // Nothing there: Finder's two dashes.
            #expect(await HiddenWindows.waitUntil { asked.all.contains("comments zebra.pdf") })
            _ = await HiddenWindows.waitUntil(0.3) { false }
            #expect(rig.content.text(for: .comments, of: zebra) == "--")
            #expect(rig.content.text(for: .version, of: notes) == "--")
            // Each is read once.
            #expect(asked.all.filter { $0 == "comments notes.txt" }.count == 1)
            // The item changed (a comment written in Get Info): it is read again.
            let root = try #require(rig.world.sources.latest(for: Fixtures.place("/fixtures/root")))
            root.send(.updated([.fixture("/fixtures/root/notes.txt", size: 1_600, kind: "Plain Text Document", file: 4)]))
            #expect(await HiddenWindows.waitUntil { asked.all.filter { $0 == "comments notes.txt" }.count == 2 })
        }

        /// Finder's Recents window lists Name, Kind and Date Last Opened (seen side by side, 2026-11-25);
        /// Explorer listed its folder columns there. The places that are searches have columns of their
        /// own, with an arrangement of their own, and rows without cloud marks.
        @Test func thePlacesThatAreSearchesHaveFindersColumnsForThem() async throws {
            defer { HiddenWindows.closeAll() }
            var opened = FileItem.fixture("/fixtures/elsewhere/report.pdf")
            opened.cloud = CloudState(download: .notDownloaded)
            let rig = try makeRig { $0.sources.places[.recents] = [opened] }
            func shown() -> [String] { rig.content.outline.tableColumns.filter { !$0.isHidden }.map(\.title) }
            func cloudMark() -> CloudMark? {
                (rig.content.outline.view(atColumn: 0, row: 0, makeIfNecessary: true) as? FileNameCellView)?.cloudMark
            }
            await show(rig, "/fixtures/root")
            #expect(shown() == ["Name", "Date Modified", "Size", "Kind"])
            #expect(rig.content.columnSet == .folders)

            rig.content.show(.recents, selecting: [])
            #expect(await HiddenWindows.waitUntil { rig.content.summary.state != .loading })
            rig.display()
            #expect(rig.content.columnSet == .searches)
            #expect(shown() == ["Name", "Kind", "Date Last Opened"])
            #expect(cloudMark() == nil)
            // Name has taken what the others leave: the last column ends as far from the right edge as the
            // first starts from the left one.
            let outline = rig.content.outline
            let last = outline.column(withIdentifier: ListColumn.dateLastOpened.identifier)
            let room = try #require(outline.enclosingScrollView).contentView.bounds.width
            #expect(abs(outline.rect(ofColumn: last).maxX - (room - outline.rect(ofColumn: 0).minX)) <= 1)
            #expect(try tableColumn(rig, .kind).width == 115 - ListViewController.columnSpacing)
            // An arrangement made here is this set's own.
            try tableColumn(rig, .size).isHidden = false
            rig.content.outlineView(rig.content.outline, userDidChangeVisibilityOf: [try tableColumn(rig, .size)])
            #expect(shown().contains("Size"))

            // Back in a folder: the folder columns as they were, and the cloud mark of a file there.
            rig.world.sources.folders[Fixtures.folder("/fixtures/elsewhere")] = [opened]
            await show(rig, "/fixtures/elsewhere")
            #expect(rig.content.columnSet == .folders)
            #expect(shown() == ["Name", "Date Modified", "Size", "Kind"])
            #expect(cloudMark() == .notDownloaded)
            // The other places that are searches use the same set.
            for place in [Location.shared, .tag("Work"), .search("report", .thisMac)] {
                #expect(ListColumnSet(for: place) == .searches)
            }
            for place in [Location.computer, .airDrop, Fixtures.place("/fixtures/root")] {
                #expect(ListColumnSet(for: place) == .folders)
            }
            #expect(ListColumnSet.folders.layoutKey == ListViewController.layoutKey)
            #expect(ListColumnSet.searches.layoutKey != ListColumnSet.folders.layoutKey)
        }

        /// A list's columns are the folder's own once they are changed there (shown, hidden, moved, made
        /// wider), as Finder keeps them with the folder: the next folder is in the general arrangement,
        /// and the folder has its own again when it is shown again. New general ones ("Use as Defaults")
        /// are put on where the folder has none, and a folder whose own are taken away ("Restore to
        /// Defaults") is in the general ones again. So are a list's text size and its other options.
        @Test func aFoldersColumnsAndListOptionsAreItsOwnOnceChangedThere() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig { $0.services.savesInterfaceState = true }
            let store = rig.world.services.store
            let memory = ViewMemory(store: store)
            let root = Fixtures.place("/fixtures/root"), elsewhere = Fixtures.place("/fixtures/elsewhere")
            rig.world.sources.folders[Fixtures.folder("/fixtures/elsewhere")] = []
            func shown() -> [String] { rig.content.outline.tableColumns.filter { !$0.isHidden }.map(\.title) }
            func kept(_ place: Location, _ column: ListColumn) -> [String: Any]? {
                memory.columns(of: place)?.first { $0["id"] as? String == column.rawValue }
            }
            await show(rig, "/fixtures/root")
            #expect(shown() == ["Name", "Date Modified", "Size", "Kind"])
            #expect(memory.columns(of: root) == nil)
            // A column shown here: this folder's own arrangement, and nobody else's.
            rig.content.setListColumn(ListColumn.dateCreated.rawValue, shown: true)
            #expect(shown().contains("Date Created"))
            #expect(kept(root, .dateCreated)?["hidden"] as? Bool == false)
            #expect(memory.columns(of: elsewhere) == nil && store.object(forKey: ListViewController.layoutKey) == nil)
            await show(rig, "/fixtures/elsewhere")
            #expect(shown() == ["Name", "Date Modified", "Size", "Kind"])
            // A column made wider there is that folder's.
            try tableColumn(rig, .kind).width = 200
            #expect(kept(elsewhere, .kind)?["width"] as? Double == 200)
            #expect(kept(root, .kind)?["width"] as? Double != 200)
            await show(rig, "/fixtures/root")
            #expect(shown().contains("Date Created"))
            #expect(try tableColumn(rig, .kind).width != 200)
            await show(rig, "/fixtures/elsewhere")
            #expect(try tableColumn(rig, .kind).width == 200 && !shown().contains("Date Created"))

            // Its own taken away: the general arrangement again, at once.
            memory.forget(elsewhere, in: .list)
            rig.world.settings.announce()
            #expect(try tableColumn(rig, .kind).width != 200)
            #expect(memory.columns(of: elsewhere) == nil)
            // New general ones (another folder's, used as defaults): put on here, where there are none of
            // the folder's own; the folder that has its own keeps them.
            store.set(memory.columns(of: root), forKey: ListViewController.layoutKey)
            rig.world.settings.announce()
            #expect(shown().contains("Date Created"))
            #expect(memory.columns(of: elsewhere) == nil)

            // The list's text size: this folder's own, the next folder's the general one.
            let rowHeight = rig.content.outline.rowHeight
            rig.world.settings.update(at: elsewhere, in: .list) { $0.listTextSize = 16 }
            #expect(rig.content.outline.rowHeight > rowHeight)
            await show(rig, "/fixtures/root")
            #expect(rig.content.outline.rowHeight == rowHeight)
            await show(rig, "/fixtures/elsewhere")
            #expect(rig.content.outline.rowHeight > rowHeight)
        }

        @Test func aFolderIsListedWithoutItsHiddenItems() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            #expect(rows(rig) == ["Alpha", "Beta", "Empty", "notes.txt", "zebra.pdf"])
            #expect(rig.content.summary == ContentSummary(state: .loaded, itemCount: 5, selectedCount: 0))
            #expect(rig.content.location == Fixtures.place("/fixtures/root"))
            rig.content.showsHidden = true
            #expect(await HiddenWindows.waitUntil { rows(rig).contains(".secret") })
        }

        @Test func valuesAreWrittenAsFinderWritesThem() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let folder = try #require(node(rig, named: "Alpha")).item
            let pdf = try #require(node(rig, named: "zebra.pdf")).item
            let text = try #require(node(rig, named: "notes.txt")).item
            #expect(rig.content.text(for: .size, of: folder) == "--")
            #expect(rig.content.text(for: .size, of: pdf) == "5 MB")
            #expect(rig.content.text(for: .size, of: text) == "2 KB")
            #expect(rig.content.text(for: .kind, of: pdf) == "PDF Document")
            #expect(rig.content.text(for: .kind, of: folder) == "Folder")
            #expect(rig.content.text(for: .tags, of: pdf) == "Red")
            #expect(rig.content.text(for: .tags, of: text) == "--")
            // A date that is not known is two dashes, as in Finder.
            #expect(rig.content.text(for: .dateLastOpened, of: pdf) == "--")
        }

        @Test func datesAreWrittenInTheLongestOfFindersFormsThatFitsTheColumn() async throws {
            defer { HiddenWindows.closeAll() }
            // At Finder's own text size the Date Modified column, 181 points wide, reads "Sep 3, 2026 at 3:34
            // AM"; at a text size of 17 points a Finder window reads "9/3/26, 3:34 AM" in the same column
            // (measured 2026-11-25).
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            // Finder's 181 points from the column's start to the next column's: 12 of them between the cells.
            #expect(try tableColumn(rig, .dateModified).width == 169)
            #expect(rig.content.outline.intercellSpacing.width == 12)
            #expect(rig.content.dateStyle(of: .dateModified) == .medium)
            rig.world.settings.update { $0.listTextSize = 17 }
            rig.display()
            #expect(rig.content.dateStyle(of: .dateModified) == .short)
            // A wider column has room for more; a narrow one keeps only the day.
            try tableColumn(rig, .dateModified).width = 320
            #expect(rig.content.dateStyle(of: .dateModified) == .long)
            try tableColumn(rig, .dateModified).width = 100
            #expect(rig.content.dateStyle(of: .dateModified) == .dateOnly)
            // Each date column goes by its own width.
            #expect(rig.content.dateStyle(of: .dateCreated) == .short)
        }

        @Test func theNameColumnTakesTheWidthTheOthersLeave() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let outline = rig.content.outline
            #expect(outline.columnAutoresizingStyle == .firstColumnOnlyAutoresizingStyle)
            let name = try tableColumn(rig, .name)
            let before = name.width
            let frame = rig.window.frame
            rig.window.setFrame(NSRect(x: frame.minX, y: frame.minY, width: frame.width + 120, height: frame.height), display: false)
            rig.display()
            #expect(name.width == before + 120)
            // Narrower as well (a table by itself only widens its first column): no column runs off the edge.
            rig.window.setFrame(NSRect(x: frame.minX, y: frame.minY, width: frame.width - 180, height: frame.height), display: false)
            rig.display()
            #expect(name.width == before - 180)
            let kind = outline.column(withIdentifier: ListColumn.kind.identifier)
            let clip = try #require(outline.enclosingScrollView).contentView.bounds.width
            #expect(outline.rect(ofColumn: kind).maxX <= clip)
            // Another column made wider: the Name column makes up for it.
            try tableColumn(rig, .size).width = 105
            #expect(name.width == before - 200)
            try tableColumn(rig, .size).width = 85
            #expect(name.width == before - 180)
            // The other columns keep the widths they have.
            #expect(try tableColumn(rig, .dateModified).width == 169)
            #expect(try tableColumn(rig, .size).width == 85)
            // The Size header starts at the left of its column, as Finder's does (the sizes end at its right).
            #expect(try tableColumn(rig, .size).headerCell.alignment != .right)
        }

        @Test func theHeadingsAreDrawnAsFindersAre() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig { $0.settings.update { $0.listTextSize = 17 } }
            await show(rig, "/fixtures/root")
            let name = try #require(try tableColumn(rig, .name).headerCell as? ListHeaderCell)
            let date = try #require(try tableColumn(rig, .dateModified).headerCell as? ListHeaderCell)
            // The list is sorted by name at first: that heading is bold and white and has the arrow, pointing
            // up; the others are regular and grey.
            #expect(name.sortedAscending == true)
            #expect(date.sortedAscending == nil)
            #expect(name.titleFont == NSFont.systemFont(ofSize: 11, weight: .bold))
            #expect(date.titleFont == NSFont.systemFont(ofSize: 11, weight: .regular))
            #expect(name.titleColor == NSColor.headerTextColor)
            #expect(date.titleColor != NSColor.headerTextColor)
            // The Name heading starts 2 points after the names' own text; the others 5 points into their column.
            let outline = rig.content.outline
            let cell = try #require(outline.view(atColumn: 0, row: 0, makeIfNecessary: true) as? FileNameCellView)
            let nameTextStart = outline.frameOfCell(atColumn: 0, row: 0).minX + cell.nameField.frame.minX + 2
            let header = try #require(outline.headerView)
            let nameTitle = try #require(name.layout(in: header.headerRect(ofColumn: 0)).title)
            #expect(nameTitle.minX == nameTextStart + 2)
            // (The headings stand a point left of their columns, so that the short lines between them fall
            // where Finder's do; the titles and the arrow are a point further in to keep their places.)
            #expect(header is ListHeaderView)
            let dateIndex = outline.column(withIdentifier: ListColumn.dateModified.identifier)
            let dateRect = header.headerRect(ofColumn: dateIndex)
            #expect(dateRect.minX == outline.rect(ofColumn: dateIndex).minX - 1)
            #expect(date.layout(in: dateRect).title?.minX == dateRect.minX + 5)
            #expect(date.layout(in: dateRect).arrow == nil)
            // The arrow: 7 by 5, ending 8 points before the column does; the title stops short of it.
            let nameRect = header.headerRect(ofColumn: 0)
            let arrow = try #require(name.layout(in: nameRect).arrow)
            #expect(arrow.size == NSSize(width: 7, height: 5))
            #expect(arrow.maxX == nameRect.maxX + 1 - 8)
            // The table itself is not told the sort (it would draw a line before the first heading).
            #expect(outline.sortDescriptors.isEmpty)
            #expect(nameTitle.maxX <= arrow.minX)
            // Sorting by another column moves the look to its heading.
            rig.content.sort = SortRule(key: .dateModified, ascending: false, foldersFirst: false)
            #expect(name.sortedAscending == nil)
            #expect(date.sortedAscending == false)
            #expect(date.layout(in: dateRect).arrow != nil)
            // AppKit copies header cells bit for bit while it draws: a copy must be safe to make and to
            // let go (a cell that kept a closure or a string was released twice and crashed).
            for _ in 0..<50 {
                autoreleasepool {
                    let copy = name.copy() as? ListHeaderCell
                    #expect(copy?.titleStart == name.titleStart)
                    #expect(copy?.sortedAscending == name.sortedAscending)
                }
            }
        }

        // MARK: Sorting

        @Test func aHeaderSortsByItsColumnInFindersFirstDirectionAndFlipsWhenChosenAgain() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let outline = rig.content.outline
            // What a click on the Size header does: AppKit makes the column's own descriptor the first one.
            let size = try #require(try tableColumn(rig, .size).sortDescriptorPrototype)
            #expect(size.ascending == SortKey.size.startsAscending)
            outline.sortDescriptors = [size]
            #expect(rig.content.sort.key == .size)
            #expect(rig.content.sort.ascending == SortKey.size.startsAscending)
            #expect(await HiddenWindows.waitUntil {
                let names = rows(rig)
                guard let big = names.firstIndex(of: "zebra.pdf"), let small = names.firstIndex(of: "notes.txt") else { return false }
                return big < small
            })
            // The table's own descriptors are left empty: the headings show the sort themselves.
            #expect(outline.sortDescriptors.isEmpty)
            #expect((try tableColumn(rig, .size).headerCell as? ListHeaderCell)?.sortedAscending == SortKey.size.startsAscending)
            // The same header again (AppKit, knowing of no sort, hands over the same descriptor): the other
            // direction.
            outline.sortDescriptors = [size]
            #expect(rig.content.sort.key == .size)
            #expect(rig.content.sort.ascending != SortKey.size.startsAscending)
            #expect(await HiddenWindows.waitUntil {
                let names = rows(rig)
                guard let big = names.firstIndex(of: "zebra.pdf"), let small = names.firstIndex(of: "notes.txt") else { return false }
                return small < big
            })
            // Setting the sort from outside (the View menu) shows in the header.
            rig.content.sort = SortRule(key: .name, ascending: true)
            #expect((try tableColumn(rig, .name).headerCell as? ListHeaderCell)?.sortedAscending == true)
            #expect((try tableColumn(rig, .size).headerCell as? ListHeaderCell)?.sortedAscending == nil)
            #expect(await HiddenWindows.waitUntil { rows(rig) == ["Alpha", "Beta", "Empty", "notes.txt", "zebra.pdf"] })
        }

        // MARK: Folders opened in place

        @Test func openingAFolderListsItBelowAndClosingItStopsItsListing() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let outline = rig.content.outline
            let alpha = try #require(node(rig, named: "Alpha"))
            #expect(outline.isExpandable(alpha))
            #expect(!outline.isExpandable(try #require(node(rig, named: "notes.txt")) as ListNode))
            outline.expandItem(alpha)
            #expect(await HiddenWindows.waitUntil { rows(rig).contains("-Inner") })
            #expect(rows(rig) == ["Alpha", "-Inner", "-one.txt", "-two.txt", "Beta", "Empty", "notes.txt", "zebra.pdf"])
            let listing = try #require(rig.world.sources.latest(for: Fixtures.place("/fixtures/root/Alpha")))
            #expect(listing.isRunning)
            // The sort applies inside the opened folder as well.
            rig.content.sort = SortRule(key: .name, ascending: false)
            #expect(await HiddenWindows.waitUntil { rows(rig).prefix(4) == ["zebra.pdf", "notes.txt", "Empty", "Beta"] })
            #expect(rows(rig).suffix(4) == ["Alpha", "-two.txt", "-one.txt", "-Inner"])

            outline.collapseItem(alpha)
            #expect(rows(rig) == ["zebra.pdf", "notes.txt", "Empty", "Beta", "Alpha"])
            #expect(!listing.isRunning)
        }

        // MARK: Groups

        /// Every row from top to bottom: a heading as "[Title]", a file's row by its name.
        private func groupedRows(_ rig: Rig) -> [String] {
            let outline = rig.content.outline
            return (0..<outline.numberOfRows).compactMap { row in
                if let group = outline.item(atRow: row) as? ListGroupNode { return "[" + group.title + "]" }
                return (outline.item(atRow: row) as? ListNode)?.item.name
            }
        }

        /// Finder's Use Groups in a list: the rows stand under Finder's headings, each group in the sort
        /// order; headings cannot be selected or closed, and folders have no triangles. The selection stays
        /// through a change of grouping, and without groups the list is the plain one again.
        /// View Options' "Show icon preview" applies to the rows in view at once. (A row reads it when it is
        /// made: switched on or off, the rows in view kept what they had until the folder was shown again.)
        @Test func showIconPreviewAppliesToTheRowsInViewAtOnce() async throws {
            defer { HiddenWindows.closeAll() }
            var settings = BrowserSettings()
            settings.listShowsThumbnails = false
            let world = TestWorld(settings: settings)
            Fixtures.tree(in: world)
            let rig = try ViewRigs.list(world)
            await show(rig, "/fixtures/root")
            await HiddenWindows.settle(0.2)
            #expect(world.icons.thumbnailRequests.isEmpty)
            world.settings.update { $0.listShowsThumbnails = true }
            rig.display()
            #expect(await HiddenWindows.waitUntil { !world.icons.thumbnailRequests.isEmpty })
        }

        /// A list that is made with grouping already chosen (the window was grouped in another view and
        /// switched to the list, or came back grouped) has its rows where a list grouped on the spot has
        /// them, not a step in: the headings' level is not indented for.
        @Test func aListMadeWithGroupingAlreadyOnHasItsRowsWhereTheyBelong() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            Fixtures.tree(in: world)
            let made = ListViewController(services: world.services)
            made.group = .kind
            let rig = try ViewRigs.make(made, in: world)
            await show(rig, "/fixtures/root")
            #expect(!rig.content.groupNodes.isEmpty)
            #expect(rig.content.outline.indentationPerLevel == 0)
            // Grouping switched off: the outline's own step is back.
            rig.content.group = .none
            #expect(rig.content.outline.indentationPerLevel > 0)
        }

        @Test func aGroupedListShowsItsRowsUnderFindersHeadings() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let outline = rig.content.outline
            rig.content.select([URL(fileURLWithPath: "/fixtures/root/notes.txt")])
            let plainIndentation = outline.indentationPerLevel
            // An open folder closes when the headings come.
            outline.expandItem(try #require(node(rig, named: "Alpha")) as ListNode)
            #expect(await HiddenWindows.waitUntil { rows(rig).contains("-Inner") })

            rig.content.group = .size
            #expect(groupedRows(rig) == ["[From 1 MB to 100 MB]", "zebra.pdf", "[Under 10 KB]", "notes.txt", "[---]", "Alpha", "Beta", "Empty"])
            #expect(rig.content.selectedItems.map(\.name) == ["notes.txt"])
            #expect(rig.world.sources.latest(for: Fixtures.place("/fixtures/root/Alpha"))?.isRunning == false)
            // A heading: across the row, with Finder's words; never selected, never closed, no triangle.
            let heading = try #require(outline.item(atRow: 0) as? ListGroupNode)
            #expect(rig.content.outlineView(outline, isGroupItem: heading))
            #expect(!rig.content.outlineView(outline, shouldSelectItem: heading))
            #expect(!rig.content.outlineView(outline, shouldCollapseItem: heading))
            #expect(!rig.content.outlineView(outline, shouldShowOutlineCellForItem: heading))
            let view = try #require(rig.content.outlineView(outline, viewFor: nil, item: heading) as? ListGroupHeadingView)
            #expect(view.label.stringValue == "From 1 MB to 100 MB")
            // Under headings the rows are not indented for being a level down, and folders have no triangle.
            #expect(outline.indentationPerLevel == 0)
            let alpha = try #require(node(rig, named: "Alpha"))
            #expect(!outline.isExpandable(alpha))
            #expect(rig.content.summary.itemCount == 5)

            // Another key: other headings, the same selection.
            rig.content.group = .tags
            #expect(groupedRows(rig) == ["[Red]", "zebra.pdf", "[No Tags]", "Alpha", "Beta", "Empty", "notes.txt"])
            #expect(rig.content.selectedItems.map(\.name) == ["notes.txt"])
            // The sort applies inside each group.
            rig.content.sort = SortRule(key: .name, ascending: false)
            #expect(await HiddenWindows.waitUntil { self.groupedRows(rig) == ["[Red]", "zebra.pdf", "[No Tags]", "notes.txt", "Empty", "Beta", "Alpha"] })
            rig.content.sort = SortRule(key: .name)
            #expect(await HiddenWindows.waitUntil { self.groupedRows(rig).last == "notes.txt" })

            // By name, and without groups: the plain list, triangles and all.
            rig.content.group = .name
            #expect(groupedRows(rig) == ["Alpha", "Beta", "Empty", "notes.txt", "zebra.pdf"])
            rig.content.group = .tags
            rig.content.group = .none
            #expect(groupedRows(rig) == ["Alpha", "Beta", "Empty", "notes.txt", "zebra.pdf"])
            #expect(outline.indentationPerLevel == plainIndentation)
            #expect(outline.isExpandable(try #require(node(rig, named: "Alpha")) as ListNode))
            #expect(rig.content.selectedItems.map(\.name) == ["notes.txt"])
        }

        /// By tags, an item with several tags has a row under each of them, as in Finder. Selected under
        /// both, it is one item; its rows stay, and stay selected, while the folder changes around them.
        @Test func anItemWithSeveralTagsIsListedUnderEachOfThem() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let root = try #require(rig.world.sources.latest(for: Fixtures.place("/fixtures/root")))
            root.send(.added([.fixture("/fixtures/root/both.txt", tags: ["Red", "Work"], file: 90)]))
            #expect(await HiddenWindows.waitUntil { rig.content.summary.itemCount == 6 })
            rig.content.group = .tags
            #expect(groupedRows(rig) == ["[Red]", "both.txt", "zebra.pdf", "[Work]", "both.txt", "[No Tags]", "Alpha", "Beta", "Empty", "notes.txt"])
            let outline = rig.content.outline
            outline.selectRowIndexes([1, 4], byExtendingSelection: false)
            #expect(rig.content.selectedItems.map(\.name) == ["both.txt"])
            #expect(rig.content.summary.selectedCount == 1)
            root.send(.added([.fixture("/fixtures/root/apple.txt", tags: ["Red"], file: 91)]))
            #expect(await HiddenWindows.waitUntil { self.groupedRows(rig).contains("apple.txt") })
            #expect(groupedRows(rig) == ["[Red]", "apple.txt", "both.txt", "zebra.pdf", "[Work]", "both.txt", "[No Tags]", "Alpha", "Beta", "Empty",
                                         "notes.txt"])
            #expect(outline.selectedRowIndexes == [2, 5])
            #expect(rig.content.selectedItems.map(\.name) == ["both.txt"])
            // Without its tags it is under No Tags, once; and by another key every item has one row.
            root.send(.updated([.fixture("/fixtures/root/both.txt", file: 90)]))
            #expect(await HiddenWindows.waitUntil { !self.groupedRows(rig).contains("[Work]") })
            #expect(groupedRows(rig).filter { $0 == "both.txt" }.count == 1)
            rig.content.group = .size
            #expect(groupedRows(rig).filter { !$0.hasPrefix("[") }.count == 7)
        }

        /// A grouped list follows its folder: a new file appears under its heading (a new heading when it is
        /// the first of its group), a removed one goes, and a heading left without rows goes with it.
        @Test func aGroupedListFollowsTheFolder() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            rig.content.group = .tags
            rig.content.select([URL(fileURLWithPath: "/fixtures/root/Beta")])
            let root = try #require(rig.world.sources.latest(for: Fixtures.place("/fixtures/root")))
            root.send(.added([.fixture("/fixtures/root/plan.txt", tags: ["Work"], file: 70), .fixture("/fixtures/root/apple.txt", tags: ["Red"], file: 71)]))
            #expect(await HiddenWindows.waitUntil { self.groupedRows(rig).contains("plan.txt") })
            #expect(groupedRows(rig) == ["[Red]", "apple.txt", "zebra.pdf", "[Work]", "plan.txt", "[No Tags]", "Alpha", "Beta", "Empty", "notes.txt"])
            #expect(rig.content.selectedItems.map(\.name) == ["Beta"])
            root.send(.removed([URL(fileURLWithPath: "/fixtures/root/plan.txt")]))
            #expect(await HiddenWindows.waitUntil { !self.groupedRows(rig).contains("[Work]") })
            #expect(groupedRows(rig) == ["[Red]", "apple.txt", "zebra.pdf", "[No Tags]", "Alpha", "Beta", "Empty", "notes.txt"])
            #expect(rig.content.selectedItems.map(\.name) == ["Beta"])
            // Another folder shown: grouped from the start.
            await show(rig, "/fixtures/root/Alpha")
            #expect(groupedRows(rig) == ["[No Tags]", "Inner", "one.txt", "two.txt"])
        }

        @Test func aFileThatAppearsInAnOpenedFolderIsInsertedAndTheSelectionStays() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let outline = rig.content.outline
            outline.expandItem(try #require(node(rig, named: "Alpha")) as ListNode)
            #expect(await HiddenWindows.waitUntil { rows(rig).contains("-Inner") })
            rig.content.select([URL(fileURLWithPath: "/fixtures/root/notes.txt")])
            #expect(rig.content.selectedItems.map(\.name) == ["notes.txt"])

            let inner = try #require(rig.world.sources.latest(for: Fixtures.place("/fixtures/root/Alpha")))
            inner.send(.added([.fixture("/fixtures/root/Alpha/new.txt", file: 99)]))
            #expect(await HiddenWindows.waitUntil { rows(rig).contains("-new.txt") })
            #expect(rows(rig) == ["Alpha", "-Inner", "-new.txt", "-one.txt", "-two.txt", "Beta", "Empty", "notes.txt", "zebra.pdf"])
            #expect(rig.content.selectedItems.map(\.name) == ["notes.txt"])

            // And one that goes away, at the top level.
            let root = try #require(rig.world.sources.latest(for: Fixtures.place("/fixtures/root")))
            root.send(.removed([Fixtures.folder("/fixtures/root/Beta")]))
            #expect(await HiddenWindows.waitUntil { !rows(rig).contains("Beta") })
            #expect(rig.content.selectedItems.map(\.name) == ["notes.txt"])
            #expect(rig.content.summary.itemCount == 4)
        }

        // MARK: Selection, opening

        @Test func showingAPlaceSelectsWhatWasAskedForAndADoubleClickOpens() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root", selecting: [URL(fileURLWithPath: "/fixtures/root/zebra.pdf")])
            #expect(rig.content.selectedItems.map(\.name) == ["zebra.pdf"])
            #expect(rig.content.summary.selectedCount == 1)
            let outline = rig.content.outline
            let row = outline.row(forItem: try #require(node(rig, named: "notes.txt")) as ListNode)
            HiddenWindows.click(outline, at: outline.center(ofRow: row), clickCount: 2)
            #expect(rig.spy.opens.last?.items.map(\.name) == ["notes.txt"])
            // The place shown never changes from inside this view.
            #expect(rig.spy.moves.isEmpty)
        }

        @Test func typingTheStartOfANameSelectsIt() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            rig.content.focus()
            rig.type("ze")
            #expect(rig.content.selectedItems.map(\.name) == ["zebra.pdf"])
            #expect(rig.sink.leftovers.isEmpty)
        }

        // MARK: Renaming with the mouse

        /// Finder starts a rename when the name of the one selected item is clicked once more.
        @Test func onlyAPlainClickOnTheNameOfTheOneSelectedRowCountsAsAskingToRename() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root", selecting: [URL(fileURLWithPath: "/fixtures/root/notes.txt")])
            let outline = rig.content.outline
            rig.content.focus()
            rig.display()
            let row = outline.row(forItem: try #require(node(rig, named: "notes.txt")) as ListNode)
            let cell = try #require(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? FileNameCellView)
            cell.layoutSubtreeIfNeeded()
            func click(at point: NSPoint, in view: NSView, count: Int = 1, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
                try #require(ViewEvents.mouse(.leftMouseDown, in: view, at: point, clickCount: count, modifiers: modifiers))
            }
            let onName = NSPoint(x: 6, y: cell.nameField.bounds.midY)
            #expect(FileTables.isClickOnSelectedName(outline, event: try click(at: onName, in: cell.nameField), nameColumn: 0))
            // Not on the icon, not far to the right of the text, not with a key held, not a double-click.
            let onIcon = NSPoint(x: cell.iconView.bounds.midX, y: cell.iconView.bounds.midY)
            #expect(!FileTables.isClickOnSelectedName(outline, event: try click(at: onIcon, in: cell.iconView), nameColumn: 0))
            let pastTheText = NSPoint(x: cell.nameField.bounds.maxX - 2, y: cell.nameField.bounds.midY)
            if cell.nameField.bounds.width > 200 {
                #expect(!FileTables.isClickOnSelectedName(outline, event: try click(at: pastTheText, in: cell.nameField), nameColumn: 0))
            }
            #expect(!FileTables.isClickOnSelectedName(outline, event: try click(at: onName, in: cell.nameField, modifiers: [.command]), nameColumn: 0))
            #expect(!FileTables.isClickOnSelectedName(outline, event: try click(at: onName, in: cell.nameField, count: 2), nameColumn: 0))
            // Not on a row that is not the selected one, and not when two rows are selected.
            let other = outline.row(forItem: try #require(node(rig, named: "zebra.pdf")) as ListNode)
            let otherCell = try #require(outline.view(atColumn: 0, row: other, makeIfNecessary: true) as? FileNameCellView)
            #expect(!FileTables.isClickOnSelectedName(outline, event: try click(at: onName, in: otherCell.nameField), nameColumn: 0))
            outline.selectRowIndexes(IndexSet([row, other]), byExtendingSelection: false)
            #expect(!FileTables.isClickOnSelectedName(outline, event: try click(at: onName, in: cell.nameField), nameColumn: 0))
            // And not while the keyboard is elsewhere (the click then only brings it to the list).
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            rig.window.makeFirstResponder(nil)
            #expect(!FileTables.isClickOnSelectedName(outline, event: try click(at: onName, in: cell.nameField), nameColumn: 0))
        }

        /// Finder's force click (a firm press, or the three-finger tap): on the text of an item's name the
        /// name is edited, anywhere else on the item Quick Look shows it; an item that was not selected is
        /// selected first. On empty space it is nothing of the list's.
        @Test func aForceClickOnANameRenamesAndElsewhereOnAnItemPreviews() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root", selecting: [URL(fileURLWithPath: "/fixtures/root/Alpha", isDirectory: true)])
            let outline = rig.content.outline
            rig.content.focus()
            rig.display()
            let row = outline.row(forItem: try #require(node(rig, named: "notes.txt")) as ListNode)
            let cell = try #require(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? FileNameCellView)
            cell.layoutSubtreeIfNeeded()
            let nameSpot = NSPoint(x: 6, y: cell.nameField.bounds.midY)
            let iconSpot = NSPoint(x: cell.iconView.bounds.midX, y: cell.iconView.bounds.midY)
            #expect(FileTables.forceClick(in: outline, at: outline.convert(nameSpot, from: cell.nameField), nameColumn: 0)?.action == .rename)
            #expect(FileTables.forceClick(in: outline, at: outline.convert(iconSpot, from: cell.iconView), nameColumn: 0)?.action == .preview)
            #expect(FileTables.forceClick(in: outline, at: outline.convert(iconSpot, from: cell.iconView), nameColumn: 0)?.row == row)
            let below = NSPoint(x: 40, y: outline.rect(ofRow: outline.numberOfRows - 1).maxY + 40)
            #expect(FileTables.forceClick(in: outline, at: below, nameColumn: 0)?.row == nil)

            // The press as AppKit hands it over. On the icon of a row that is not selected: the row is
            // selected alone and Quick Look is asked for.
            outline.quickLook(with: try #require(ViewEvents.mouse(.leftMouseDown, in: cell.iconView, at: iconSpot)))
            #expect(rig.content.selectedItems.map(\.name) == ["notes.txt"])
            #expect(rig.spy.quickLookToggles == 1)
            #expect(!(rig.window.firstResponder is NSTextView))
            // On the name: the name is edited, and nothing is previewed.
            outline.quickLook(with: try #require(ViewEvents.mouse(.leftMouseDown, in: cell.nameField, at: nameSpot)))
            #expect((rig.window.firstResponder as? NSTextView)?.string == "notes.txt")
            #expect(rig.spy.quickLookToggles == 1)
            HiddenWindows.key("\u{1b}", keyCode: 53, in: rig.window)
            #expect(rig.spy.renames.isEmpty)
        }

        @Test func theRenameWaitsOutTheDoubleClickTimeAndIsCalledOffByAnythingElse() async throws {
            let slow = SlowClickRename()
            var began = 0
            slow.schedule(after: 0.05, stillHolds: { true }, begin: { began += 1 })
            #expect(began == 0)
            #expect(await HiddenWindows.waitUntil { began == 1 })
            // A second click (a double-click) or a key calls it off.
            slow.schedule(after: 0.05, stillHolds: { true }, begin: { began += 1 })
            slow.cancel()
            await HiddenWindows.settle(0.15)
            #expect(began == 1)
            // So does a selection that changed meanwhile.
            slow.schedule(after: 0.05, stillHolds: { false }, begin: { began += 1 })
            await HiddenWindows.settle(0.15)
            #expect(began == 1)
        }

        @Test func theListsOwnHookStartsTheRenameOfTheSelectedRow() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root", selecting: [URL(fileURLWithPath: "/fixtures/root/notes.txt")])
            rig.content.focus()
            rig.display()
            rig.content.outline.renameOnClick?()
            #expect((rig.window.firstResponder as? NSTextView)?.string == "notes.txt")
            // Escape gives it up; the delegate hears nothing.
            HiddenWindows.key("\u{1b}", keyCode: 53, in: rig.window)
            #expect(!(rig.window.firstResponder is NSTextView))
            #expect(rig.spy.renames.isEmpty)
            // F2 starts it again; Return commits what was typed to the window.
            rig.f2()
            rig.type("list")
            rig.returnKey()
            #expect(rig.spy.renames.map(\.name) == ["list.txt"])
            #expect(rig.spy.renames.first?.item.name == "notes.txt")
        }

        /// Sorted by its last column (Date Last Opened in Recents, since that column is shown there), the
        /// list drew that heading's arrow twice, ten points apart (seen in a picture of the real list,
        /// 2026-11-25): the header fills the strips beside its columns with copies of a heading's cell,
        /// and the copy drew the arrow again.
        @Test func theHeadingOfTheLastColumnHasItsArrowOnce() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let outline = rig.content.outline
            let header = try #require(outline.headerView)
            func picture() throws -> NSBitmapImageRep {
                rig.display()
                let image = try #require(header.bitmapImageRepForCachingDisplay(in: header.bounds))
                header.cacheDisplay(in: header.bounds, to: image)
                return image
            }
            // Sorted by name: the last heading (Kind) has no arrow. Then sorted by kind: it has one.
            let plain = try picture()
            rig.content.sort = SortRule(key: .kind, ascending: false)
            let sorted = try picture()
            let kindRect = header.headerRect(ofColumn: outline.column(withIdentifier: ListColumn.kind.identifier))
            let scale = CGFloat(sorted.pixelsWide) / header.bounds.width
            // Where the two pictures differ, from 30 points before the column's end (clear of its title) to
            // the header's right edge: the arrow. Counted as runs of pixel columns that differ.
            var runs = 0
            var inRun = false
            var widest = 0
            var width = 0
            for x in Int((kindRect.maxX - 30) * scale)..<sorted.pixelsWide {
                var differs = false
                for y in 0..<sorted.pixelsHigh where sorted.colorAt(x: x, y: y) != plain.colorAt(x: x, y: y) {
                    differs = true
                    break
                }
                if differs, !inRun { runs += 1 }
                width = differs ? width + 1 : 0
                widest = max(widest, width)
                inRun = differs
            }
            #expect(runs == 1)
            // And it is the arrow: about 7 points wide.
            #expect(abs(CGFloat(widest) / scale - 7) <= 2)
            // The strip to the left of the first column is the same whichever column the list is sorted
            // by (sorted by Name, a sliver of the Name heading's arrow showed there).
            let nameRect = header.headerRect(ofColumn: outline.column(withIdentifier: ListColumn.name.identifier))
            #expect(nameRect.minX >= 4)
            var leftDiffers = false
            for x in 0..<Int(nameRect.minX * scale) {
                for y in 0..<sorted.pixelsHigh where sorted.colorAt(x: x, y: y) != plain.colorAt(x: x, y: y) { leftDiffers = true }
            }
            #expect(!leftDiffers)
            // A strip beside the columns is told from a heading by where it is.
            #expect(ListHeaderCell.isBesideTheColumns(NSRect(x: 0, y: 7, width: nameRect.minX, height: 14), in: header))
            #expect(ListHeaderCell.isBesideTheColumns(NSRect(x: kindRect.maxX, y: 7, width: 10, height: 14), in: header))
            #expect(!ListHeaderCell.isBesideTheColumns(kindRect, in: header))
        }

        /// Finder's Recents window, whose Kind column is narrow, read "PDF" and "Movie" where Explorer's
        /// read "PDF…ument" and "MPE…movie" (seen 2026-11-25): Finder writes the longest of its own
        /// shorter names for a kind that fits the column.
        @Test func aKindThatDoesNotFitItsColumnIsWrittenInFindersShorterWords() async throws {
            defer { HiddenWindows.closeAll() }
            let pdf = FileItem.fixture("/fixtures/kinds/report.pdf", kind: "PDF document")
            let movie = FileItem.fixture("/fixtures/kinds/talk.mp4", kind: "MPEG-4 movie")
            let other = FileItem.fixture("/fixtures/kinds/notes.md", kind: "Markdown Document")
            let rig = try makeRig { $0.sources.folders[Fixtures.folder("/fixtures/kinds")] = [pdf, movie, other] }
            await show(rig, "/fixtures/kinds")
            let column = try tableColumn(rig, .kind)
            column.width = 220
            #expect(rig.content.text(for: .kind, of: pdf) == "PDF document")
            #expect(rig.content.text(for: .kind, of: movie) == "MPEG-4 movie")
            // Narrow, as in Recents: the shorter names, and what has none is left to the field to cut.
            column.width = 60
            #expect(rig.content.text(for: .kind, of: pdf) == "PDF")
            #expect(rig.content.text(for: .kind, of: movie) == "Movie")
            #expect(rig.content.text(for: .kind, of: other) == "Markdown Document")
            // The rows in view were written again.
            rig.display()
            let outline = rig.content.outline
            let kindColumn = outline.column(withIdentifier: ListColumn.kind.identifier)
            // (A cell holds the whole value and shows Finder's cut of it when the column is too narrow.)
            let cells = (0..<outline.numberOfRows).compactMap { outline.view(atColumn: kindColumn, row: $0, makeIfNecessary: true) as? ListTextCellView }
            #expect(Set(cells.map(\.text)) == ["PDF", "Movie", "Markdown Document"])
            let markdown = try #require(cells.first { $0.text == "Markdown Document" })
            markdown.layoutSubtreeIfNeeded()
            #expect(markdown.label.stringValue.contains("…") && markdown.label.stringValue.hasPrefix("M"))
            // Wide again: the system's own names.
            column.width = 220
            #expect(rig.content.text(for: .kind, of: pdf) == "PDF document")
        }

        // MARK: Date Last Opened

        @Test func theDatesLastOpenedAreLoadedOnlyWhileTheirColumnIsShown() async throws {
            defer { HiddenWindows.closeAll() }
            let notes = URL(fileURLWithPath: "/fixtures/root/notes.txt")
            let opened = Date(timeIntervalSince1970: 1_700_000_000)
            let spotlight = FakeLastOpenedDates([notes: opened])
            let rig = try makeRig { $0.sources.lastOpened = spotlight }
            await show(rig, "/fixtures/root")
            await HiddenWindows.settle(0.2)
            #expect(spotlight.requests.isEmpty)

            // The header's menu shows the column.
            let column = try tableColumn(rig, .dateLastOpened)
            column.isHidden = false
            rig.content.outlineView(rig.content.outline, userDidChangeVisibilityOf: [column])
            #expect(await HiddenWindows.waitUntil { node(rig, named: "notes.txt")?.item.lastOpened == opened })
            #expect(spotlight.askedURLs.contains(notes))
            let shown = try #require(node(rig, named: "notes.txt")).item
            #expect(rig.content.text(for: .dateLastOpened, of: shown) != "--")
            // A folder opened now loads its dates too.
            rig.content.outline.expandItem(try #require(node(rig, named: "Alpha")) as ListNode)
            #expect(await HiddenWindows.waitUntil { spotlight.askedURLs.contains(URL(fileURLWithPath: "/fixtures/root/Alpha/one.txt")) })
        }

        /// What a search finds comes with its date last opened, so its items are not asked about one by one
        /// (a quarter of a millisecond each, for a column that is shown in every search): the list of a
        /// place that is a search has no reader, a folder's has, and every search asks for the date.
        @Test func theItemsOfASearchAreNotAskedAboutOneByOne() async throws {
            defer { HiddenWindows.closeAll() }
            let found = FileItem.fixture("/fixtures/elsewhere/report.pdf")
            let spotlight = FakeLastOpenedDates([found.url: Date(timeIntervalSince1970: 1_700_000_000)])
            let rig = try makeRig {
                $0.sources.lastOpened = spotlight
                $0.sources.places[.search("report", .thisMac)] = [found]
            }
            // The list view shows the Date Last Opened column in a search, and still asks about nothing.
            rig.content.show(.search("report", .thisMac), selecting: [])
            #expect(await HiddenWindows.waitUntil { rig.content.summary.state != .loading })
            rig.display()
            #expect(try tableColumn(rig, .dateLastOpened).isHidden == false)
            await HiddenWindows.settle(0.2)
            #expect(spotlight.requests.isEmpty)
            let sources = rig.world.sources
            for place in [Location.recents, .shared, .tag("Work"), .search("report", .thisMac)] {
                #expect(sources.list(for: place, sort: SortRule(), showsHidden: false).lastOpenedReader == nil)
            }
            #expect(sources.list(for: Fixtures.place("/fixtures/root"), sort: SortRule(), showsHidden: false).lastOpenedReader != nil)
            #expect(sources.list(for: .computer, sort: SortRule(), showsHidden: false).lastOpenedReader != nil)

            // The requests behind those places ask Spotlight for the date with the results.
            let recents = SpotlightRequest(rawQuery: "recents", scopes: [], appliesFinderFilter: true)
            let shared = SpotlightRequest(rawQuery: "shared", scopes: [], appliesFinderFilter: true)
            for place in [Location.recents, .shared, .tag("Work"), .search("report", .thisMac),
                          .search("report", .folder(Fixtures.folder("/fixtures/root")))] {
                let request = try #require(LiveSources.request(for: place, recents: recents, shared: shared, tagColors: rig.world.tagColors))
                #expect(request.attributes.filter { $0 == SpotlightSource.lastUsedDate }.count == 1)
            }
            #expect(LiveSources.request(for: Fixtures.place("/fixtures/root"), recents: recents, shared: shared, tagColors: rig.world.tagColors) == nil)
        }

        @Test func sortingByDateLastOpenedLoadsTheDates() async throws {
            defer { HiddenWindows.closeAll() }
            let notes = URL(fileURLWithPath: "/fixtures/root/notes.txt")
            let spotlight = FakeLastOpenedDates([notes: Date(timeIntervalSince1970: 1_700_000_000)])
            let rig = try makeRig { $0.sources.lastOpened = spotlight }
            await show(rig, "/fixtures/root")
            rig.content.sort = SortRule(key: .dateLastOpened, ascending: false)
            #expect(await HiddenWindows.waitUntil { node(rig, named: "notes.txt")?.item.lastOpened != nil })
            #expect(spotlight.askedURLs.count == 5)
        }
    }
}
