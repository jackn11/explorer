import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

extension UITests {
    /// Get Summary Info ("Multiple Item Info"), Get Info for more than ten items, and the inspector.
    @Suite struct SummaryInfoTests {
        /// Three items of a scratch folder: two files and a folder with a file in it.
        private func threeItems(_ scratch: ScratchFolder) throws -> [URL] {
            let a = try scratch.file("a.txt", Data(repeating: 1, count: 1_000))
            let b = try scratch.file("b.txt", Data(repeating: 2, count: 2_500))
            let folder = try scratch.folder("Photos")
            try Data(repeating: 3, count: 4_000).write(to: folder.appendingPathComponent("c.jpg"))
            return [a, b, folder]
        }

        @Test func aSelectionIsCountedSortedByKindAndAddedUp() throws {
            let scratch = try ScratchFolder()
            let urls = try threeItems(scratch)
            let outline = InfoSummary.outline(of: urls)
            #expect(outline.count == 3)
            #expect(outline.documents == 2 && outline.folders == 1 && outline.applications == 0)
            #expect(outline.kinds == "2 documents, 1 folder")
            // All in one folder: Finder's "Where".
            #expect(outline.place != nil)
            let sizes = try #require(InfoSummary.sizes(of: urls, stop: { false }))
            // The folder's file counts too.
            #expect(sizes.size == 7_500)
            #expect(sizes.onDisk >= sizes.size)
            #expect(InfoSummary.sizes(of: urls, stop: { true }) == nil)
            // Items of different folders have no one place.
            #expect(InfoSummary.outline(of: [urls[0], urls[2].appendingPathComponent("c.jpg")]).place == nil)
            #expect(InfoSummary().kinds == "--")
        }

        /// The window: Finder's title, how many items, and their lines, with the size once it is added up.
        @Test func theSummaryWindowSaysHowManyItemsAndTheirSize() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let urls = try threeItems(scratch)
            let world = TestWorld()
            world.windows.parksWindows = true
            let info = InfoWindows()
            info.showSummary(for: urls, services: world.services)
            let controller = try #require(info.summaries.first)
            #expect(controller.window?.title == "Multiple Item Info")
            #expect(world.windows.shown.count == 1)
            #expect(world.windows.problems.isEmpty)
            #expect(controller.countLabel.stringValue == "3 items")
            await controller.measuring?.value
            #expect(controller.rows.value(forCaption: "Kind") == "2 documents, 1 folder")
            #expect(controller.rows.value(forCaption: "Size")?.hasPrefix("7,500 bytes (") == true)
            #expect(controller.rows.value(forCaption: "Where") != nil)
            #expect(controller.summary.size == 7_500)
            try HiddenWindows.checkNothingVisible()
        }

        /// Get Info for more than ten items opens one window for all of them, as in Finder; ten or fewer
        /// get a window each.
        @Test func moreThanTenItemsGetOneWindow() throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let world = TestWorld()
            world.windows.parksWindows = true
            let files = try (1...11).map { try scratch.file("file \($0).txt", Data([1])) }
            let info = InfoWindows()
            info.showInfo(for: files, services: world.services)
            #expect(info.summaries.count == 1)
            #expect(info.controllers.isEmpty)
            #expect(info.summaries.first?.urls.count == 11)
            info.showInfo(for: Array(files.prefix(2)), services: world.services)
            #expect(info.controllers.count == 2)
            #expect(info.summaries.count == 1)
        }

        /// The inspector is one window that follows the selection: an item's Info window for one item, the
        /// summary for several, in the same place on screen; asked for again, it goes away.
        @Test func theInspectorFollowsTheSelection() throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let urls = try threeItems(scratch)
            let world = TestWorld()
            world.windows.parksWindows = true
            let info = InfoWindows()
            #expect(!info.isInspecting)
            info.toggleInspector(for: [urls[0]], services: world.services)
            #expect(info.isInspecting)
            #expect(info.inspector is InfoWindowController)
            #expect(info.inspected == [urls[0]])
            let corner = try #require(info.inspector?.window.map { NSPoint(x: $0.frame.minX, y: $0.frame.maxY) })
            // The same selection again: nothing changes.
            let first = info.inspector
            info.inspect([urls[0]], services: world.services)
            #expect(info.inspector === first)
            // Another item: its window, where the first was.
            info.inspect([urls[1]], services: world.services)
            #expect((info.inspector as? InfoWindowController)?.url == urls[1])
            let moved = try #require(info.inspector?.window.map { NSPoint(x: $0.frame.minX, y: $0.frame.maxY) })
            #expect(moved == corner)
            // Several: the summary; and another several in the same window.
            info.inspect(urls, services: world.services)
            let summary = try #require(info.inspector as? SummaryInfoWindowController)
            info.inspect(Array(urls.prefix(2)), services: world.services)
            #expect(info.inspector === summary)
            #expect(summary.urls.count == 2)
            // Not among the plain Info windows.
            #expect(info.controllers.isEmpty && info.summaries.isEmpty)
            info.toggleInspector(for: urls, services: world.services)
            #expect(!info.isInspecting)
            // Not up: a change of selection opens nothing.
            info.inspect([urls[0]], services: world.services)
            #expect(info.inspector == nil)
        }

        /// The window's commands: the summary for the selection (or the folder shown), and the inspector,
        /// which hears of every change of selection while it is up.
        @Test func theWindowAsksForTheSummaryAndFeedsTheInspector() {
            let world = TestWorld()
            let (controller, files) = makeBrowser(world, at: "/fixtures/a")
            controller.getSummaryInfo(nil)
            #expect(world.info.summaries.map { $0.map(\.path) } == [["/fixtures/a"]])
            let a = FileItem.fixture("/fixtures/a/a.txt")
            let b = FileItem.fixture("/fixtures/a/b.txt")
            files.userSelects([a, b])
            controller.getSummaryInfo(nil)
            #expect(world.info.summaries.last?.map(\.path) == ["/fixtures/a/a.txt", "/fixtures/a/b.txt"])
            let item = NSMenuItem(title: "Show Inspector", action: #selector(BrowserWindowController.toggleInspector(_:)), keyEquivalent: "i")
            #expect(controller.validateUserInterfaceItem(item))
            #expect(item.title == "Show Inspector")
            controller.toggleInspector(nil)
            #expect(world.info.isInspecting)
            #expect(world.info.inspected.count == 1)
            #expect(controller.validateUserInterfaceItem(item))
            #expect(item.title == "Hide Inspector")
            files.userSelects([a])
            #expect(world.info.inspected.last?.map(\.path) == ["/fixtures/a/a.txt"])
            // Nothing selected: the folder shown.
            files.userSelects([])
            #expect(world.info.inspected.last?.map(\.path) == ["/fixtures/a"])
            controller.toggleInspector(nil)
            #expect(!world.info.isInspecting)
            controller.window?.close()
        }
    }
}
