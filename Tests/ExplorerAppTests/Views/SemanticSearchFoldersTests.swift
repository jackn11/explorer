import AppKit
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// The folders Semantic Search reads: chosen in a window of their own, behind the "Folders…" button of the
/// bar under the toolbar while a search by meaning is shown, and kept in the app's store; the usual places
/// for documents until any are chosen. Nothing is read: the search is a stand-in, the folder chooser the
/// test's recorder.
extension UITests {
    @Suite struct SemanticSearchFoldersTests {
        /// A search that only keeps its folders and notes every change of them.
        private nonisolated final class FoldersOnly: SemanticSearching, @unchecked Sendable {
            private let lock = NSLock()
            private var current: [URL]
            private var changes: [[URL]] = []
            init(_ folders: [URL]) { current = folders }
            var folders: [URL] { lock.withLock { current } }
            var chosen: [[URL]] { lock.withLock { changes } }
            func setFolders(_ folders: [URL]) {
                lock.withLock {
                    current = folders
                    changes.append(folders)
                }
            }
            func status() async -> SemanticIndexStatus { SemanticIndexStatus() }
            func build(fresh: Bool, onProgress: @escaping @Sendable (SemanticIndexStatus) -> Void) async -> SemanticIndexStatus { SemanticIndexStatus() }
            func search(_ query: String, limit: Int, within folders: [URL]?) async -> [SemanticMatch] { [] }
        }

        private func folder(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true) }

        @Test func theFoldersAreChosenInAWindowOfTheirOwn() async {
            let world = TestWorld()
            let search = FoldersOnly([folder("/fixtures/home/Documents")])
            world.services.semanticSearch = search
            let chooser = SemanticFoldersWindowController(services: world.services)
            chooser.refresh()
            #expect(chooser.folders.map(\.path) == ["/fixtures/home/Documents"])
            // Nothing is selected: there is nothing to take away yet.
            #expect(chooser.buttons.isEnabled(forSegment: 0) && !chooser.buttons.isEnabled(forSegment: 1))
            // Added in an Open panel: read from now on, and kept.
            world.windows.chosenFolders = [[folder("/fixtures/home/Notes")]]
            chooser.addFolders()
            #expect(await HiddenWindows.waitUntil { search.chosen.count == 1 })
            #expect(search.folders.map(\.path) == ["/fixtures/home/Documents", "/fixtures/home/Notes"])
            #expect(world.store.object(forKey: SemanticSearchFolders.key) as? [String] == ["/fixtures/home/Documents", "/fixtures/home/Notes"])
            #expect(chooser.folders.count == 2)
            // A folder already read is not added twice.
            world.windows.chosenFolders = [[folder("/fixtures/home/Notes")]]
            chooser.addFolders()
            #expect(await HiddenWindows.waitUntil { search.chosen.count == 2 })
            #expect(search.folders.count == 2)
            // Taken away: no longer read.
            chooser.table.selectRowIndexes([0], byExtendingSelection: false)
            #expect(chooser.buttons.isEnabled(forSegment: 1))
            chooser.removeSelectedFolders()
            #expect(search.folders.map(\.path) == ["/fixtures/home/Notes"])
            #expect(chooser.folders.map(\.path) == ["/fixtures/home/Notes"])
        }

        /// The bar's "Folders…" button, there while a search by meaning is shown, opens the folders by
        /// themselves. Explorer's settings are in its Settings window, not behind this button.
        @Test func theFoldersButtonOpensTheFoldersAndNothingElse() throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            world.services.semanticSearch = FoldersOnly([folder("/fixtures/home/Documents")])
            let (controller, _) = makeBrowser(world)
            controller.search("minutes")
            let button = controller.scopeBar.foldersButton
            // (Spotlight's search has Save and "+" there instead.)
            #expect(button.isHidden)
            controller.searchWith(.semantic)
            #expect(!button.isHidden && button.title == "Folders…")
            #expect(button.sendAction(button.action, to: button.target))
            #expect(world.windows.problems.isEmpty)
            #expect(world.windows.shown.count == 1)
            let shown = try #require(world.windows.shown.first)
            let chooser = try #require(SemanticFoldersWindowController.shared)
            #expect(shown === chooser.window)
            #expect(shown.title == "Semantic Search Folders")
            #expect(chooser.folders.map(\.path) == ["/fixtures/home/Documents"])
            // The list and its two buttons are all there is in it: none of the Settings window's boxes.
            let column = try #require(shown.contentView?.subviews.first as? NSStackView)
            #expect(column.arrangedSubviews == [chooser.scroll, chooser.buttons])
            // Pressed again, the same window is shown: there is one.
            #expect(button.sendAction(button.action, to: button.target))
            #expect(world.windows.shown.count == 2 && world.windows.shown.last === shown)
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }

        /// A look at the folders window (scripts/uitest.sh). Behind the wallpaper, never on screen.
        @Test(.enabled(if: HiddenWindows.picturesPossible)) func pictureOfTheFoldersWindow() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.services.semanticSearch = FoldersOnly([folder("/fixtures/home/Documents"), folder("/fixtures/home/Desktop"),
                                                         folder("/fixtures/home/Notes/Choir")])
            let chooser = SemanticFoldersWindowController(services: world.services)
            chooser.show()
            let window = try #require(chooser.window)
            chooser.table.selectRowIndexes([1], byExtendingSelection: false)
            try HiddenWindows.show(window, .belowDesktop)
            await HiddenWindows.settle(0.4)
            try HiddenWindows.checkNothingVisible()
            try HiddenWindows.saveSnapshot(window, named: "semantic-search-folders-window")
        }

        @Test func theUsualPlacesUntilFoldersAreChosen() {
            let world = TestWorld()
            let home = folder("/fixtures/home")
            #expect(SemanticSearchFolders.current(in: world.store, home: home).map(\.path)
                    == SemanticSearchFolders.defaultNames.map { "/fixtures/home/\($0)" })
            world.store.set(["/fixtures/home/Notes"], forKey: SemanticSearchFolders.key)
            #expect(SemanticSearchFolders.current(in: world.store, home: home).map(\.path) == ["/fixtures/home/Notes"])
        }
    }
}
