import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

extension UITests {
    /// Explorer > Settings… and Edit > Show Clipboard: two small windows of the app's own.
    @Suite struct SettingsAndClipboardTests {
        /// The Settings window holds Explorer's own settings and nothing else: its boxes say what they are,
        /// change them, and follow a change made elsewhere.
        @Test func theSettingsWindowChangesExplorersOwnSettings() throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            let controller = SettingsWindowController(services: world.services)
            controller.show()
            #expect(world.windows.shown.count == 1)
            #expect(world.windows.problems.isEmpty)
            #expect(controller.window?.title == "Explorer Settings")
            // Off until it is chosen: opening Explorer never brings old tabs back.
            #expect(controller.reopensWindowsBox.state == .off)
            #expect(controller.hiddenFilesBox.state == .off)

            controller.hiddenFilesBox.state = .on
            controller.boxChanged(controller.hiddenFilesBox)
            #expect(world.settings.current.showsHiddenFiles)
            controller.reopensWindowsBox.state = .on
            controller.boxChanged(controller.reopensWindowsBox)
            #expect(world.settings.current.reopensWindows)

            // Changed somewhere else (Shift-Command-Period in a window): the box follows.
            world.settings.update { $0.showsHiddenFiles = false }
            #expect(controller.hiddenFilesBox.state == .off)
            // The boxes are all there is in it: no words about Finder's settings, no list of folders.
            let column = try #require(controller.window?.contentView?.subviews.first as? NSStackView)
            #expect(column.arrangedSubviews == [controller.reopensWindowsBox, controller.hiddenFilesBox, controller.returnOpensBox,
                                                controller.sidebarBox, controller.picturesBox, controller.updatesBox, controller.fileViewerBox])
            // (No search by meaning in this world: its box is not shown.)
            #expect(controller.picturesBox.isHidden)
            // The window is as tall as the boxes it shows: a box that does not apply here (there is nothing
            // to look for updates with) leaves no gap, and the margin under the last box is the one over
            // the first.
            #expect(controller.updatesBox.isHidden && !controller.fileViewerBox.isHidden)
            let content = try #require(controller.window?.contentView)
            content.layoutSubtreeIfNeeded()
            let first = controller.reopensWindowsBox.convert(controller.reopensWindowsBox.bounds, to: content)
            let last = controller.fileViewerBox.convert(controller.fileViewerBox.bounds, to: content)
            #expect(abs((content.bounds.maxY - first.maxY) - last.minY) <= 2)
            try HiddenWindows.checkNothingVisible()
        }

        /// A look at the Settings window (scripts/uitest.sh). Behind the wallpaper, never on screen.
        @Test(.enabled(if: HiddenWindows.picturesPossible)) func pictureOfTheSettingsWindow() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            // (With a search by meaning, so that its box is in the picture.)
            world.services.semanticSearch = PicturesOnly(reads: true)
            let controller = SettingsWindowController(services: world.services)
            controller.show()
            let window = try #require(controller.window)
            try HiddenWindows.show(window, .belowDesktop)
            await HiddenWindows.settle(0.4)
            try HiddenWindows.checkNothingVisible()
            try HiddenWindows.saveSnapshot(window, named: "settings-window")
        }

        /// The box for Finder's sidebar is the yes given once: off where the list cannot be changed;
        /// ticked, Explorer no longer asks; unticked, it asks again.
        /// A search by meaning that only keeps whether it reads pictures by what they show, and notes each
        /// time it is told.
        private nonisolated final class PicturesOnly: SemanticSearching, @unchecked Sendable {
            private let lock = NSLock()
            private var reads: Bool
            private var told: [Bool] = []
            init(reads: Bool) { self.reads = reads }
            var folders: [URL] { [] }
            var readsPictures: Bool { lock.withLock { reads } }
            var choices: [Bool] { lock.withLock { told } }
            func setPictures(_ wanted: Bool) {
                lock.withLock {
                    reads = wanted
                    told.append(wanted)
                }
            }
            func status() async -> SemanticIndexStatus { SemanticIndexStatus() }
            func build(fresh: Bool, onProgress: @escaping @Sendable (SemanticIndexStatus) -> Void) async -> SemanticIndexStatus { SemanticIndexStatus() }
            func search(_ query: String, limit: Int) async -> [SemanticMatch] { [] }
        }

        /// Pictures by what they show: the box says what the search does now (it decides by itself until
        /// the box is used), and using it is kept and told to the search.
        @Test func theBoxForPicturesSaysAndChangesWhatSemanticSearchReads() {
            let world = TestWorld()
            let search = PicturesOnly(reads: true)
            world.services.semanticSearch = search
            let controller = SettingsWindowController(services: world.services)
            controller.refresh()
            #expect(!controller.picturesBox.isHidden && controller.picturesBox.state == .on)
            #expect(SemanticSearchPictures.chosen(in: world.services.store) == nil)
            controller.picturesBox.state = .off
            controller.boxChanged(controller.picturesBox)
            #expect(SemanticSearchPictures.chosen(in: world.services.store) == false && search.choices == [false])
            controller.picturesBox.state = .on
            controller.boxChanged(controller.picturesBox)
            #expect(SemanticSearchPictures.chosen(in: world.services.store) == true && search.choices == [false, true])
            // Where the search does not read pictures that way (little room on the disk, say), the box is clear.
            world.services.semanticSearch = PicturesOnly(reads: false)
            let other = SettingsWindowController(services: world.services)
            other.refresh()
            #expect(other.picturesBox.state == .off)
        }

        @Test func theSidebarBoxIsTheYesGivenOnce() {
            let world = TestWorld()
            let plain = SettingsWindowController(services: world.services)
            plain.refresh()
            #expect(!plain.sidebarBox.isEnabled)
            world.services.sidebarFavorites = RecordingFavorites()
            let controller = SettingsWindowController(services: world.services)
            controller.refresh()
            #expect(controller.sidebarBox.isEnabled)
            #expect(controller.sidebarBox.state == .off)
            controller.sidebarBox.state = .on
            controller.boxChanged(controller.sidebarBox)
            #expect(world.store.object(forKey: SidebarFavorites.consentKey) as? Bool == true)
            controller.sidebarBox.state = .off
            controller.boxChanged(controller.sidebarBox)
            #expect(world.store.object(forKey: SidebarFavorites.consentKey) == nil)
        }

        /// Hidden files are one setting for every window: changed in the Settings window (or with the key
        /// in one window), every window shows or hides them.
        @Test func hiddenFilesAreOneSettingForEveryWindow() {
            let world = TestWorld()
            let (first, _) = makeBrowser(world, at: "/fixtures/a")
            let (second, _) = makeBrowser(world, at: "/fixtures/b")
            #expect(!first.state.showsHidden && !second.state.showsHidden)
            world.settings.update { $0.showsHiddenFiles = true }
            #expect(first.state.showsHidden && second.state.showsHidden)
            first.toggleHiddenFiles(nil)
            #expect(!first.state.showsHidden && !second.state.showsHidden)
            #expect(!world.settings.current.showsHiddenFiles)
            first.window?.close()
            second.window?.close()
        }

        /// The Clipboard window shows what is on the clipboard (the test's own): nothing, text, files by
        /// name; and Finder's line under it.
        @Test func theClipboardWindowShowsWhatIsOnTheClipboard() throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            world.pasteboard.clearContents()
            let controller = ClipboardWindowController(services: world.services)
            #expect(!controller.isShown)
            controller.show()
            #expect(controller.isShown)
            #expect(controller.panel?.title == "Clipboard")
            #expect(world.windows.shown.count == 1)
            #expect(controller.contents == .nothing)
            #expect(controller.kindLabel.stringValue == "Clipboard contents: none")

            world.pasteboard.clearContents()
            world.pasteboard.setString("some words", forType: .string)
            controller.refresh()
            #expect(controller.contents == .text("some words"))
            #expect(controller.textView.string == "some words")
            #expect(controller.kindLabel.stringValue == "Clipboard contents: text")

            world.pasteboard.clearContents()
            world.pasteboard.writeObjects([URL(fileURLWithPath: "/fixtures/a/report.pdf") as NSURL, URL(fileURLWithPath: "/fixtures/a/notes.txt") as NSURL])
            controller.refresh()
            #expect(controller.contents == .items(["report.pdf", "notes.txt"]))
            #expect(controller.textView.string == "report.pdf\nnotes.txt")
            #expect(controller.kindLabel.stringValue == "Clipboard contents: 2 items")

            // Hidden: nothing is read any more.
            controller.hide()
            #expect(!controller.isShown)
            world.pasteboard.clearContents()
            controller.refresh()
            #expect(controller.contents == .items(["report.pdf", "notes.txt"]))
            try HiddenWindows.checkNothingVisible()
        }

        @Test func theWordsForWhatTheClipboardHolds() {
            #expect(ClipboardWindowController.Contents.nothing.kind == "none")
            #expect(ClipboardWindowController.Contents.unknown.kind == "unknown")
            #expect(ClipboardWindowController.Contents.items(["a"]).kind == "1 item")
            #expect(ClipboardWindowController.Contents.picture.kind == "picture")
        }

        /// The menus: Settings… with Command-comma in the app's menu, Show Clipboard in the Edit menu.
        @Test func theMenusHaveSettingsAndShowClipboard() throws {
            let bar = MainMenu.make()
            let settings = try #require(bar.item(withTitle: "Explorer")?.submenu?.items.first { $0.title == "Settings…" })
            #expect(settings.keyEquivalent == "," && settings.keyEquivalentModifierMask == [.command])
            #expect(bar.item(withTitle: "Edit")?.submenu?.items.contains { $0.title == "Show Clipboard" } == true)
        }
    }
}
