import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

extension UITests {
    /// Icons put by hand (Finder's Sort By > None and Snap to Grid, Clean Up, Clean Up By): the grid's own
    /// arithmetic, Explorer's record per folder, and the icon view itself in a window nobody can see.
    @Suite struct IconPlacementTests {
        private typealias Rig = ViewRig<IconViewController>
        private typealias Slot = IconGrid.Slot

        @Test func theGridGivesPlacesRowAfterRowAndTheNearestFreeOne() {
            let grid = IconGrid(cell: CGSize(width: 100, height: 120), inset: 10)
            #expect(grid.columns(inWidth: 530) == 5)
            #expect(grid.columns(inWidth: 50) == 1)
            #expect(grid.origin(of: Slot(column: 2, row: 1)) == CGPoint(x: 210, y: 130))
            #expect(grid.slot(nearest: CGPoint(x: 255, y: 60)) == Slot(column: 2, row: 0))
            #expect(grid.slot(nearest: CGPoint(x: -40, y: -3)) == Slot(column: 0, row: 0))
            #expect(grid.inOrder(count: 4, columns: 3) == [CGPoint(x: 10, y: 10), CGPoint(x: 110, y: 10), CGPoint(x: 210, y: 10), CGPoint(x: 10, y: 130)])
            #expect(grid.firstFree([Slot(column: 0, row: 0), Slot(column: 1, row: 0)], columns: 2) == Slot(column: 0, row: 1))
            // Clean Up: each to the place nearest to it; two that want the same place stand side by side.
            let snapped = grid.snapped([CGPoint(x: 12, y: 14), CGPoint(x: 20, y: 5), CGPoint(x: 330, y: 250)])
            #expect(snapped == [CGPoint(x: 10, y: 10), CGPoint(x: 110, y: 10), CGPoint(x: 310, y: 250)])
            // Items without a place take the first free ones, row after row; the others stay.
            #expect(grid.filled([nil, CGPoint(x: 10, y: 10), nil, CGPoint(x: 45, y: 300)], columns: 3)
                == [CGPoint(x: 110, y: 10), CGPoint(x: 10, y: 10), CGPoint(x: 210, y: 10), CGPoint(x: 45, y: 300)])
        }

        @Test func aFoldersArrangementIsRememberedByFolderAndForgottenWhenItIsSortedAgain() {
            let world = TestWorld()
            let store = IconPlacementStore(store: world.store)
            let a = URL(fileURLWithPath: "/fixtures/a", isDirectory: true), b = URL(fileURLWithPath: "/fixtures/b", isDirectory: true)
            #expect(store.entry(for: a) == nil)
            let entry = IconPlacementStore.Entry(mode: .free, origins: ["notes.txt": CGPoint(x: 120, y: 40.5), "Plans": CGPoint(x: 10, y: 10)])
            store.set(entry, for: a)
            store.set(IconPlacementStore.Entry(mode: .grid, origins: [:]), for: b)
            #expect(store.entry(for: a) == entry)
            #expect(store.entry(for: b)?.mode == .grid)
            // The same folder, written another way.
            #expect(store.entry(for: URL(fileURLWithPath: "/fixtures/a/../a", isDirectory: true)) == entry)
            store.set(nil, for: a)
            #expect(store.entry(for: a) == nil)
            store.set(nil, for: b)
            #expect(world.store.object(forKey: IconPlacementStore.key) == nil)
            #expect(world.store.object(forKey: IconPlacementStore.key + "Order") == nil)
        }

        private func makeRig(_ world: TestWorld = TestWorld()) throws -> Rig {
            Fixtures.tree(in: world)
            return try ViewRigs.make(IconViewController(services: world.services), in: world, size: NSSize(width: 700, height: 480), placement: .offDisplay)
        }

        private func show(_ rig: Rig, _ path: String) async {
            rig.content.show(Fixtures.place(path), selecting: [])
            _ = await HiddenWindows.waitUntil { rig.content.summary.state != .loading }
            await rig.content.waitForFolderOptions()
            rig.display()
        }

        /// Where each icon's cell starts, by name, asked of the collection view.
        private func cells(_ rig: Rig) -> [String: CGPoint] {
            var found: [String: CGPoint] = [:]
            for (row, item) in rig.content.shownItems.enumerated() {
                found[item.name] = rig.content.collection.frameForItem(at: row).origin
            }
            return found
        }

        private func grid(_ rig: Rig) -> IconGrid {
            IconGrid(cell: rig.content.collection.frameForItem(at: 0).size)
        }

        private func isOnGrid(_ point: CGPoint, _ grid: IconGrid) -> Bool {
            grid.origin(of: grid.slot(nearest: point)) == point
        }

        /// Icons put by hand keep their places when the folder's listing starts over (the folder was
        /// renamed, its disk came back, the watcher began again): the list is empty for that moment, and
        /// the places were dropped then, and saved as dropped. And a renamed icon stays where it was put,
        /// as Finder's does: it is the same file under another name, though the list hears of one item
        /// gone and another come.
        @Test func placesPutByHandOutliveAListingThatStartsOverAndARename() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let rig = try makeRig(world)
            await show(rig, "/fixtures/root")
            let root = Fixtures.folder("/fixtures/root")
            let store = IconPlacementStore(store: world.store)
            rig.content.setPlacement(.free)
            rig.display()
            let sorted = cells(rig)
            rig.content.moveIcons(atRows: [3], by: CGSize(width: 37, height: 211))
            rig.display()
            let from = try #require(sorted["notes.txt"])
            let put = CGPoint(x: from.x + 37, y: from.y + 211)
            #expect(cells(rig)["notes.txt"] == put)
            #expect(store.entry(for: root)?.origins["notes.txt"] == put)

            // The listing starts over: nothing for a moment, then every item again.
            let listing = try #require(world.sources.latest(for: Fixtures.place("/fixtures/root")))
            let items = world.sources.folders[root] ?? []
            listing.send(.reset)
            #expect(store.entry(for: root)?.origins["notes.txt"] == put)
            listing.send(.added(items))
            listing.send(.finishedInitialLoad)
            #expect(await HiddenWindows.waitUntil { rig.content.summary.state == .loaded && rig.content.summary.itemCount == 5 })
            rig.display()
            #expect(cells(rig)["notes.txt"] == put)
            #expect(cells(rig)["Alpha"] == sorted["Alpha"])
            #expect(store.entry(for: root)?.origins["notes.txt"] == put)

            // Renamed: the old name goes and the new one comes, the same file. It stays where it was put.
            listing.send(.removed([URL(fileURLWithPath: "/fixtures/root/notes.txt")]))
            #expect(await HiddenWindows.waitUntil { !rig.content.shownItems.contains { $0.name == "notes.txt" } })
            listing.send(.added([.fixture("/fixtures/root/minutes.txt", size: 1_500, kind: "Plain Text Document", file: 4)]))
            #expect(await HiddenWindows.waitUntil { rig.content.shownItems.contains { $0.name == "minutes.txt" } })
            rig.display()
            #expect(cells(rig)["minutes.txt"] == put)
            #expect(store.entry(for: root)?.origins["minutes.txt"] == put)
            #expect(store.entry(for: root)?.origins["notes.txt"] == nil)
            // A file that is new takes the first free place, as before.
            listing.send(.added([.fixture("/fixtures/root/new.txt", file: 99)]))
            #expect(await HiddenWindows.waitUntil { rig.content.shownItems.contains { $0.name == "new.txt" } })
            rig.display()
            #expect(cells(rig)["new.txt"] == from)
        }

        /// Sort By > None: the icons stay where they stand and can be moved; a new file takes the first
        /// free place; Clean Up puts every icon on the grid, Clean Up By sets them out by a key; the
        /// folder's arrangement is remembered, and sorting again forgets it.
        @Test func iconsPutByHandStayWhereTheyArePutAndCleanUpPutsThemOnTheGrid() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let rig = try makeRig(world)
            await show(rig, "/fixtures/root")
            let root = Fixtures.folder("/fixtures/root")
            #expect(rig.content.iconPlacement == .sorted)
            let sorted = cells(rig)
            rig.content.setPlacement(.free)
            rig.display()
            #expect(rig.content.arrangesByHand)
            #expect(rig.content.collection.collectionViewLayout is FreeIconLayout)
            // Nothing jumped.
            #expect(cells(rig) == sorted)
            // An icon is moved by as much as it was dragged.
            rig.content.select([URL(fileURLWithPath: "/fixtures/root/Beta", isDirectory: true)])
            rig.content.moveIcons(atRows: [3], by: CGSize(width: 37, height: 211))
            rig.display()
            let from = try #require(sorted["notes.txt"])
            #expect(cells(rig)["notes.txt"] == CGPoint(x: from.x + 37, y: from.y + 211))
            #expect(cells(rig)["Alpha"] == sorted["Alpha"])
            #expect(rig.content.selectedItems.map(\.name) == ["Beta"])
            let store = IconPlacementStore(store: world.store)
            #expect(store.entry(for: root)?.mode == .free)
            #expect(store.entry(for: root)?.origins["notes.txt"] == CGPoint(x: from.x + 37, y: from.y + 211))

            // A new file: the first free place of the grid (the one the moved icon left).
            let listing = try #require(world.sources.latest(for: Fixtures.place("/fixtures/root")))
            listing.send(.added([.fixture("/fixtures/root/new.txt", file: 99)]))
            #expect(await HiddenWindows.waitUntil { rig.content.summary.itemCount == 6 })
            rig.display()
            #expect(cells(rig)["new.txt"] == from)
            #expect(cells(rig)["notes.txt"] == CGPoint(x: from.x + 37, y: from.y + 211))

            // Clean Up: every icon on the grid, no two on one place.
            rig.content.cleanUp(selectionOnly: false)
            rig.display()
            let grid = grid(rig)
            let cleaned = cells(rig)
            #expect(cleaned.values.allSatisfy { isOnGrid($0, grid) })
            #expect(Set(cleaned.values.map { "\($0.x),\($0.y)" }).count == cleaned.count)
            #expect(cleaned["Alpha"] == sorted["Alpha"])
            // Clean Up By Name: in the order of the names, row after row.
            rig.content.cleanUp(by: .name)
            rig.display()
            let names = rig.content.shownItems.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let columns = grid.columns(inWidth: 700)
            #expect(names.map { cells(rig)[$0] } == grid.inOrder(count: names.count, columns: columns))

            // Snap to Grid: a moved icon lands on the grid.
            rig.content.setPlacement(.grid)
            rig.content.moveIcons(atRows: [0], by: CGSize(width: 263, height: 148))
            rig.display()
            let moved = try #require(cells(rig)["Alpha"])
            #expect(isOnGrid(moved, grid))
            #expect(moved != sorted["Alpha"])
            #expect(Set(cells(rig).values.map { "\($0.x),\($0.y)" }).count == 6)

            // Another folder is kept sorted; back here, the arrangement is as it was left.
            let left = cells(rig)
            await show(rig, "/fixtures/root/Alpha")
            #expect(rig.content.iconPlacement == .sorted)
            #expect(!(rig.content.collection.collectionViewLayout is FreeIconLayout))
            await show(rig, "/fixtures/root")
            #expect(rig.content.iconPlacement == .grid)
            // (The test's folder lists its five items again; the file that arrived later is not among them.)
            #expect(cells(rig).count == 5)
            for (name, origin) in cells(rig) { #expect(left[name] == origin, "\(name)") }
            // Sorted again: the record goes, the icons stand in rows.
            rig.content.setPlacement(.sorted)
            rig.display()
            #expect(store.entry(for: root) == nil)
            #expect(!(rig.content.collection.collectionViewLayout is FreeIconLayout))
            // Under group headings the icons stand in their groups, whatever the arrangement.
            rig.content.setPlacement(.free)
            rig.content.group = .size
            #expect(!rig.content.arrangesByHand)
            rig.content.group = .none
            #expect(rig.content.arrangesByHand)
        }

        /// A folder Finder has arranged by hand, and Explorer has no record of, is shown as Finder has it:
        /// each icon's middle where Finder notes it. A folder Finder keeps sorted stays in rows.
        @Test func aFolderFinderArrangedByHandStartsAsFinderHasIt() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let byHand: IconViewOptions = {
                var options = IconViewOptions()
                options.arrangeBy = .freePlacement
                return options
            }()
            let byName: IconViewOptions = {
                var options = IconViewOptions()
                options.arrangeBy = .sorted(.name)
                return options
            }()
            world.services.folderViewSettings = { url in
                if url.lastPathComponent == "root" {
                    return FolderViewSettings(iconView: byHand, iconPositions: ["notes.txt": CGPoint(x: 420, y: 300), "Alpha": CGPoint(x: 80, y: 70)])
                }
                return FolderViewSettings(iconView: byName, iconPositions: ["one.txt": CGPoint(x: 500, y: 500)])
            }
            let rig = try makeRig(world)
            await show(rig, "/fixtures/root")
            #expect(rig.content.iconPlacement == .free)
            let notes = try #require(cells(rig)["notes.txt"])
            #expect(notes == rig.content.cellOrigin(forFindersPosition: CGPoint(x: 420, y: 300)))
            // The icon's middle is where Finder has it.
            let row = try #require(rig.content.shownItems.firstIndex { $0.name == "notes.txt" })
            let icon = try #require(rig.content.collection.item(at: IndexPath(item: row, section: 0)) as? IconItem)
            let middle = rig.content.collection.convert(NSPoint(x: icon.iconView.bounds.midX, y: icon.iconView.bounds.midY), from: icon.iconView)
            #expect(abs(middle.x - 420) <= 1 && abs(middle.y - 300) <= 1)
            // Nothing is recorded until an icon is moved here.
            #expect(IconPlacementStore(store: world.store).entry(for: Fixtures.folder("/fixtures/root")) == nil)
            // Items Finder has no place for take free places of the grid.
            #expect(cells(rig)["Beta"] != nil)
            // Moved here, an icon is Explorer's to remember.
            rig.content.moveIcons(atRows: [row], by: CGSize(width: 10, height: 0))
            #expect(IconPlacementStore(store: world.store).entry(for: Fixtures.folder("/fixtures/root"))?.mode == .free)
            await show(rig, "/fixtures/root/Alpha")
            #expect(rig.content.iconPlacement == .sorted)
            // Kept sorted by a choice made here, a folder Finder has by hand is sorted at the next visit
            // too (it was put by hand again as soon as it had been left).
            let root = Fixtures.folder("/fixtures/root")
            await show(rig, "/fixtures/root")
            #expect(rig.content.iconPlacement == .free)
            rig.content.setPlacement(.sorted)
            #expect(IconPlacementStore(store: world.store).entry(for: root)?.mode == .sorted)
            await show(rig, "/fixtures/root/Alpha")
            await show(rig, "/fixtures/root")
            #expect(rig.content.iconPlacement == .sorted)
            #expect(!rig.content.arrangesByHand)
            // A folder Finder keeps sorted leaves no record when it is sorted again here.
            await show(rig, "/fixtures/root/Alpha")
            rig.content.setPlacement(.free)
            #expect(IconPlacementStore(store: world.store).entry(for: Fixtures.folder("/fixtures/root/Alpha"))?.mode == .free)
            rig.content.setPlacement(.sorted)
            #expect(IconPlacementStore(store: world.store).entry(for: Fixtures.folder("/fixtures/root/Alpha")) == nil)
        }
    }
}
