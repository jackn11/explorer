import AppKit
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// The folders Semantic Search reads: chosen in Explorer's Settings and kept in the app's store, the usual
/// places for documents until any are chosen. Nothing is read: the search is a stand-in, the folder chooser
/// the test's recorder.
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
            func search(_ query: String, limit: Int) async -> [SemanticMatch] { [] }
        }

        private func folder(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true) }

        @Test func theFoldersAreChosenInSettings() async {
            let world = TestWorld()
            let search = FoldersOnly([folder("/fixtures/home/Documents")])
            world.services.semanticSearch = search
            let settings = SettingsWindowController(services: world.services)
            settings.refresh()
            #expect(!settings.foldersScroll.isHidden)
            #expect(settings.folders.map(\.path) == ["/fixtures/home/Documents"])
            // Added in an Open panel: read from now on, and kept.
            world.windows.chosenFolders = [[folder("/fixtures/home/Notes")]]
            settings.addFolders()
            #expect(await HiddenWindows.waitUntil { search.chosen.count == 1 })
            #expect(search.folders.map(\.path) == ["/fixtures/home/Documents", "/fixtures/home/Notes"])
            #expect(world.store.object(forKey: SemanticSearchFolders.key) as? [String] == ["/fixtures/home/Documents", "/fixtures/home/Notes"])
            #expect(settings.folders.count == 2)
            // A folder already read is not added twice.
            world.windows.chosenFolders = [[folder("/fixtures/home/Notes")]]
            settings.addFolders()
            #expect(await HiddenWindows.waitUntil { search.chosen.count == 2 })
            #expect(search.folders.count == 2)
            // Taken away: no longer read.
            settings.foldersTable.selectRowIndexes([0], byExtendingSelection: false)
            settings.removeSelectedFolders()
            #expect(search.folders.map(\.path) == ["/fixtures/home/Notes"])
            // Without Semantic Search there is no list.
            world.services.semanticSearch = nil
            let without = SettingsWindowController(services: world.services)
            without.refresh()
            #expect(without.foldersScroll.isHidden && without.foldersTitle.isHidden)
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
