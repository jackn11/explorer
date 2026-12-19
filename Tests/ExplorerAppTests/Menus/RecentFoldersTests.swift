import AppKit
import Testing
@testable import ExplorerApp
@testable import ExplorerCore

extension UITests {
    /// Go > Recent Folders: Explorer's own list of the folders opened last.
    @Suite struct RecentFoldersTests {
        private func folder(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true) }

        @Test func theListKeepsTenFoldersNewestFirstWithoutDuplicates() {
            let recent = RecentFolders(store: MemoryStore(), persists: false)
            for number in 1...12 { recent.note(.folder(folder("/Volumes/Test/f\(number)"))) }
            #expect(recent.folders.count == 10)
            #expect(recent.folders.first?.lastPathComponent == "f12")
            #expect(recent.folders.last?.lastPathComponent == "f3")
            // Opening one that is in the list moves it to the top; the same folder written with a trailing
            // slash is the same folder.
            recent.note(.folder(URL(fileURLWithPath: "/Volumes/Test/f5/")))
            #expect(recent.folders.count == 10)
            #expect(recent.folders.map(\.lastPathComponent).prefix(2) == ["f5", "f12"])
        }

        @Test func onlyFoldersAreKept() {
            let recent = RecentFolders(store: MemoryStore(), persists: false)
            recent.note(.recents)
            recent.note(.computer)
            recent.note(.tag("Red"))
            recent.note(.search("report", .thisMac))
            #expect(recent.folders.isEmpty)
        }

        @Test func theListIsStoredOnlyWhenInterfaceStateIsSaved() {
            let store = MemoryStore()
            let unsaved = RecentFolders(store: store, persists: false)
            unsaved.note(.folder(folder("/Volumes/Test/a")))
            #expect(store.object(forKey: RecentFolders.storeKey) == nil)

            let saved = RecentFolders(store: store, persists: true)
            saved.note(.folder(folder("/Volumes/Test/a")))
            saved.note(.folder(folder("/Volumes/Test/b")))
            #expect(store.object(forKey: RecentFolders.storeKey) as? [String] == ["/Volumes/Test/b", "/Volumes/Test/a"])
            // The next launch reads it back.
            #expect(RecentFolders(store: store, persists: true).folders.map(\.path) == ["/Volumes/Test/b", "/Volumes/Test/a"])
            saved.clear()
            #expect(store.object(forKey: RecentFolders.storeKey) as? [String] == [])
        }

        @Test func theMenuListsTheFoldersThenClearMenuAndOpensWhatIsChosen() throws {
            let world = TestWorld()
            let recent = RecentFolders(store: world.store, persists: false)
            recent.note(.folder(folder("/Volumes/Test/Reports")))
            recent.note(.folder(folder("/Volumes/Test/Pictures")))
            var opened: [URL] = []
            let filler = RecentFoldersMenu(recent: recent, icons: world.icons) { opened.append($0) }
            let bar = MainMenu.make()
            filler.attach(to: bar)
            let go = try #require(bar.items.first { $0.title == "Go" }?.submenu)
            let submenu = try #require(go.items.first { $0.title == "Recent Folders" }?.submenu)
            #expect(submenu.delegate === filler)

            submenu.delegate?.menuNeedsUpdate?(submenu)
            #expect(submenu.items.map { $0.isSeparatorItem ? "-" : $0.title } == ["Pictures", "Reports", "-", "Clear Menu"])
            #expect(submenu.items[0].image != nil)
            // Without this macOS 27 leaves the folders' icons out of the menu.
            if #available(macOS 27.0, *) { #expect(submenu.items[0].preferredImageVisibility == .visible) }
            let first = submenu.items[0]
            #expect(NSApp.sendAction(try #require(first.action), to: first.target, from: first))
            #expect(opened == [folder("/Volumes/Test/Pictures")])

            // Clear Menu empties the list; the menu then holds only Clear Menu, which cannot be chosen.
            let clear = try #require(submenu.items.last)
            #expect(filler.validateMenuItem(clear))
            #expect(NSApp.sendAction(try #require(clear.action), to: clear.target, from: clear))
            #expect(recent.folders.isEmpty)
            submenu.delegate?.menuNeedsUpdate?(submenu)
            #expect(submenu.items.map(\.title) == ["Clear Menu"])
            #expect(!filler.validateMenuItem(try #require(submenu.items.last)))
        }
    }
}
