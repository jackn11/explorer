import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

extension UITests {
    /// The Semantic Search page with nothing listed (2026-11-27: the page's one line of words stood between
    /// two bands of the empty list's stripes, which looked wrong). A stand-in answers for the index: nothing
    /// of the user's is read.
    @Suite struct SemanticSearchEmptyPageTests {
        /// Finds two documents for anything about the choir, nothing for anything else.
        private nonisolated final class StubSearch: SemanticSearching, @unchecked Sendable {
            let folders = [URL(fileURLWithPath: "/fixtures/Choir", isDirectory: true)]

            func status() async -> SemanticIndexStatus {
                var status = SemanticIndexStatus()
                status.files = 2
                status.passages = 7
                status.seconds = 1.5
                return status
            }

            func build(fresh: Bool, onProgress: @escaping @Sendable (SemanticIndexStatus) -> Void) async -> SemanticIndexStatus {
                await status()
            }

            func search(_ query: String, limit: Int, within folders: [URL]?) async -> [SemanticMatch] {
                guard query.contains("choir") else { return [] }
                return [SemanticMatch(url: URL(fileURLWithPath: "/fixtures/Choir/Concert seating.docx"), score: 0.71, snippet: "The altos sit behind the piano"),
                        SemanticMatch(url: URL(fileURLWithPath: "/fixtures/Choir/Tea rota.txt"), score: 0.33, snippet: "Bring cups on Thursday")]
            }
        }

        private func search(_ words: String, on page: SemanticSearchViewController) async {
            page.field.stringValue = words
            page.search(words)
            await page.searching?.value
        }

        /// With nothing listed the page is plain behind its line of words: no stripes of an empty list
        /// above and below it. With matches the list is striped, as a list with rows is; emptied again, it
        /// is plain again.
        @Test func aPageWithNothingListedIsPlainBehindItsWords() async throws {
            let world = TestWorld()
            world.services.semanticSearch = StubSearch()
            let page = SemanticSearchViewController(services: world.services)
            page.show(.semanticSearch, selecting: [])
            #expect(await HiddenWindows.waitUntil { page.messageLabel.stringValue == SemanticSearchViewController.Wording.empty && page.building == nil })
            #expect(!page.messageLabel.isHidden)
            #expect(!page.table.usesAlternatingRowBackgroundColors)

            await search("altos seating in the choir", on: page)
            #expect(page.table.numberOfRows == 2)
            #expect(page.messageLabel.isHidden)
            #expect(page.table.usesAlternatingRowBackgroundColors)

            await search("a kettle left on the stove", on: page)
            #expect(page.table.numberOfRows == 0)
            #expect(page.messageLabel.stringValue == SemanticSearchViewController.Wording.nothing)
            #expect(!page.table.usesAlternatingRowBackgroundColors)

            await search("", on: page)
            #expect(page.messageLabel.stringValue == SemanticSearchViewController.Wording.empty)
            #expect(!page.table.usesAlternatingRowBackgroundColors)
            page.close()
        }

        /// Without the service, and so with nothing ever listed, the page is plain behind what it says.
        @Test func aPageThatCannotSearchIsPlainToo() async throws {
            let world = TestWorld()
            let page = SemanticSearchViewController(services: world.services)
            page.show(.semanticSearch, selecting: [])
            #expect(await HiddenWindows.waitUntil { page.messageLabel.stringValue == SemanticSearchViewController.Wording.noService })
            #expect(!page.table.usesAlternatingRowBackgroundColors)
            page.close()
        }

        /// The list ends where the path strip along the window's foot begins, whether the window starts on
        /// the page or the page takes the place of a folder's view (2026-11-27: the strip's path was written
        /// over a row of matches). The system fades a list that runs under the strip only in the first case,
        /// so no row may pass under it.
        @Test(arguments: [false, true]) func theListEndsWhereThePathStripBegins(reachedFromAFolder: Bool) async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.services.semanticSearch = StubSearch()
            let controller: BrowserWindowController
            if reachedFromAFolder {
                controller = makeBrowser(world, at: "/fixtures/a").0
            } else {
                controller = BrowserWindowController(services: world.services, location: .semanticSearch)
            }
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 814, height: 471))
            if reachedFromAFolder { controller.open(.semanticSearch) }
            let page = try #require(controller.content as? SemanticSearchViewController)
            #expect(await HiddenWindows.waitUntil { page.building == nil })
            await search("altos seating in the choir", on: page)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(controller.pathIsAtBottom && !controller.addressAccessory.isHidden)
            let strip = controller.addressAccessory.view
            let stripTop = strip.convert(strip.bounds, to: nil).maxY
            #expect(stripTop >= 27.5, "the strip's top is at \(stripTop)")
            let list = page.scrollView.convert(page.scrollView.bounds, to: nil)
            #expect(list.minY >= stripTop - 0.5, "the list starts \(list.minY) points above the window's foot, the strip's top is at \(stripTop)")
            #expect(page.scrollView.contentInsets.bottom == 0, "the list keeps \(page.scrollView.contentInsets.bottom) points empty at its end")
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }

        /// The columns fit the page's width, in a window of the usual size and in a narrow one: the table is
        /// never wider than the page, and every column, the score's too, is in sight.
        @Test func theColumnsFitThePage() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.services.semanticSearch = StubSearch()
            let controller = BrowserWindowController(services: world.services, location: .semanticSearch)
            let window = try #require(controller.window as? ExplorerWindow)
            let page = try #require(controller.content as? SemanticSearchViewController)
            for width in [814.0, 640.0, 1200.0] {
                try HiddenWindows.show(window, .offDisplay, size: NSSize(width: width, height: 471))
                window.contentView?.layoutSubtreeIfNeeded()
                await HiddenWindows.settle(0.1)
                let room = page.scrollView.contentView.bounds.width
                let columns = page.table.tableColumns.reduce(0) { $0 + $1.width } + CGFloat(page.table.numberOfColumns) * page.table.intercellSpacing.width
                #expect(columns <= room + 1, "window \(width): columns \(columns) in \(room)")
                #expect(page.table.frame.width <= room + 1, "window \(width): table \(page.table.frame.width) in \(room)")
            }
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }

        /// The Network page, too, ends where the path strip begins: it also takes the place of a folder's
        /// view, and gets none of the system's fade under the strip (found in review, 2026-11-27).
        @Test func theNetworkPageEndsWhereThePathStripBegins() throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let controller = makeBrowser(world, at: "/fixtures/a").0
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 814, height: 471))
            controller.open(.network)
            let page = try #require(controller.content as? NetworkViewController)
            window.contentView?.layoutSubtreeIfNeeded()
            let strip = controller.addressAccessory.view
            let stripTop = strip.convert(strip.bounds, to: nil).maxY
            let list = page.scrollView.convert(page.scrollView.bounds, to: nil)
            #expect(stripTop >= 27.5 && list.minY >= stripTop - 0.5, "the list starts at \(list.minY), the strip's top is at \(stripTop)")
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }

        /// Pictures of the page in a window, with nothing listed and with matches, for a look at them.
        @Test(.enabled(if: HiddenWindows.picturesPossible)) func picturesOfThePageEmptyAndWithMatches() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.services.semanticSearch = StubSearch()
            let controller = BrowserWindowController(services: world.services, location: .semanticSearch)
            let window = try #require(controller.window as? ExplorerWindow)
            window.appearance = NSAppearance(named: .darkAqua)
            window.setContentSize(NSSize(width: 814, height: 471))
            try HiddenWindows.show(window, .belowDesktop)
            let page = try #require(controller.content as? SemanticSearchViewController)
            #expect(await HiddenWindows.waitUntil { page.messageLabel.stringValue == SemanticSearchViewController.Wording.empty && page.building == nil })
            await HiddenWindows.settle(0.8)
            try HiddenWindows.checkNothingVisible()
            #expect(!page.table.usesAlternatingRowBackgroundColors)
            try HiddenWindows.saveSnapshot(window, named: "semantic-search-1-nothing-listed")
            await search("altos seating in the choir", on: page)
            await HiddenWindows.settle(0.8)
            #expect(page.table.usesAlternatingRowBackgroundColors)
            try HiddenWindows.saveSnapshot(window, named: "semantic-search-2-matches")
            controller.window?.close()
        }
    }
}
