import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

/// The record of each place's order and grouping, by itself.
@Suite struct ViewMemoryTests {
    private let a = Location.folder(URL(fileURLWithPath: "/fixtures/a", isDirectory: true))
    private let b = Location.folder(URL(fileURLWithPath: "/fixtures/b", isDirectory: true))

    @Test func aPlaceHasItsOwnOrderPerKindOfViewAndColumnViewHasOne() {
        let memory = ViewMemory(store: MemoryStore())
        #expect(memory.entry(for: a, in: .list) == nil)
        #expect(memory.entryInEffect(for: a, in: .list) == ViewMemory.Entry(sortKey: .name, ascending: true))
        memory.remember(ViewMemory.Entry(sortKey: .dateModified, group: .kind), for: a, in: .list)
        #expect(memory.entry(for: a, in: .list) == ViewMemory.Entry(sortKey: .dateModified, ascending: false, group: .kind))
        // The folder written another way is the same folder.
        #expect(memory.entry(for: .folder(URL(fileURLWithPath: "/fixtures/./a/")), in: .list)?.sortKey == .dateModified)
        // Its icons and its gallery have their own order and the folder's grouping; another folder has
        // nothing.
        #expect(memory.entry(for: a, in: .icon) == ViewMemory.Entry(sortKey: .name, ascending: true, group: .kind))
        #expect(memory.entry(for: a, in: .gallery) == ViewMemory.Entry(sortKey: .name, ascending: true, group: .kind))
        #expect(memory.entry(for: b, in: .list) == nil)
        memory.remember(ViewMemory.Entry(sortKey: .size, group: .tags), for: a, in: .icon)
        #expect(memory.entry(for: a, in: .list) == ViewMemory.Entry(sortKey: .dateModified, ascending: false, group: .tags))
        #expect(memory.entry(for: a, in: .icon) == ViewMemory.Entry(sortKey: .size, ascending: false, group: .tags))
        // Column view: one order for every place.
        #expect(memory.entry(for: a, in: .column) == nil)
        memory.remember(ViewMemory.Entry(sortKey: .kind), for: a, in: .column)
        #expect(memory.entry(for: b, in: .column) == ViewMemory.Entry(sortKey: .kind, ascending: true))
        #expect(memory.entry(for: .recents, in: .column)?.sortKey == .kind)
        #expect(memory.entry(for: a, in: .list)?.sortKey == .dateModified)
    }

    /// Column view shows many folders at once: a grouping chosen there is every folder's, and its order
    /// every place's. Recents keeps the grouping chosen in it, in column view as in its list.
    @Test func inColumnViewAGroupingIsEveryFoldersAndRecentsKeepsItsOwn() {
        let memory = ViewMemory(store: MemoryStore())
        memory.remember(ViewMemory.Entry(sortKey: .name, group: .dateModified), for: .recents, in: .column)
        #expect(memory.entry(for: .recents, in: .column) == ViewMemory.Entry(sortKey: .name, ascending: true, group: .dateModified))
        #expect(memory.entry(for: .recents, in: .list) == ViewMemory.Entry(sortKey: .dateLastOpened, ascending: false, group: .dateModified))
        // No folder is grouped by that.
        #expect(memory.entry(for: a, in: .column) == ViewMemory.Entry(sortKey: .name, ascending: true))
        #expect(memory.hasOrder(for: a, in: .column) && !memory.hasGroup(for: a, in: .column))
        #expect(memory.hasGroup(for: .recents, in: .column) && !memory.hasGroup(for: .tag("Red"), in: .column))
        memory.remember(ViewMemory.Entry(sortKey: .size, group: .kind), for: a, in: .column)
        #expect(memory.entry(for: b, in: .column) == ViewMemory.Entry(sortKey: .size, ascending: false, group: .kind))
        #expect(memory.entry(for: .recents, in: .column) == ViewMemory.Entry(sortKey: .size, ascending: false, group: .dateModified))
        // Column view's grouping of folders is not a folder's own (its list's, icons' and gallery's).
        #expect(memory.entry(for: a, in: .list) == nil)
        // A grouping taken away in Recents leaves the folders' in column view.
        memory.remember(ViewMemory.Entry(sortKey: .size), for: .recents, in: .column)
        #expect(memory.entry(for: .recents, in: .column)?.group == GroupKey.none)
        #expect(memory.entry(for: b, in: .column)?.group == .kind)
    }

    @Test func recentsStartsNewestOpenedFirstAndThePlacesThatListNothingHaveNoRecord() {
        let memory = ViewMemory(store: MemoryStore())
        #expect(memory.entryInEffect(for: .recents, in: .list) == ViewMemory.Entry(sortKey: .dateLastOpened, ascending: false))
        #expect(memory.entryInEffect(for: .recents, in: .icon).sortKey == .dateLastOpened)
        // In column view Recents is listed like every place.
        #expect(memory.entryInEffect(for: .recents, in: .column).sortKey == .name)
        memory.remember(ViewMemory.Entry(sortKey: .name), for: .recents, in: .list)
        #expect(memory.entry(for: .recents, in: .list)?.sortKey == .name)
        // Every typed search shares one record, every tag another; a smart folder has its own.
        memory.remember(ViewMemory.Entry(sortKey: .kind), for: .search("one", .thisMac), in: .list)
        #expect(memory.entry(for: .search("two", .thisMac), in: .list)?.sortKey == .kind)
        #expect(memory.entry(for: .tag("Red"), in: .list) == nil)
        #expect(ViewMemory.name(of: .airDrop) == nil && ViewMemory.name(of: .network) == nil)
        memory.remember(ViewMemory.Entry(sortKey: .kind), for: .airDrop, in: .list)
        #expect(memory.entry(for: .airDrop, in: .list) == nil)
    }

    @Test func useAsDefaultsIsForFoldersWithoutAChoiceOfTheirOwn() {
        let memory = ViewMemory(store: MemoryStore())
        memory.remember(ViewMemory.Entry(sortKey: .size), for: a, in: .list)
        memory.useAsDefaults(ViewMemory.Entry(sortKey: .dateAdded, group: .kind), in: .list)
        #expect(memory.entryInEffect(for: b, in: .list) == ViewMemory.Entry(sortKey: .dateAdded, ascending: false, group: .kind))
        #expect(memory.entryInEffect(for: a, in: .list).sortKey == .size)
        // Another kind of view, Recents and column view are not touched by it.
        #expect(memory.entryInEffect(for: b, in: .icon).sortKey == .name)
        #expect(memory.entryInEffect(for: .recents, in: .list).sortKey == .dateLastOpened)
        memory.useAsDefaults(ViewMemory.Entry(sortKey: .size), in: .column)
        #expect(memory.entryInEffect(for: b, in: .column).sortKey == .name)
        // Forgotten, a folder is shown in the defaults again.
        memory.forget(a, in: .list)
        #expect(memory.entry(for: a, in: .list) == nil)
        #expect(memory.entryInEffect(for: a, in: .list).sortKey == .dateAdded)
    }

    @Test func aFolderThatMovedTakesItsRecordAlongAndTheOldestRecordsGoFirst() {
        let store = MemoryStore()
        let memory = ViewMemory(store: store)
        memory.remember(ViewMemory.Entry(sortKey: .size), for: a, in: .list)
        memory.move(from: a, to: b)
        #expect(memory.entry(for: a, in: .list) == nil)
        #expect(memory.entry(for: b, in: .list)?.sortKey == .size)
        memory.forget(b, in: .list)
        #expect(store.object(forKey: ViewMemory.key) == nil && store.object(forKey: ViewMemory.orderKey) == nil)
        // No more than the limit are kept: the folder changed longest ago is forgotten first.
        func folder(_ number: Int) -> Location { .folder(URL(fileURLWithPath: "/fixtures/many/\(number)", isDirectory: true)) }
        for number in 0...ViewMemory.limit { memory.remember(ViewMemory.Entry(sortKey: .kind), for: folder(number), in: .list) }
        #expect(memory.entry(for: folder(0), in: .list) == nil)
        #expect(memory.entry(for: folder(1), in: .list) != nil)
        #expect(memory.entry(for: folder(ViewMemory.limit), in: .list) != nil)
        #expect((store.object(forKey: ViewMemory.orderKey) as? [String])?.count == ViewMemory.limit)
    }
}

extension UITests {
    /// A place's order and grouping in the window: put on when the place is shown, remembered when chosen.
    @Suite struct ViewMemoryInTheWindowTests {
        private let a = Location.folder(URL(fileURLWithPath: "/fixtures/a", isDirectory: true))
        private let b = Location.folder(URL(fileURLWithPath: "/fixtures/b", isDirectory: true))

        /// Finder keeps an order per folder: sorted by size here, a folder is by size again whenever it is
        /// shown, in this window, in another one and after a restart, and the next folder is not.
        @Test func aFoldersOrderIsItsOwnInEveryWindow() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            world.settings.update { $0.viewStyle = .list }
            let controller = BrowserWindowController(services: world.services, location: a)
            #expect(controller.state.sort.key == .name)
            // A click on a list's heading and View > Sort By both arrive as a chosen order.
            controller.content(controller.content, didChooseSort: SortRule(key: .size))
            controller.state.setGroup(.kind)
            #expect(controller.viewMemory.entry(for: a, in: .list) == ViewMemory.Entry(sortKey: .size, ascending: false, group: .kind))
            controller.open(b)
            #expect(controller.state.sort.key == .name && controller.state.sort.ascending)
            #expect(controller.state.group == GroupKey.none)
            #expect(controller.content.sort.key == .name && controller.content.group == GroupKey.none)
            // (Being shown in the defaults is not a choice: the folder has no record.)
            #expect(controller.viewMemory.entry(for: b, in: .list) == nil)
            controller.open(a)
            #expect(controller.state.sort == SortRule(key: .size, ascending: false))
            #expect(controller.state.group == .kind)
            #expect(controller.content.sort.key == .size && controller.content.group == .kind)
            // Back and Forward count as going there.
            controller.goBack(nil)
            #expect(controller.location == b && controller.state.sort.key == .name)
            controller.goForward(nil)
            #expect(controller.location == a && controller.state.sort.key == .size)
            // Another window, as after a restart (the record is in the settings store).
            let second = BrowserWindowController(services: world.services, location: a)
            #expect(second.state.sort == SortRule(key: .size, ascending: false) && second.state.group == .kind)
            let third = BrowserWindowController(services: world.services, location: b)
            #expect(third.state.sort.key == .name && third.state.group == GroupKey.none)
            for window in [controller, second, third] { window.window?.close() }
        }

        /// A folder's list, its icons and its gallery each have their order, and column view has one for
        /// every folder, which new windows start with.
        @Test func theOrderIsPerKindOfViewAndColumnViewHasOneForEveryFolder() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            world.settings.update { $0.viewStyle = .list }
            let controller = BrowserWindowController(services: world.services, location: a)
            controller.state.chooseSort(by: .dateModified)
            controller.setViewStyle(.icon)
            #expect(controller.state.sort.key == .name)
            controller.state.chooseSort(by: .kind)
            controller.setViewStyle(.list)
            #expect(controller.state.sort == SortRule(key: .dateModified, ascending: false))
            controller.setViewStyle(.icon)
            #expect(controller.state.sort.key == .kind)
            // Column view: chosen in one folder, it is every folder's, in this window and in new ones.
            controller.setViewStyle(.column)
            #expect(controller.state.sort.key == .name)
            controller.state.chooseSort(by: .size)
            controller.open(b)
            #expect(controller.state.sort == SortRule(key: .size, ascending: false))
            #expect(controller.viewMemory.entry(for: b, in: .list) == nil)
            let second = BrowserWindowController(services: world.services, location: b)
            #expect(second.viewStyle == .column && second.state.sort.key == .size)
            // The folder's list is still by date.
            second.open(a)
            second.setViewStyle(.list)
            #expect(second.state.sort.key == .dateModified)
            controller.window?.close()
            second.window?.close()
        }

        /// Recents keeps the order chosen in it for every window (Finder has one record for Recents), and
        /// leaving it the window is in the next place's order.
        @Test func recentsKeepsItsOrderInEveryWindow() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            world.settings.update { $0.viewStyle = .list }
            let controller = BrowserWindowController(services: world.services, location: .recents)
            #expect(controller.state.sort == SortRule(key: .dateLastOpened, ascending: false))
            controller.state.chooseSort(by: .name)
            controller.open(a)
            #expect(controller.state.sort.key == .name)
            controller.state.chooseSort(by: .size)
            controller.open(.recents)
            #expect(controller.state.sort.key == .name)
            let second = BrowserWindowController(services: world.services, location: .recents)
            #expect(second.state.sort.key == .name && second.state.sort.ascending)
            #expect(second.content.sort.key == .name)
            // Chosen back in the second window, it is newest first in the next.
            second.state.chooseSort(by: .dateLastOpened)
            let third = BrowserWindowController(services: world.services, location: .recents)
            #expect(third.state.sort == SortRule(key: .dateLastOpened, ascending: false))
            for window in [controller, second, third] { window.window?.close() }
        }

        /// In column view Recents keeps the grouping chosen in it for every window, and folders are not
        /// grouped by it. A tab that comes back from the session file grouped, with nothing recorded for
        /// its place, keeps its grouping, which is the place's from then on.
        @Test func inColumnViewRecentsKeepsItsGroupingAndFoldersHaveTheirs() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            world.settings.update { $0.viewStyle = .column }
            let controller = BrowserWindowController(services: world.services, location: .recents)
            #expect(controller.state.sort.key == .name)
            controller.state.setGroup(.dateModified)
            let second = BrowserWindowController(services: world.services, location: .recents)
            #expect(second.viewStyle == .column && second.state.group == .dateModified && second.content.group == .dateModified)
            second.open(a)
            #expect(second.state.group == GroupKey.none && second.content.group == GroupKey.none)
            second.goBack(nil)
            #expect(second.location == .recents && second.state.group == .dateModified)
            // Grouped in a folder there: every folder's in column view, and Recents keeps its own.
            second.open(a)
            second.state.setGroup(.kind)
            second.open(b)
            #expect(second.state.group == .kind)
            second.open(.recents)
            #expect(second.state.group == .dateModified)

            let other = TestWorld()
            other.windows.parksWindows = true
            let state = BrowserState(history: NavigationHistory(.recents), viewStyle: .column)
            state.setGroup(.size)
            let restored = BrowserWindowController(services: other.services, state: state, places: .system())
            #expect(restored.state.group == .size)
            #expect(restored.viewMemory.entry(for: .recents, in: .column) == ViewMemory.Entry(sortKey: .name, ascending: true, group: .size))
            // (A new window there is in the view new windows have, with Recents' grouping.)
            let fresh = BrowserWindowController(services: other.services, location: .recents)
            #expect(fresh.state.group == .size)
            for window in [controller, second, restored, fresh] { window.window?.close() }
        }

        /// View Options' "Use as Defaults" makes this folder's order and grouping the one of every folder
        /// without its own, and "Restore to Defaults" gives a folder the defaults back. "Keep folders on
        /// top" changing is not a choice of an order.
        @Test func useAsDefaultsAndRestoreToDefaultsInViewOptions() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            world.settings.update { $0.viewStyle = .list }
            let controller = BrowserWindowController(services: world.services, location: a)
            controller.toggleViewOptions(nil)
            let options = try #require(ViewOptionsController.shared)
            func button(_ caption: String) throws -> NSButton { try #require(options.controls[caption] as? NSButton) }
            func press(_ caption: String) throws {
                let button = try button(caption)
                button.sendAction(button.action, to: button.target)
            }
            #expect(try !button("Restore to Defaults").isEnabled)
            world.settings.update { $0.keepsFoldersOnTop = true }
            #expect(controller.state.sort.foldersFirst)
            #expect(controller.viewMemory.entry(for: a, in: .list) == nil)
            controller.state.chooseSort(by: .dateAdded)
            #expect(try button("Restore to Defaults").isEnabled)
            try press("Use as Defaults")
            controller.open(b)
            #expect(controller.state.sort == SortRule(key: .dateAdded, ascending: false, foldersFirst: true))
            #expect(controller.viewMemory.entry(for: b, in: .list) == nil)
            // A folder with an order of its own keeps it, until it is given the defaults back.
            controller.state.chooseSort(by: .kind)
            try press("Use as Defaults")
            controller.open(a)
            #expect(controller.state.sort.key == .dateAdded)
            try press("Restore to Defaults")
            #expect(controller.viewMemory.entry(for: a, in: .list) == nil)
            #expect(controller.state.sort.key == .kind)
            // Column view has no such button: it has one order anyway.
            controller.setViewStyle(.column)
            #expect(options.controls["Use as Defaults"] == nil)
            options.hide()
            controller.window?.close()
        }

        /// Use Groups switches on the key grouped by last, in any window; and a folder given an order with
        /// "Always open in" before every folder had one keeps it until another is chosen.
        @Test func useGroupsRemembersItsKeyAndAnOldFolderRuleKeepsItsOrder() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            world.settings.update { $0.viewStyle = .list }
            let folderB = URL(fileURLWithPath: "/fixtures/b", isDirectory: true)
            FolderViewRules(store: world.services.store)
                .set(FolderViewRules.Rule(viewStyle: .list, browses: false, sortKey: .size, ascending: true, group: .kind), for: folderB)
            let controller = BrowserWindowController(services: world.services, location: a)
            controller.state.setGroup(.dateModified)
            controller.toggleGroups(nil)
            #expect(controller.state.group == GroupKey.none)
            let second = BrowserWindowController(services: world.services, location: .computer)
            second.toggleGroups(nil)
            #expect(second.state.group == .dateModified)
            // The folder with the old rule: its order, not yet in the record, is put on and stays out of it.
            second.open(b)
            #expect(second.state.sort == SortRule(key: .size, ascending: true) && second.state.group == .kind)
            #expect(second.viewMemory.entry(for: b, in: .list) == nil)
            second.state.chooseSort(by: .name)
            #expect(second.viewMemory.entry(for: b, in: .list) == ViewMemory.Entry(sortKey: .name, ascending: true, group: .kind))
            controller.window?.close()
            second.window?.close()
        }
    }
}
