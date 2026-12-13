import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

extension UITests {
    /// The path along the foot of the window, where Finder's path bar is, and at its height: the editable
    /// path, always there; holding Option (or Control) alone shows the folders to click instead.
    @Suite struct PathAtBottomTests {
        private func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }

        private func identifiers(_ controller: BrowserWindowController) -> [NSToolbarItem.Identifier] {
            controller.toolbarController.toolbar.items.map(\.itemIdentifier)
        }

        /// A window has no address bar in its toolbar: the bar stands along the foot of the window in a
        /// strip like Finder's path bar (28 points tall, from the sidebar's edge to the window's, flush with
        /// the window's foot), Finder's own path bar is not shown as well, and the toolbar shows the
        /// window's title. It is the same bar: Go to Folder puts the keyboard in it with the whole path, and
        /// a path typed there is gone to. Nothing has to be switched on for it.
        @Test func theAddressBarStandsAlongTheFootOfTheWindow() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try BrowserScratch()
            let inner = try scratch.makeFolder("Inner")
            var settings = BrowserSettings()
            #expect(settings.showsPathAtBottom)
            settings.showsPathBar = true
            let world = TestWorld(settings: settings)
            let (controller, _) = makeBrowser(world, at: scratch.url.path)
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1000, height: 600))
            window.contentView?.layoutSubtreeIfNeeded()

            #expect(controller.pathIsAtBottom)
            #expect(identifiers(controller) == BrowserToolbarController.defaultItemsWithoutAddress)
            #expect(controller.toolbarController.addressItem == nil)
            #expect(window.titleVisibility == .visible)
            #expect(window.title == scratch.url.lastPathComponent)
            let bar = controller.addressBar.view
            #expect(controller.addressAccessory.holds(bar))
            #expect(!controller.addressAccessory.isHidden)
            #expect(controller.pathBar.isHidden)
            #expect(bar.isInBottomBar && !bar.drawsCapsule)
            // Finder's strip: 28 points tall, flush with the window's foot, from the sidebar's edge to the
            // window's (none of the margins the system keeps around such a strip by default).
            let place = frame(bar)
            #expect(PathBarController.height == 28)
            #expect(place.height == 28)
            #expect(abs(place.minY) <= 0.5, "the bar starts \(place.minY) points above the window's foot")
            let sidebarEdge = frame(controller.sidebar.viewController.view).maxX
            #expect(abs(place.minX - sidebarEdge) <= 1, "the bar starts at \(place.minX), the sidebar ends at \(sidebarEdge)")
            #expect(abs(place.maxX - window.frame.width) <= 0.5, "the bar ends at \(place.maxX) in a window \(window.frame.width) wide")
            // The hairline along the strip's top, over its whole width, above the bar.
            let strip = controller.addressAccessory.view
            let line = try #require(strip.subviews.first { $0 is HairlineView })
            #expect(!line.isHidden && frame(line).height == 1 && frame(line).width == place.width, "the line is at \(frame(line))")
            #expect(abs(frame(line).maxY - place.maxY) <= 0.5, "the line's top is at \(frame(line).maxY), the strip's at \(place.maxY)")
            #expect(strip.subviews.last === line)
            #expect(controller.addressBar.field.stringValue == scratch.url.path)
            #expect(controller.addressBar.field.font?.pointSize == AddressBarView.bottomTextSize)
            // Finder's path bar does not come up with Option either.
            controller.modifiersChanged([.option])
            #expect(controller.pathBar.isHidden)
            controller.modifiersChanged([])
            // View > Show Path Bar has nothing to show or hide there.
            let item = NSMenuItem(title: "Show Path Bar", action: #selector(BrowserWindowController.togglePathBar(_:)), keyEquivalent: "")
            #expect(!controller.validateUserInterfaceItem(item))
            #expect(item.isHidden)

            // Go to Folder: the keyboard is in the bar, the whole path in it; a path typed is gone to.
            controller.focusAddressBar(nil)
            #expect(controller.addressBar.isEditing)
            let editor = try #require(controller.addressBar.field.currentEditor())
            #expect(editor.string == scratch.url.path)
            HiddenWindows.type("/Inner", into: window)
            #expect(editor.string == inner.path)
            HiddenWindows.key("\r", keyCode: 36, in: window)
            #expect(await HiddenWindows.waitUntil(5) { controller.location == .folder(inner) })
            #expect(controller.addressBar.field.stringValue == inner.path)
            #expect(window.title == "Inner")
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }

        /// The toolbar's own place for the bar is still built (nothing in the app switches to it): the bar of
        /// each open window goes into its toolbar and comes back to the foot of its window, the toolbar as it
        /// was.
        @Test func theBarCanStillStandInTheToolbarAndComeBack() async throws {
            defer { HiddenWindows.closeAll() }
            var inToolbar = BrowserSettings()
            inToolbar.showsPathAtBottom = false
            let world = TestWorld(settings: inToolbar)
            let (first, _) = makeBrowser(world, at: "/fixtures/a")
            let (second, _) = makeBrowser(world, at: "/fixtures/b")
            for controller in [first, second] {
                let window = try #require(controller.window as? ExplorerWindow)
                try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1000, height: 600))
            }
            for controller in [first, second] {
                #expect(identifiers(controller) == BrowserToolbarController.defaultItems)
                #expect(controller.toolbarController.addressItem?.view === controller.addressBar.view)
                #expect(controller.window?.titleVisibility == .hidden)
                #expect(controller.addressAccessory.isHidden)
            }
            world.settings.update { $0.showsPathAtBottom = true }
            for controller in [first, second] {
                #expect(controller.pathIsAtBottom)
                #expect(identifiers(controller) == BrowserToolbarController.defaultItemsWithoutAddress)
                #expect(controller.addressAccessory.holds(controller.addressBar.view))
                #expect(!controller.addressAccessory.isHidden)
                #expect(controller.window?.titleVisibility == .visible)
                // Nothing of the toolbar's holds the bar to a width any more.
                let held = controller.addressBar.view.constraints.compactMap(\.identifier).filter(BrowserToolbarController.addressWidthConstraints.contains)
                #expect(held.isEmpty, "\(held)")
            }
            #expect(first.addressBar.field.stringValue == "/fixtures/a" && second.addressBar.field.stringValue == "/fixtures/b")
            world.settings.update { $0.showsPathAtBottom = false }
            for controller in [first, second] {
                #expect(!controller.pathIsAtBottom)
                #expect(identifiers(controller) == BrowserToolbarController.defaultItems)
                let bar = controller.addressBar.view
                #expect(controller.toolbarController.addressItem?.view === bar, "the bar is back in its own window's toolbar")
                #expect(!controller.addressAccessory.holds(bar))
                #expect(controller.addressAccessory.isHidden)
                #expect(!bar.isInBottomBar)
                #expect(bar.constraints.contains { $0.identifier == "AddressMinimumWidth" && $0.isActive })
                #expect(controller.window?.titleVisibility == .hidden)
                #expect(controller.addressBar.field.font?.pointSize == NSFont.systemFontSize)
            }
            // And it still takes the keyboard there (once the toolbar has put its items in place).
            first.window?.layoutIfNeeded()
            #expect(await HiddenWindows.waitUntil(3) { first.addressBar.view.window != nil })
            first.focusAddressBar(nil)
            #expect(first.addressBar.isEditing)
            try HiddenWindows.checkNothingVisible()
            first.window?.close()
            second.window?.close()
        }

        /// At the foot of the window the list of suggestions opens above the bar (under it there is the
        /// status bar and the window's edge); in the toolbar it hangs under the bar as before.
        @Test(arguments: [true, false]) func theSuggestionsOpenAwayFromTheWindowsEdge(atBottom: Bool) async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try BrowserScratch()
            for name in ["Alpha", "Beta", "Gamma"] { try scratch.makeFolder(name) }
            var settings = BrowserSettings()
            settings.showsPathAtBottom = atBottom
            let world = TestWorld(settings: settings)
            let (controller, _) = makeBrowser(world, at: scratch.url.path)
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1000, height: 600))
            window.contentView?.layoutSubtreeIfNeeded()
            controller.focusAddressBar(nil)
            HiddenWindows.type("/", into: window)
            #expect(await HiddenWindows.waitUntil(5) { controller.addressBar.suggestions.count == 3 })
            let bar = window.convertToScreen(frame(controller.addressBar.view))
            let list = controller.addressBar.panel.frame
            if atBottom {
                #expect(list.minY >= bar.maxY, "the list starts at \(list.minY), the bar ends at \(bar.maxY)")
            } else {
                #expect(list.maxY <= bar.maxY, "the list ends at \(list.maxY), the bar at \(bar.maxY)")
                #expect(list.minY < bar.minY)
            }
            HiddenWindows.key("\u{1b}", keyCode: 53, in: window)
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }

        /// A path too long for the window is cut in the strip, as text and as folders: it never makes the
        /// window wider (the folders did: a window 814 points wide grew to 1,316 when their key was held on a
        /// deep folder). The same for Finder's path bar where it stands by itself.
        @Test(arguments: [true, false]) func aLongPathNeverMakesTheWindowWider(atBottom: Bool) async throws {
            defer { HiddenWindows.closeAll() }
            var settings = BrowserSettings()
            settings.showsPathAtBottom = atBottom
            settings.showsPathBar = true
            let world = TestWorld(settings: settings)
            let deep = "/fixtures/" + (1...14).map { "a folder with a long name \($0)" }.joined(separator: "/")
            let (controller, _) = makeBrowser(world, at: deep)
            controller.foldersDelay = .zero
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 814, height: 471))
            window.makeFirstResponder(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            await HiddenWindows.settle(0.3)
            #expect(window.frame.width == 814)
            if atBottom {
                controller.modifiersChanged([.option])
                await controller.foldersSwitch?.value
                #expect(controller.addressAccessory.showsFolders)
                #expect(controller.folderBar.components.count == 16)
            } else {
                #expect(!controller.pathBar.isHidden)
                #expect(controller.pathBar.components.count == 16)
            }
            window.contentView?.layoutSubtreeIfNeeded()
            await HiddenWindows.settle(0.3)
            #expect(window.frame.width == 814, "the window is \(window.frame.width) points wide")
            let shown = atBottom ? controller.folderBar.pathControl : controller.pathBar.pathControl
            #expect(frame(shown).maxX <= 814)
            controller.modifiersChanged([])
            controller.window?.close()
        }

        /// A key let go while a menu is open (a Control-click's) or during a drag is never told to the window:
        /// for as long as the strip shows the folders it asks the system, and it shows the path again when
        /// the key is no longer held alone. A key let go before the strip has switched never switches it.
        @Test func theFoldersGoWhenTheKeyWasLetGoWithoutTheWindowHearing() async throws {
            defer { HiddenWindows.closeAll() }
            final class Keys: @unchecked Sendable { var held: NSEvent.ModifierFlags = [] }
            let keys = Keys()
            let world = TestWorld()
            world.services.heldModifiers = { keys.held }
            let (controller, _) = makeBrowser(world, at: "/fixtures/a/b")
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1000, height: 600))
            window.contentView?.layoutSubtreeIfNeeded()
            controller.foldersDelay = .zero
            controller.foldersWatchInterval = 0.02
            let strip = controller.addressAccessory

            keys.held = [.control]
            controller.modifiersChanged([.control])
            await controller.foldersSwitch?.value
            #expect(strip.showsFolders)
            // Held: there after many a look.
            await HiddenWindows.settle(0.2)
            #expect(strip.showsFolders)
            // Let go behind a menu: the window hears nothing, the strip finds out.
            keys.held = []
            #expect(await HiddenWindows.waitUntil(2) { !strip.showsFolders })
            #expect(!controller.wantsFolders)
            #expect(!controller.addressBar.view.isHidden)

            // Another key joined it unheard: no longer the folders key.
            keys.held = [.option]
            controller.modifiersChanged([.option])
            await controller.foldersSwitch?.value
            #expect(strip.showsFolders)
            keys.held = [.option, .command]
            #expect(await HiddenWindows.waitUntil(2) { !strip.showsFolders })

            // Let go before the strip has switched: it does not switch.
            controller.foldersDelay = .milliseconds(60)
            keys.held = [.control]
            controller.modifiersChanged([.control])
            let pending = controller.foldersSwitch
            #expect(pending != nil)
            keys.held = []
            await pending?.value
            #expect(!strip.showsFolders && !controller.wantsFolders)
            controller.modifiersChanged([])
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }

        /// A place that is no folder (Recents, AirDrop) has folders to show only for a selected item: with
        /// nothing selected the strip keeps the place's name while the key is held, and shows the way to
        /// an item as soon as one is selected.
        @Test func aPlaceThatIsNoFolderKeepsItsNameUntilAnItemIsSelected() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let (controller, files) = makeBrowser(world, at: "/fixtures/a")
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1000, height: 600))
            window.makeFirstResponder(nil)
            controller.foldersDelay = .zero
            let strip = controller.addressAccessory
            controller.open(.recents)
            #expect(controller.location == .recents)
            controller.modifiersChanged([.option])
            await controller.foldersSwitch?.value
            #expect(controller.wantsFolders)
            #expect(!strip.showsFolders && !controller.addressBar.view.isHidden)
            files.userSelects([FileItem.fixture("/fixtures/a/Quarterly report.pdf")])
            #expect(strip.showsFolders)
            #expect(controller.folderBar.components.map(\.url.path) == ["/", "/fixtures", "/fixtures/a", "/fixtures/a/Quarterly report.pdf"])
            files.userSelects([])
            #expect(!strip.showsFolders && !controller.addressBar.view.isHidden)
            controller.modifiersChanged([])
            #expect(!controller.wantsFolders && !strip.showsFolders)
            controller.window?.close()
        }

        /// In Recents the strip shows the path of the file selected there: the one item selected, by its
        /// whole path; the place's name again when nothing or more than one item is selected. The same in the
        /// other places that are no folder (a search, a tag, Shared). In a folder the strip keeps the
        /// folder's own path whatever is selected.
        @Test(arguments: [Location.recents, .shared, .tag("Red"), .search("report", .thisMac)])
        func inAPlaceThatIsNoFolderTheStripShowsThePathOfTheFileSelected(place: Location) async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let (controller, files) = makeBrowser(world, at: "/fixtures/a")
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1000, height: 600))
            window.makeFirstResponder(nil)
            let bar = controller.addressBar
            let report = FileItem.fixture("/fixtures/a/Quarterly report.pdf")
            let notes = FileItem.fixture("/fixtures/b/notes.txt")

            // A folder: its own path, whatever is selected.
            files.userSelects([report])
            #expect(bar.content == .path("/fixtures/a"))
            #expect(bar.field.stringValue == "/fixtures/a")

            files.userSelects([])
            controller.open(place)
            #expect(controller.location == place)
            let name = PlaceTitle.name(of: place)
            #expect(bar.content == .place(name))
            #expect(bar.field.stringValue == name)
            // One file selected: its path, in the strip at the window's foot.
            files.userSelects([report])
            #expect(bar.content == .item("/fixtures/a/Quarterly report.pdf", isFolder: false))
            #expect(bar.field.stringValue == "/fixtures/a/Quarterly report.pdf")
            #expect(controller.addressAccessory.holds(bar.view) && !bar.view.isHidden)
            // Another: that one's.
            files.userSelects([notes])
            #expect(bar.field.stringValue == "/fixtures/b/notes.txt")
            // Two, and none: the place's name.
            files.userSelects([report, notes])
            #expect(bar.content == .place(name))
            files.userSelects([])
            #expect(bar.content == .place(name))
            #expect(bar.field.stringValue == name)
            // The window's title stays the place's.
            files.userSelects([report])
            #expect(window.title == name)
            // Go to Folder with a file selected: the bar holds the file's path, and Esc brings it back as
            // it was shown.
            controller.focusAddressBar(nil)
            #expect(bar.isEditing)
            #expect(bar.field.currentEditor()?.string == "/fixtures/a/Quarterly report.pdf")
            HiddenWindows.key("\u{1b}", keyCode: 53, in: window)
            #expect(!bar.isEditing)
            #expect(bar.field.stringValue == "/fixtures/a/Quarterly report.pdf")
            // Back in a folder: the folder's path, with the file still selected.
            controller.open(folderPlace("/fixtures/b"))
            files.userSelects([notes])
            #expect(bar.content == .path("/fixtures/b"))
            controller.window?.close()
        }

        /// A window comes up with the keyboard where it was before the path stood in the window's content:
        /// not in the path. (A window with nothing holding the keyboard looks for a view to give it to, and
        /// the path's field was the first it found: windows on a file view that had not taken the keyboard
        /// came up with the path being edited, and the key that copies the path typed into it instead.)
        @Test func aWindowDoesNotComeUpWithItsPathBeingEdited() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let (controller, files) = makeBrowser(world, at: "/fixtures/a")
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1000, height: 600))
            window.contentView?.layoutSubtreeIfNeeded()
            await HiddenWindows.settle(0.3)
            #expect(controller.pathIsAtBottom)
            #expect(!controller.addressBar.isEditing)
            #expect(controller.addressBar.field.currentEditor() == nil)
            // The key that copies the path copies it (it would be the text's, were the path being edited).
            world.pasteboard.clearContents()
            files.userSelects([FileItem.fixture("/fixtures/a/Quarterly report.pdf")])
            HiddenWindows.key("\u{3}", keyCode: 8, modifiers: [.control], in: window)
            #expect(world.pasteboard.string(forType: .string) == "/fixtures/a/Quarterly report.pdf")
            // Asked for, the bar takes the keyboard as before; a click in it does the same.
            controller.focusAddressBar(nil)
            #expect(controller.addressBar.isEditing)
            HiddenWindows.key("\u{1b}", keyCode: 53, in: window)
            #expect(!controller.addressBar.isEditing)
            let field = controller.addressBar.field
            HiddenWindows.click(field, at: NSPoint(x: field.bounds.midX, y: field.bounds.midY))
            #expect(controller.addressBar.isEditing)
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }

        /// A semantic search that exists: the toolbar then has its button, as the real app's has.
        private nonisolated final class QuietSemanticSearch: SemanticSearching, @unchecked Sendable {
            let folders: [URL] = []
            func status() async -> SemanticIndexStatus { SemanticIndexStatus() }
            func build(fresh: Bool, onProgress: @escaping @Sendable (SemanticIndexStatus) -> Void) async -> SemanticIndexStatus {
                SemanticIndexStatus()
            }
            func search(_ query: String, limit: Int, within folders: [URL]?) async -> [SemanticMatch] { [] }
        }

        /// The toolbar without the address bar at the widths a window goes through, wide to narrow and back,
        /// with the Semantic Search button and without: Back and Forward, the view buttons (four, or the one
        /// they fold into) and the search (a field, or its round button) are in the toolbar at every width,
        /// and a width looks the same reached from above as from below.
        @Test(arguments: [false, true]) func theToolbarWithoutTheAddressBarAtEveryWidth(semantic: Bool) async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            if semantic { world.services.semanticSearch = QuietSemanticSearch() }
            let (controller, _) = makeBrowser(world, at: "/fixtures/a")
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1400, height: 500))
            await HiddenWindows.settle(0.4)
            let toolbar = try #require(window.toolbar)
            let bar = controller.toolbarController
            let all = toolbar.items.map(\.itemIdentifier)
            #expect(all == bar.ownDefaultItems)
            func state() -> (text: String, shown: [NSToolbarItem.Identifier]) {
                window.contentView?.layoutSubtreeIfNeeded()
                let shown = toolbar.visibleItems?.map(\.itemIdentifier) ?? []
                let field = bar.searchItem?.searchField
                let fieldWidth = field.flatMap { $0.window === window ? $0.convert($0.bounds, to: nil).width : nil }
                let search = fieldWidth.map { $0 > 60 ? "field \(Int($0.rounded()))" : "button" } ?? "button"
                let views = bar.viewGroup?.controlRepresentation == .collapsed ? "folded" : "four"
                let hiddenItems = all.filter { !shown.contains($0) }.map(\.rawValue)
                return ("search \(search), view buttons \(views), not shown \(hiddenItems)", shown)
            }
            let widths: [CGFloat] = [1400, 1300, 1200, 1150, 1100, 1050, 1000, 950, 900, 850, 814, 780, 740, 700]
            var down: [CGFloat: String] = [:]
            for width in widths {
                window.setContentSize(NSSize(width: width, height: 500))
                await HiddenWindows.settle(0.2)
                let now = state()
                down[width] = now.text
                print("toolbar without address bar, semantic \(semantic), window \(Int(width)): \(now.text)")
                #expect(now.shown.contains(BrowserToolbarController.navigation), "at \(Int(width)) Back and Forward are gone")
                #expect(now.shown.contains(BrowserToolbarController.viewSwitcher), "at \(Int(width)) the view buttons are gone")
                #expect(now.shown.contains(BrowserToolbarController.search), "at \(Int(width)) the search is gone")
            }
            for width in widths.reversed() {
                window.setContentSize(NSSize(width: width, height: 500))
                await HiddenWindows.settle(0.2)
                let now = state()
                print("toolbar without address bar, semantic \(semantic), back at \(Int(width)): \(now.text)")
                #expect(now.text == down[width], "at \(Int(width)) on the way back: \(now.text); on the way down: \(down[width] ?? "")")
            }
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }

        /// It is how the app is, not a setting: nothing stores it, so nothing stored can switch it off (a
        /// "false" written while it was a box in Settings, for one build, is not read).
        @Test func whereThePathStandsIsNotASetting() {
            #expect(BrowserSettings().showsPathAtBottom)
            #expect(BrowserSettings().dictionary()["showsPathAtBottom"] == nil)
            var stored = BrowserSettings().dictionary()
            stored["showsPathAtBottom"] = false
            #expect(BrowserSettings(dictionary: stored, startingFrom: BrowserSettings()).showsPathAtBottom)
        }

        /// Holding the folders key alone (Option, or Control) switches
        /// the strip to Finder's path bar: the folders on the way to the folder shown, each to be clicked.
        /// A click on one goes there, also with Control held; letting the key go brings the path back as
        /// text. A shortcut pressed with the key does not switch the strip, nor does the key while a path is
        /// being typed.
        @Test func holdingTheFoldersKeyShowsFindersPathBarInTheStrip() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let (controller, _) = makeBrowser(world, at: "/fixtures/a/b")
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1000, height: 600))
            window.contentView?.layoutSubtreeIfNeeded()
            controller.foldersDelay = .zero
            let strip = controller.addressAccessory
            let bar = controller.addressBar.view
            // (The stand-in file view takes no keyboard, so the window gave it to the bar: here the files
            // have it, as in the app.)
            window.makeFirstResponder(nil)
            #expect(!controller.addressBar.isEditing)
            #expect(!strip.showsFolders && !bar.isHidden)
            #expect(BrowserWindowController.isFoldersKey([.option]) && BrowserWindowController.isFoldersKey([.control]))
            #expect(!BrowserWindowController.isFoldersKey([.option, .command]) && !BrowserWindowController.isFoldersKey([.shift])
                && !BrowserWindowController.isFoldersKey([]) && !BrowserWindowController.isFoldersKey([.control, .option]))

            for key in [NSEvent.ModifierFlags.option, .control] {
                controller.modifiersChanged(key)
                await controller.foldersSwitch?.value
                #expect(strip.showsFolders, "\(key)")
                #expect(bar.isHidden)
                #expect(!controller.folderBar.view.isHidden)
                #expect(controller.folderBar.components.map(\.url.path) == ["/", "/fixtures", "/fixtures/a", "/fixtures/a/b"])
                // As tall as the strip, in the same place.
                #expect(frame(controller.folderBar.view) == frame(strip.view))
                controller.modifiersChanged([])
                #expect(!strip.showsFolders && !bar.isHidden)
                #expect(controller.folderBar.view.isHidden)
            }

            // A click on a folder goes there; the strip keeps showing the folders while the key is held.
            controller.modifiersChanged([.control])
            await controller.foldersSwitch?.value
            controller.folderBar.choose(componentAt: 2)
            #expect(controller.location == folderPlace("/fixtures/a"))
            #expect(strip.showsFolders)
            #expect(controller.folderBar.components.map(\.url.path) == ["/", "/fixtures", "/fixtures/a"])
            // With Control held the click is a click, not a call for the step's menu.
            let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [.control], timestamp: 0,
                                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            #expect(controller.folderBar.pathControl.menu(for: click) == nil)
            #expect(controller.pathBar.pathControl.controlClickIsAClick == false)
            controller.modifiersChanged([])
            #expect(!strip.showsFolders)
            #expect(controller.addressBar.field.stringValue == "/fixtures/a")

            // The mouse itself on a folder of the path, with each of the two keys held: there. The window takes
            // the click before its views see it (to them, a click with Control held calls for a menu): the
            // button down on a step and up on the same one.
            let steps = controller.folderBar.pathControl
            func mouse(_ type: NSEvent.EventType, onStep step: Int, _ keys: NSEvent.ModifierFlags, by offset: CGFloat = 0) throws -> NSEvent {
                window.contentView?.layoutSubtreeIfNeeded()
                var span: (CGFloat, CGFloat)?
                var x: CGFloat = 0
                while x < steps.bounds.width {
                    if controller.folderBar.step(at: NSPoint(x: x, y: steps.bounds.midY)) == step { span = (span?.0 ?? x, x) }
                    x += 1
                }
                let found = try #require(span, "step \(step) is nowhere in the bar")
                let point = steps.convert(NSPoint(x: (found.0 + found.1) / 2 + offset, y: steps.bounds.midY), to: nil)
                return try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: keys, timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                                       pressure: type == .leftMouseDown ? 1 : 0))
            }
            for key in [NSEvent.ModifierFlags.control, .option] {
                controller.open(folderPlace("/fixtures/a/b"))
                controller.modifiersChanged(key)
                await controller.foldersSwitch?.value
                #expect(controller.folderBar.components.count == 4)
                // (Through the window's own early look at its events, as a real click arrives.)
                #expect(window.pointerCommand?(try mouse(.leftMouseDown, onStep: 1, key)) == true, "\(key)")
                #expect(controller.location == folderPlace("/fixtures/a/b"), "nothing happens before the button comes up")
                #expect(window.pointerCommand?(try mouse(.leftMouseUp, onStep: 1, key)) == true, "\(key)")
                #expect(controller.location == folderPlace("/fixtures"), "a click with \(key) held went to \(controller.location)")
                #expect(strip.showsFolders)
                #expect(controller.folderBar.components.map(\.url.path) == ["/", "/fixtures"])
                // Down on one step and up on another is no click.
                #expect(controller.foldersClick(try mouse(.leftMouseDown, onStep: 1, key)))
                #expect(controller.foldersClick(try mouse(.leftMouseUp, onStep: 0, key)))
                #expect(controller.location == folderPlace("/fixtures"))
                // An up with no down before it is not the strip's.
                #expect(!controller.foldersClick(try mouse(.leftMouseUp, onStep: 0, key)))
                controller.modifiersChanged([])
                // With the key let go the strip shows the path: a click there is the path field's.
                #expect(!controller.foldersClick(try mouse(.leftMouseDown, onStep: 0, key)))
            }
            // A click with no key, or with another key as well, is not taken either.
            controller.open(folderPlace("/fixtures/a/b"))
            controller.modifiersChanged([.control])
            await controller.foldersSwitch?.value
            #expect(!controller.foldersClick(try mouse(.leftMouseDown, onStep: 1, [])))
            #expect(!controller.foldersClick(try mouse(.leftMouseDown, onStep: 1, [.control, .shift])))
            #expect(controller.location == folderPlace("/fixtures/a/b"))
            controller.modifiersChanged([])

            // A shortcut pressed with the key (Option-C) does not switch the strip.
            controller.foldersDelay = .seconds(30)
            controller.modifiersChanged([.control])
            #expect(controller.foldersSwitch != nil)
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control], timestamp: 0,
                                                    windowNumber: window.windowNumber, context: nil, characters: "c",
                                                    charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8))
            _ = controller.windowKey(key)
            #expect(controller.foldersSwitch == nil && !strip.showsFolders)
            controller.modifiersChanged([])

            // While a path is being typed the key is the text's.
            controller.foldersDelay = .zero
            controller.focusAddressBar(nil)
            #expect(controller.addressBar.isEditing)
            controller.modifiersChanged([.option])
            await controller.foldersSwitch?.value
            #expect(!strip.showsFolders && !bar.isHidden)
            controller.modifiersChanged([])
            // Go to Folder while the folders show brings the path back, with the keyboard in it.
            HiddenWindows.key("\u{1b}", keyCode: 53, in: window)
            #expect(!controller.addressBar.isEditing)
            controller.modifiersChanged([.option])
            await controller.foldersSwitch?.value
            #expect(strip.showsFolders)
            controller.focusAddressBar(nil)
            #expect(!strip.showsFolders && controller.addressBar.isEditing)
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }
    }
}
