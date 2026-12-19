import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// The toolbar and the two bars under the file view.
extension UITests {
    @Suite struct ToolbarAndBarsTests {
        @Test func theToolbarHasFindersItemsInFindersOrderWithTheAddressBarAfterBackAndForward() async throws {
            defer { HiddenWindows.closeAll() }
            let world = worldWithTheBarInTheToolbar()
            let (controller, _) = makeBrowser(world)
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1400, height: 600))
            await HiddenWindows.settle(0.2)
            let shown = try #require(window.toolbar).items.map(\.itemIdentifier)
            #expect(shown == BrowserToolbarController.defaultItems)
            #expect(Array(BrowserToolbarController.defaultItems.prefix(4)) == [.sidebarTrackingSeparator, BrowserToolbarController.navigation,
                                                                             BrowserToolbarController.address, BrowserToolbarController.viewSwitcher])
            #expect(BrowserToolbarController.defaultItems.last == BrowserToolbarController.search)
            // Back and Forward are always two buttons: never one button with a menu.
            #expect(controller.toolbarController.navigationGroup?.controlRepresentation == .expanded)
            // The address bar cannot be taken out of the toolbar.
            #expect(controller.toolbarController.toolbarImmovableItemIdentifiers(try #require(window.toolbar)) == [BrowserToolbarController.address])
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }

        /// A semantic search that exists and finds nothing: the toolbar's button only needs it to be there.
        private nonisolated final class QuietSemanticSearch: SemanticSearching, @unchecked Sendable {
            let folders: [URL] = []
            private let lock = NSLock()
            private var asked: [String] = []
            var queries: [String] { lock.withLock { asked } }

            func status() async -> SemanticIndexStatus {
                var status = SemanticIndexStatus()
                status.files = 2
                status.passages = 7
                return status
            }

            func build(fresh: Bool, onProgress: @escaping @Sendable (SemanticIndexStatus) -> Void) async -> SemanticIndexStatus {
                await status()
            }

            func search(_ query: String, limit: Int, within folders: [URL]?) async -> [SemanticMatch] {
                lock.withLock { asked.append(query) }
                return []
            }
        }

        /// Where files can be searched by meaning, a button right of the search field switches that on and
        /// off, and is lit while it is on. On, with words in the field: they are looked for by meaning, in
        /// the window's own file view. Off again: Spotlight looks for the same words. On with nothing typed:
        /// a search by meaning with nothing in it, the keyboard in the search field; off again, the window
        /// is back where it was. Without the service there is no button.
        @Test func theButtonRightOfTheSearchFieldSwitchesSearchingByMeaningOnAndOff() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.services.semanticSearch = QuietSemanticSearch()
            let (controller, _) = makeBrowser(world)
            controller.searchDelay = .seconds(30)
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1400, height: 600))
            await HiddenWindows.settle(0.2)
            let toolbar = try #require(window.toolbar)
            #expect(toolbar.items.map(\.itemIdentifier) == BrowserToolbarController.defaultItemsWithoutAddress + [BrowserToolbarController.semanticSearch])
            #expect(toolbar.items.map(\.itemIdentifier) == controller.toolbarController.ownDefaultItems)
            #expect(Array(toolbar.items.map(\.itemIdentifier).suffix(2)) == [BrowserToolbarController.search, BrowserToolbarController.semanticSearch])
            // (The same with the address bar in the toolbar.)
            #expect(Array(BrowserToolbarController.defaultItemsWithSemanticSearch.suffix(2))
                    == [BrowserToolbarController.search, BrowserToolbarController.semanticSearch])
            // A button that stays lit: a group of one, never folded into a menu.
            let button = try #require(toolbar.items.last as? NSToolbarItemGroup)
            #expect(button === controller.toolbarController.semanticItem)
            #expect(button.label == "Semantic Search")
            #expect(button.toolTip?.hasPrefix("Semantic Search") == true)
            #expect(button.subitems.count == 1 && button.subitems.first?.image != nil)
            #expect(button.selectionMode == .selectAny && button.controlRepresentation == .expanded)
            #expect(button.target === controller)
            #expect(button.action == #selector(BrowserWindowController.toggleSemanticSearch(_:)))
            #expect(!button.isSelected(at: 0))
            // Behind » in a narrow window it is a line with its name, ticked while the button is lit.
            let line = try #require(button.subitems.first?.menuFormRepresentation)
            #expect(line.title == "Semantic Search" && line.target === controller)
            #expect(line.action == #selector(BrowserWindowController.toggleSemanticSearch(_:)))
            #expect(controller.validateUserInterfaceItem(line) && line.state == .off)
            let start = folderPlace("/fixtures/a")

            // Words typed in the usual field, then the button: they are looked for by meaning.
            let bar = controller.toolbarController
            let field = try #require(bar.searchItem?.searchField)
            field.stringValue = "choir seating plan"
            bar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
            #expect(controller.location == start)
            controller.toggleSemanticSearch(button)
            #expect(controller.location == .search("choir seating plan", .thisMac, nil, .semantic))
            #expect(controller.showsFiles)
            #expect(button.isSelected(at: 0))
            #expect(controller.validateUserInterfaceItem(line) && line.state == .on)
            #expect(field.stringValue == "choir seating plan")
            // Off: Spotlight looks for the same words, in the same place, with no step in the history.
            controller.toggleSemanticSearch(button)
            #expect(controller.location == .search("choir seating plan", .thisMac))
            #expect(!button.isSelected(at: 0))
            #expect(field.stringValue == "choir seating plan")
            #expect(controller.history.backList.map(\.location) == [start])
            // On again, in the search: by meaning again.
            controller.toggleSemanticSearch(button)
            #expect(controller.location == .search("choir seating plan", .thisMac, nil, .semantic))
            #expect(button.isSelected(at: 0))

            // It stays on when the search is over: what is typed next is looked for by meaning.
            controller.endSearch()
            #expect(controller.location == start && button.isSelected(at: 0))
            controller.search("tea rota")
            #expect(controller.location == .search("tea rota", .thisMac, nil, .semantic))
            controller.endSearch()
            // Off while a folder is shown: nothing moves, and what is typed next is Spotlight's.
            controller.toggleSemanticSearch(button)
            #expect(controller.location == start && !button.isSelected(at: 0))

            // On with nothing typed: a search by meaning with nothing in it, and the keyboard in the field.
            controller.toggleSemanticSearch(button)
            #expect(controller.location == .search("", .thisMac, nil, .semantic))
            #expect(button.isSelected(at: 0))
            #expect(window.tab.title == "Semantic Search")
            #expect(field.currentEditor() != nil)
            // Off with nothing typed: back where the window was.
            controller.toggleSemanticSearch(button)
            #expect(controller.location == start && !button.isSelected(at: 0))

            // What is chosen in one window is what every window's button shows.
            let (second, _) = makeBrowser(world, at: "/fixtures/b")
            let other = try #require(second.window as? ExplorerWindow)
            try HiddenWindows.show(other, .offDisplay, size: NSSize(width: 1400, height: 600))
            await HiddenWindows.settle(0.2)
            let otherButton = try #require(second.toolbarController.semanticItem)
            #expect(!otherButton.isSelected(at: 0))
            controller.searchWith(.semantic)
            #expect(button.isSelected(at: 0) && otherButton.isSelected(at: 0))
            controller.searchWith(.spotlight)
            #expect(!button.isSelected(at: 0) && !otherButton.isSelected(at: 0))
            second.window?.close()

            // Without the service: no button (the first test of this suite), and the command does nothing.
            let plain = TestWorld()
            let (none, _) = makeBrowser(plain)
            none.toggleSemanticSearch(nil)
            #expect(none.location == start)
            #expect(none.toolbarController.semanticItem == nil)
            none.window?.close()
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }

        /// With the button in the toolbar, the search field and the address bar share the room by Finder's
        /// rule as in a window narrower by the button and its gap: the field is as wide as the rule says,
        /// the address bar gets what it asks for, and the view buttons stay unfolded.
        @Test func theSemanticSearchButtonTakesItsRoomFromTheWindowsWidth() async throws {
            defer { HiddenWindows.closeAll() }
            let world = worldWithTheBarInTheToolbar()
            world.services.semanticSearch = QuietSemanticSearch()
            let (controller, _) = makeBrowser(world)
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1300, height: 600))
            await HiddenWindows.settle(0.3)
            let bar = controller.toolbarController
            let field = try #require(bar.searchItem?.searchField)
            for width in [1300, 1150] as [CGFloat] {
                window.setContentSize(NSSize(width: width, height: 600))
                await HiddenWindows.settle(0.4)
                let fieldFrame = field.convert(field.bounds, to: nil)
                let sidebarView = controller.sidebar.viewController.view
                let sidebarEnd = sidebarView.convert(sidebarView.bounds, to: nil).maxX
                let expected = BrowserToolbarController.searchFieldWidth(windowWidth: window.frame.width - BrowserToolbarController.semanticButtonRoom,
                                                                         sidebarEnd: sidebarEnd)
                let address = controller.addressBar.view
                let asked = address.constraints.first { $0.identifier == "AddressWide" }?.constant ?? -1
                let rightOfField = window.frame.width - fieldFrame.maxX
                print("semantic button, window \(width): search field \(fieldFrame.width) (rule \(String(describing: expected))), right of it \(rightOfField), address bar \(address.frame.width) (asked \(asked))")
                #expect(expected != nil)
                #expect(abs(fieldFrame.width - (expected ?? 0)) <= 0.5)
                #expect(abs(address.frame.width - asked) <= 1)
                // Right of the field: the gap, the button, and the 8 points to the window's edge.
                #expect(abs(rightOfField - (BrowserToolbarController.semanticButtonRoom + 8)) <= 4)
                #expect(bar.viewGroup?.controlRepresentation == .expanded)
            }
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }

        /// For a look at the Semantic Search button beside the search field (scripts/uitest.sh). The window
        /// is behind the wallpaper.
        @Test(.enabled(if: HiddenWindows.picturesPossible)) func pictureOfTheToolbarWithTheSemanticSearchButton() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.services.semanticSearch = QuietSemanticSearch()
            let (controller, _) = makeBrowser(world)
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .belowDesktop, size: NSSize(width: 1300, height: 420))
            await HiddenWindows.settle(0.4)
            try HiddenWindows.checkNothingVisible()
            try HiddenWindows.saveSnapshot(window, named: "toolbar-semantic-search-button")
            // Lit, with the bar of a search by meaning under the toolbar.
            controller.searchWith(.semantic)
            controller.search("where the altos sit")
            await HiddenWindows.settle(0.6)
            try HiddenWindows.checkNothingVisible()
            try HiddenWindows.saveSnapshot(window, named: "toolbar-semantic-search-button-lit")
            // In windows between: what the bar under the toolbar lets go of first.
            for width in [820, 680] as [CGFloat] {
                window.setContentSize(NSSize(width: width, height: 420))
                await HiddenWindows.settle(0.6)
                try HiddenWindows.checkNothingVisible()
                try HiddenWindows.saveSnapshot(window, named: "toolbar-semantic-search-button-lit-\(Int(width))")
            }
            // And in the narrowest window there is.
            window.setContentSize(NSSize(width: BrowserWindowController.minimumWidth, height: 420))
            await HiddenWindows.settle(0.6)
            try HiddenWindows.checkNothingVisible()
            try HiddenWindows.saveSnapshot(window, named: "toolbar-semantic-search-button-lit-narrow")
            controller.window?.close()
        }

        /// The toolbar draws a glass capsule around the address bar, and the bar fills all of it: a click
        /// anywhere in the capsule, also just inside its top or bottom edge, starts editing the path. Once
        /// editing, a click beside the text places the insertion point.
        @Test func aClickAnywhereInTheToolbarsCapsuleStartsEditingThePath() async throws {
            defer { HiddenWindows.closeAll() }
            let world = worldWithTheBarInTheToolbar()
            let (controller, _) = makeBrowser(world, at: "/fixtures/a")
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1200, height: 600))
            await HiddenWindows.settle(0.3)
            let bar = controller.addressBar.view
            let frame = try #require(window.contentView?.superview)
            let own = bar.convert(bar.bounds, to: nil)
            // The capsule: the largest view around the bar that starts and ends where the bar does (found by
            // its shape; the toolbar's own views have no public names).
            var capsule = own
            var around = bar.superview
            while let candidate = around {
                let rect = candidate.convert(candidate.bounds, to: nil)
                if abs(rect.minX - own.minX) <= 1, abs(rect.maxX - own.maxX) <= 1 { capsule = capsule.union(rect) }
                around = candidate.superview
            }
            // The bar is as tall as the capsule, and the capsule (and the toolbar) no taller for it.
            #expect(capsule.height == AddressBarView.toolbarHeight, "the capsule is \(capsule.height) points tall")
            #expect(own == capsule, "the bar \(own) in the capsule \(capsule)")
            #expect(window.frame.height - (window.contentLayoutRect.height) == 52)
            /// What a click at a point of the window lands on, asked of the window's own views.
            func lands(_ point: NSPoint) -> NSView? { frame.hitTest(point) }
            func isTheBars(_ view: NSView?) -> Bool { view.map { $0 === bar || $0.isDescendant(of: bar) } ?? false }
            let justInsideTheTop = NSPoint(x: capsule.midX, y: capsule.maxY - 0.5)
            let justInsideTheBottom = NSPoint(x: capsule.midX, y: capsule.minY + 0.5)
            for point in [justInsideTheTop, justInsideTheBottom, NSPoint(x: capsule.minX + 3, y: capsule.maxY - 2),
                          NSPoint(x: capsule.maxX - 3, y: capsule.minY + 2), NSPoint(x: capsule.minX + 1, y: capsule.midY)] {
                #expect(isTheBars(lands(point)), "a click at \(point) lands on \(lands(point).map { String(describing: type(of: $0)) } ?? "nothing")")
            }
            // A press anywhere in the capsule must reach the bar: in a toolbar, a view that says a press on
            // it may move the window is part of the area the window is dragged by and never hears of the
            // press (which is how the strips above and below the text did nothing in the real window while
            // this test, which hands the press to the view, passed). Every view a click can land on, over
            // the whole capsule, says no.
            var landedOn: Set<String> = []
            var x = capsule.minX + 1
            while x < capsule.maxX {
                for y in stride(from: capsule.minY + 0.5, to: capsule.maxY, by: 2) {
                    let view = lands(NSPoint(x: x, y: y))
                    #expect(isTheBars(view), "(\(x), \(y)) lands on \(view.map { String(describing: type(of: $0)) } ?? "nothing")")
                    #expect(view?.mouseDownCanMoveWindow == false,
                            "a press at (\(x), \(y)) on \(view.map { String(describing: type(of: $0)) } ?? "nothing") would drag the window")
                    if let view { landedOn.insert(String(describing: type(of: view))) }
                }
                x += 7
            }
            // The strips are the padding's, the text the field's, the icon the icon's.
            #expect(landedOn.isSuperset(of: ["AddressBarPadding", "AddressField", "ProxyIconView"]), "\(landedOn.sorted())")
            // Outside the capsule the toolbar is the toolbar's.
            #expect(!isTheBars(lands(NSPoint(x: capsule.midX, y: capsule.maxY + 2))))
            #expect(!isTheBars(lands(NSPoint(x: capsule.midX, y: capsule.minY - 2))))

            // The click itself, on whatever view it lands on.
            #expect(!controller.addressBar.isEditing)
            let top = try #require(lands(justInsideTheTop))
            HiddenWindows.click(top, at: top.convert(justInsideTheTop, from: nil))
            #expect(controller.addressBar.isEditing)
            let editor = try #require(controller.addressBar.field.currentEditor())
            #expect(editor.string == "/fixtures/a")
            #expect(editor.selectedRange == NSRange(location: 11, length: 0))
            // Being edited: a click in the strip under the start of the text puts the insertion point there,
            // one above its far end at the end.
            let field = controller.addressBar.field
            let start = field.convert(NSPoint(x: field.bounds.minX + 1, y: 0), to: nil).x
            let underTheStart = NSPoint(x: start, y: capsule.minY + 0.5)
            let low = try #require(lands(underTheStart))
            HiddenWindows.click(low, at: low.convert(underTheStart, from: nil))
            #expect(editor.selectedRange == NSRange(location: 0, length: 0))
            let farEnd = NSPoint(x: capsule.maxX - 3, y: capsule.maxY - 0.5)
            let high = try #require(lands(farEnd))
            HiddenWindows.click(high, at: high.convert(farEnd, from: nil))
            #expect(editor.selectedRange == NSRange(location: 11, length: 0))
            #expect(controller.addressBar.isEditing)
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }

        /// Finder's Customize Toolbar sheet has nine more buttons than the default toolbar. Each has
        /// Finder's label and tooltip, and is the window's own command, which also switches it on and off.
        @Test func theCustomizeSheetOffersFindersOtherButtons() throws {
            let world = TestWorld()
            let (controller, files) = makeBrowser(world, at: "/fixtures/a")
            let bar = controller.toolbarController
            let toolbar = try #require(controller.window?.toolbar)
            let allowed = bar.toolbarAllowedItemIdentifiers(toolbar)
            #expect(BrowserToolbarController.paletteItems.allSatisfy(allowed.contains))
            // None of them is in the toolbar at first.
            #expect(BrowserToolbarController.paletteItems.allSatisfy { !BrowserToolbarController.defaultItems.contains($0) })
            func make(_ identifier: NSToolbarItem.Identifier) throws -> NSToolbarItem {
                try #require(bar.toolbar(toolbar, itemForItemIdentifier: identifier, willBeInsertedIntoToolbar: true))
            }
            let made = try BrowserToolbarController.paletteItems.map(make)
            #expect(made.map(\.label) == ["Path", "Delete", "Connect", "Get Info", "Quick Look", "Eject", "New Folder", "AirDrop", "Preview"])
            #expect(made.allSatisfy { $0.toolTip?.isEmpty == false && $0.image != nil })
            let delete = try make(BrowserToolbarController.delete)
            #expect(delete.action == #selector(BrowserWindowController.moveToTrash(_:)))
            #expect(delete.toolTip == "Move the selected items to the Trash")
            #expect(try make(BrowserToolbarController.newFolder).action == #selector(BrowserWindowController.newFolder(_:)))
            #expect(try make(BrowserToolbarController.preview).action == #selector(BrowserWindowController.togglePreviewPane(_:)))
            // Delete and AirDrop need a selection.
            let airDrop = try make(BrowserToolbarController.airDrop)
            #expect(!controller.validateUserInterfaceItem(delete))
            #expect(!controller.validateUserInterfaceItem(airDrop))
            let file = FileItem.fixture("/fixtures/a/report.pdf")
            files.userSelects([file])
            #expect(controller.validateUserInterfaceItem(delete))
            #expect(controller.validateUserInterfaceItem(airDrop))
            controller.airDropSelection(nil)
            #expect(world.workspace.airDropped == [[file.url]])
            // Path: the folder shown and the folders around it, nearest first.
            let path = try #require(try make(BrowserToolbarController.path) as? NSMenuToolbarItem)
            #expect(path.menu === bar.pathMenu)
            bar.menuNeedsUpdate(bar.pathMenu)
            // (The first item is the button's title, which the system never shows.)
            #expect(bar.pathMenu.items.first?.isHidden == true)
            #expect(bar.pathMenu.items.dropFirst().map(\.title) == ["a", "fixtures", "/"])
            controller.window?.close()
        }

        @Test func backAndForwardAndTheViewSwitcherFollowTheWindow() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let (controller, _) = makeBrowser(world)
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1400, height: 600))
            await HiddenWindows.settle(0.2)
            let toolbar = controller.toolbarController
            let navigation = try #require(toolbar.navigationGroup)
            #expect(navigation.subitems.map(\.isEnabled) == [false, false])
            controller.open(folderPlace("/fixtures/b"))
            #expect(navigation.subitems.map(\.isEnabled) == [true, false])
            controller.goBack(nil)
            #expect(navigation.subitems.map(\.isEnabled) == [false, true])
            // The switcher shows the view in use; all four can be chosen (gallery since 2026-11-26).
            let views = try #require(toolbar.viewGroup)
            let styles = BrowserToolbarController.viewStyles
            #expect(views.selectedIndex == styles.firstIndex(of: controller.viewStyle))
            controller.setViewStyle(.list)
            #expect(views.selectedIndex == styles.firstIndex(of: .list))
            let allEnabled = views.subitems.allSatisfy { $0.isEnabled }
            #expect(allEnabled)
            controller.setViewStyle(.gallery)
            #expect(controller.viewStyle == .gallery)
            #expect(views.selectedIndex == styles.firstIndex(of: .gallery))
            // The new choice is what new windows start in.
            #expect(world.settings.current.viewStyle == .gallery)
            controller.window?.close()
        }

        @Test func choosingTheSortKeyInUseFlipsItsDirection() {
            let world = TestWorld()
            let (controller, files) = makeBrowser(world)
            let byDate = NSMenuItem(title: "Date Modified", action: #selector(BrowserWindowController.sortBy(_:)), keyEquivalent: "")
            byDate.representedObject = SortKey.dateModified.rawValue
            controller.sortBy(byDate)
            // Dates start newest first.
            #expect(controller.state.sort.key == .dateModified)
            #expect(controller.state.sort.ascending == false)
            #expect(files.sort.key == .dateModified)
            controller.sortBy(byDate)
            #expect(controller.state.sort.ascending == true)
            #expect(controller.validateUserInterfaceItem(byDate))
            #expect(byDate.state == .on)
            controller.window?.close()
        }

        @Test func theStatusBarSaysWhatFinderSays() {
            let loaded = ContentSummary(state: .loaded, itemCount: 12, selectedCount: 0)
            let text = StatusText.text(for: loaded, available: 5_000_000_000)
            #expect(text.hasPrefix("12 items, "))
            #expect(text.hasSuffix(" available"))
            let selected = StatusText.text(for: ContentSummary(state: .loaded, itemCount: 12, selectedCount: 3), available: 5_000_000_000)
            #expect(selected.hasPrefix("3 of 12 selected, "))
            #expect(StatusText.text(for: ContentSummary(state: .loaded, itemCount: 1, selectedCount: 0), available: nil) == "1 item")
        }

        /// (Finder's path bar is a bar of its own only where the address bar is in the toolbar; with the
        /// path along the window's foot, the strip there is the path bar and Show Path Bar is not offered.)
        @Test func theBarsAreOneSettingForEveryWindow() {
            let world = worldWithTheBarInTheToolbar()
            let (first, _) = makeBrowser(world)
            let (second, _) = makeBrowser(world, at: "/fixtures/b")
            #expect(first.pathBar.isHidden && second.pathBar.isHidden)
            first.togglePathBar(nil)
            #expect(world.settings.current.showsPathBar)
            #expect(!first.pathBar.isHidden && !second.pathBar.isHidden)
            second.toggleStatusBar(nil)
            #expect(world.settings.current.showsStatusBar)
            #expect(!first.statusBar.isHidden && !second.statusBar.isHidden)
            second.togglePathBar(nil)
            #expect(first.pathBar.isHidden && second.pathBar.isHidden)
            first.window?.close()
            second.window?.close()
        }

        @Test func aSelectionGoesToThePreviewWhenItsPaneIsOpen() {
            var settings = BrowserSettings()
            settings.showsPreviewPane = true
            let world = TestWorld(settings: settings)
            let (controller, files) = makeBrowser(world)
            let preview = world.components.previews[world.components.previews.count - 1]
            let file = FileItem.fixture("/fixtures/a/report.pdf")
            files.userSelects([file])
            #expect(preview.shown.last?.map(\.name) == ["report.pdf"])
            #expect(world.components.quickLooks.last?.selectionChanges == 1)
            controller.window?.close()
            #expect(preview.closeCount == 1)
            #expect(world.components.quickLooks.last?.closeCount == 1)
        }
    }
}
