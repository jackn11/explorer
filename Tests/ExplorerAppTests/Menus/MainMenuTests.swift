import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

/// The menu bar as data: nothing is shown or popped up, the menus are built and looked at.
extension UITests {
    @Suite struct MainMenuTests {
        /// Every item of every menu and submenu, with the titles of the menus above it.
        private func allItems(_ menu: NSMenu, path: String = "") -> [(path: String, item: NSMenuItem)] {
            menu.items.flatMap { item -> [(path: String, item: NSMenuItem)] in
                let here = path.isEmpty ? item.title : path + " > " + item.title
                return [(here, item)] + (item.submenu.map { allItems($0, path: here) } ?? [])
            }
        }

        @Test func theMenusAreFindersInFindersOrder() {
            let bar = MainMenu.make()
            #expect(bar.items.map(\.title) == ["Explorer", "File", "Edit", "View", "Go", "Window", "Help"])
            #expect(NSApp.windowsMenu === bar.item(withTitle: "Window")?.submenu)
            #expect(NSApp.helpMenu === bar.item(withTitle: "Help")?.submenu)
        }

        @Test func noTwoItemsShareAKey() {
            let items = allItems(MainMenu.make()).filter { !$0.item.keyEquivalent.isEmpty }
            var seen: [String: String] = [:]
            for (path, item) in items {
                let key = "\(item.keyEquivalentModifierMask.rawValue)|\(item.keyEquivalent)"
                if let other = seen[key] { Issue.record("\(path) and \(other) share a key") }
                seen[key] = path
            }
            #expect(items.count > 40)
        }

        @Test func everyCommandIsAnsweredByTheWindowTheAppOrAppKit() throws {
            let world = TestWorld()
            let window = BrowserWindowController(services: world.services, location: .folder(URL(fileURLWithPath: "/fixtures/a", isDirectory: true)))
            let delegate = AppDelegate(services: { world.services })
            let split = try #require(window.window?.contentViewController)
            let answerers: [AnyObject] = [window, delegate, NSApplication.shared, try #require(window.window), split, NSTextView(),
                                          IconViewController(services: world.services)]
            for (path, item) in allItems(MainMenu.make()) {
                // (An item that only opens a submenu carries AppKit's own action for that.)
                guard item.submenu == nil, let action = item.action else { continue }
                #expect(answerers.contains { $0.responds(to: action) }, "nothing answers \(path) (\(action))")
            }
            window.window?.close()
        }

        @Test func anAlternateDirectlyFollowsTheItemItStandsInFor() {
            for menu in MainMenu.make().items.compactMap(\.submenu) {
                for (index, item) in menu.items.enumerated() where item.isAlternate {
                    #expect(index > 0)
                    guard index > 0 else { continue }
                    let base = menu.items[index - 1]
                    #expect(base.keyEquivalent == item.keyEquivalent, "\(item.title) follows \(base.title)")
                    #expect(base.keyEquivalentModifierMask != item.keyEquivalentModifierMask)
                }
            }
        }

        @Test func theAddressBarHasItsThreeKeys() {
            let go = MainMenu.make().item(withTitle: "Go")?.submenu
            let focus = go?.items.filter { $0.action == #selector(BrowserWindowController.focusAddressBar(_:)) } ?? []
            let keys = Set(focus.map { "\($0.keyEquivalentModifierMask.intersection([.command, .control, .shift, .option]).rawValue)|\($0.keyEquivalent)" })
            #expect(keys == [
                "\(NSEvent.ModifierFlags([.command, .shift]).rawValue)|g",
                "\(NSEvent.ModifierFlags.command.rawValue)|l",
                "\(NSEvent.ModifierFlags.control.rawValue)|d",
            ])
            // The two extra keys are not shown, and work all the same.
            #expect(focus.filter(\.isHidden).allSatisfy { $0.allowsKeyEquivalentWhenHidden })
            #expect(focus.filter { !$0.isHidden }.map(\.title) == ["Go to Folder…"])
        }

        /// The File menu has Finder's row of tag dots: made for the window in front when the menu opens, a
        /// dot on for a tag every selected item has, and hidden while nothing is selected.
        @Test func theFileMenuHasTheRowOfTagDotsForTheSelection() throws {
            let file = try #require(MainMenu.make().item(withTitle: "File")?.submenu)
            let row = try #require(file.items.first { $0.identifier == FileMenuTags.rowIdentifier })
            #expect(row.isHidden)
            #expect(file.delegate === FileMenuTags.shared)
            // It stands right before Tags…
            #expect(file.items[file.index(of: row) + 1].title == "Tags…")
            let world = TestWorld()
            let window = BrowserWindowController(services: world.services, location: .folder(URL(fileURLWithPath: "/fixtures/a", isDirectory: true)))
            let files = try #require(world.components.contentViews.last)
            FileMenuTags.shared.update(row, for: window)
            #expect(row.isHidden)
            files.userSelects([.fixture("/fixtures/a/report.pdf", tags: ["Red"])])
            FileMenuTags.shared.update(row, for: window)
            #expect(!row.isHidden)
            let dots = try #require(row.submenu)
            #expect(dots.items.map(\.title) == BrowserSettings.colourTagNames)
            #expect(dots.selectedItems.map(\.title) == ["Red"])
            FileMenuTags.shared.update(row, for: nil)
            #expect(row.isHidden && row.submenu == nil)
            window.window?.close()
        }

        /// The Delete key alone (forward delete, fn-Delete on a Mac keyboard) is a second, hidden key
        /// for Move to Trash.
        @Test func theDeleteKeyAloneIsASecondKeyForMoveToTrash() {
            let file = MainMenu.make().item(withTitle: "File")?.submenu
            let keys = file?.items.filter { $0.action == #selector(BrowserWindowController.moveToTrashWithDeleteKey(_:)) } ?? []
            #expect(keys.count == 1)
            #expect(keys.first?.keyEquivalent == String(UnicodeScalar(NSDeleteFunctionKey)!))
            #expect(keys.first?.keyEquivalentModifierMask.intersection([.command, .control, .shift, .option]) == [])
            #expect(keys.first?.isHidden == true && keys.first?.allowsKeyEquivalentWhenHidden == true)
        }

        /// Option-C and Control-C copy the selected file's full path. Neither is shown in the menu.
        @Test func optionCAndControlCCopyThePath() {
            let edit = MainMenu.make().item(withTitle: "Edit")?.submenu
            let keys = edit?.items.filter { $0.action == #selector(BrowserWindowController.copyFullPath(_:)) } ?? []
            #expect(keys.map(\.keyEquivalent) == ["c", "c"])
            #expect(keys.map { $0.keyEquivalentModifierMask.intersection([.command, .control, .shift, .option]) } == [[.control], [.option]])
            #expect(keys.allSatisfy { $0.isHidden && $0.allowsKeyEquivalentWhenHidden })
        }

        /// For comparing with Finder's menu bar: the menu bar written out as data,
        /// only when a run asks for pictures and other records.
        @Test(.enabled(if: HiddenWindows.picturesRequested)) func theMenuBarIsWrittenOutForTheComparisonWithFinder() throws {
            guard let folder = ProcessInfo.processInfo.environment["EXPLORER_SNAPSHOT_DIR"], !folder.isEmpty else { return }
            func record(_ menu: NSMenu) -> [[String: Any]] {
                menu.items.map { item in
                    ["title": item.title, "key": item.keyEquivalent, "modifiers": Int(item.keyEquivalentModifierMask.rawValue),
                     "hidden": item.isHidden, "alternate": item.isAlternate, "separator": item.isSeparatorItem,
                     "submenu": item.submenu.map(record) ?? []]
                }
            }
            let data = try JSONSerialization.data(withJSONObject: record(MainMenu.make()), options: [.prettyPrinted, .sortedKeys])
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try data.write(to: URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent("menus.json"))
        }

        /// Finder's Use Groups (Control-Command-0) and its Group By list: None, then the keys, on Control-Command
        /// with the digits Sort By has for the same keys.
        @Test func theViewMenuHasUseGroupsAndFindersGroupByList() {
            let view = MainMenu.make().item(withTitle: "View")?.submenu
            let use = view?.item(withTitle: "Use Groups")
            #expect(use?.action == #selector(BrowserWindowController.toggleGroups(_:)))
            #expect(use?.keyEquivalent == "0" && use?.keyEquivalentModifierMask == [.command, .control])
            let groups = view?.item(withTitle: "Group By")?.submenu
            // (Shared By is the last: a window hides it where nothing is kept in iCloud.)
            #expect(groups?.items.map(\.title) == ["None", "", "Name", "Kind", "Application", "Date Last Opened", "Date Added", "Date Modified",
                                                    "Date Created", "Size", "Tags", "Shared By", "Volume"])
            #expect(groups?.item(withTitle: "Kind")?.keyEquivalent == "2")
            #expect(groups?.item(withTitle: "Kind")?.keyEquivalentModifierMask == [.command, .control])
            #expect(groups?.item(withTitle: "Application")?.keyEquivalent == "")
            #expect(groups?.items.compactMap { $0.representedObject as? String } == GroupKey.allCases.map(\.rawValue))
            // Use Groups stands before Sort By, as in Finder's View menu.
            let titles = view?.items.map(\.title) ?? []
            #expect(titles.firstIndex(of: "Use Groups").map { $0 < (titles.firstIndex(of: "Sort By") ?? 0) } == true)
        }

        @Test func sortByListsFindersEightKeys() {
            let sort = MainMenu.make().item(withTitle: "View")?.submenu?.item(withTitle: "Sort By")?.submenu
            // Finder's None and Snap to Grid come first (icons put by hand, in icon view), then the keys.
            let inMenu = sort?.items.filter { !$0.isHidden }
            #expect(inMenu?.map(\.title) == ["None", "Snap to Grid", "", "Name", "Kind", "Date Last Opened", "Date Added", "Date Modified",
                                             "Date Created", "Size", "Tags"])
            #expect(inMenu?.compactMap { $0.representedObject as? String } == ["free", "grid", "name", "kind", "dateLastOpened", "dateAdded",
                                                                              "dateModified", "dateCreated", "size", "tags"])
            // (Before the keys, out of the menu until the matches of a search by meaning are shown: Relevance.)
            #expect(sort?.items.filter(\.isHidden).map(\.title) == ["Relevance"])
            #expect(sort?.items.firstIndex { $0.isHidden } == 3)
            #expect(sort?.item(withTitle: "None")?.action == #selector(BrowserWindowController.arrangeIcons(_:)))
            // Clean Up and Clean Up By follow Sort By.
            let view = MainMenu.make().item(withTitle: "View")?.submenu
            let titles = view?.items.map(\.title) ?? []
            let at = titles.firstIndex(of: "Sort By")
            #expect(at.map { Array(titles[($0 + 1)...($0 + 2)]) } == ["Clean Up", "Clean Up By"])
            let by = view?.item(withTitle: "Clean Up By")?.submenu
            #expect(by?.items.map(\.title) == ["Name", "Kind", "Date Modified", "Date Created", "Size", "Tags"])
            #expect(by?.item(withTitle: "Kind")?.keyEquivalent == "2" && by?.item(withTitle: "Kind")?.keyEquivalentModifierMask == [.command, .option])
        }
    }
}
