import AppKit
import ExplorerCore
import ExplorerSystem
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

    /// A place has the options of a kind of view for itself, and its list's columns, beside its order;
    /// forgotten for a kind of view, the general ones apply there again. Column view has none.
    @Test func aPlaceKeepsOptionsAndColumnsOfItsOwn() {
        let store = MemoryStore()
        let memory = ViewMemory(store: store)
        #expect(memory.options(of: a, in: .icon) == nil && !memory.hasAnythingOfItsOwn(for: a, in: .icon))
        memory.rememberOptions(["iconViewIconSize": 96.0], of: a, in: .icon)
        #expect(memory.options(of: a, in: .icon)?["iconViewIconSize"] as? Double == 96)
        #expect(memory.options(of: a, in: .list) == nil && memory.options(of: a, in: .gallery) == nil)
        #expect(memory.options(of: b, in: .icon) == nil)
        #expect(memory.hasAnythingOfItsOwn(for: a, in: .icon) && !memory.hasAnythingOfItsOwn(for: a, in: .list))
        memory.rememberOptions(["columnTextSize": 15.0], of: a, in: .column)
        #expect(memory.options(of: a, in: .column) == nil && !memory.hasAnythingOfItsOwn(for: a, in: .column))
        // An order chosen there stands beside the options and leaves them alone.
        memory.remember(ViewMemory.Entry(sortKey: .size), for: a, in: .icon)
        #expect(memory.options(of: a, in: .icon)?["iconViewIconSize"] as? Double == 96)
        // The columns of its list.
        #expect(memory.columns(of: a) == nil)
        memory.rememberColumns([["id": "name", "width": 300.0, "hidden": false]], of: a)
        #expect(memory.columns(of: a)?.first?["width"] as? Double == 300)
        #expect(memory.hasAnythingOfItsOwn(for: a, in: .list) && !memory.hasOrder(for: a, in: .list))
        // Forgotten for its list: the columns go, what its icons have stays.
        memory.forget(a, in: .list)
        #expect(memory.columns(of: a) == nil && memory.options(of: a, in: .icon) != nil)
        #expect(memory.entry(for: a, in: .icon)?.sortKey == .size)
        memory.forget(a, in: .icon)
        #expect(memory.options(of: a, in: .icon) == nil && memory.entry(for: a, in: .icon) == nil)
        #expect(store.object(forKey: ViewMemory.key) == nil)
        // A folder that moved takes them along.
        memory.rememberOptions(["listTextSize": 15.0], of: a, in: .list)
        memory.rememberColumns([["id": "name", "width": 280.0, "hidden": false]], of: a)
        memory.move(from: a, to: b)
        #expect(memory.options(of: b, in: .list)?["listTextSize"] as? Double == 15 && memory.options(of: a, in: .list) == nil)
        #expect(memory.columns(of: b) != nil && memory.columns(of: a) == nil)
    }

    /// The settings in force at a place are the general ones with the place's own options over them. An
    /// option changed at a place makes all of that view's options the place's, as they were in force
    /// there: a later change of the general ones is not the place's. Everyone who listens is told.
    @Test func optionsChangedAtAPlaceAreInForceThereAndNowhereElse() {
        let settings = SettingsStore(store: MemoryStore())
        let listener = NSObject()
        var heard = 0
        settings.observe(listener) { _ in heard += 1 }
        #expect(settings.inForce(at: a, in: .list).listTextSize == 13 && !settings.hasOptions(at: a, in: .list))
        settings.update(at: a, in: .list) { $0.listTextSize = 16 }
        #expect(heard == 1)
        #expect(settings.inForce(at: a, in: .list).listTextSize == 16 && settings.hasOptions(at: a, in: .list))
        // The general settings, another folder and the folder's other views are as they were.
        #expect(settings.current.listTextSize == 13 && settings.current.ownSettings.isEmpty)
        #expect(settings.inForce(at: b, in: .list).listTextSize == 13 && !settings.hasOptions(at: a, in: .icon))
        #expect(settings.inForce(at: a, in: .icon) == settings.current)
        #expect(settings.inForce(at: nil, in: .list) == settings.current)
        // The list's other options became the folder's too, as they were: the general ones change, the
        // folder's stay.
        settings.update { settings in
            settings.usesRelativeDates = false
            settings.listTextSize = 12
        }
        #expect(heard == 2)
        #expect(settings.inForce(at: a, in: .list).usesRelativeDates && settings.inForce(at: a, in: .list).listTextSize == 16)
        #expect(!settings.inForce(at: b, in: .list).usesRelativeDates && settings.inForce(at: b, in: .list).listTextSize == 12)
        // Column view's options, and those of a place that keeps no record, are the general ones.
        settings.update(at: a, in: .column) { $0.columnTextSize = 15 }
        #expect(settings.current.columnTextSize == 15)
        settings.update(at: .airDrop, in: .list) { $0.listTextSize = 11 }
        #expect(settings.current.listTextSize == 11 && settings.inForce(at: a, in: .list).listTextSize == 16)
        // A view that knows of more than the record holds says what is in force (icon view: the options
        // Finder keeps with the folder); the change starts from that.
        var known = settings.current
        known.iconViewIconSize = 48
        settings.update(at: a, in: .icon, startingFrom: known) { $0.iconLabelOnBottom = false }
        #expect(settings.inForce(at: a, in: .icon).iconViewIconSize == 48 && !settings.inForce(at: a, in: .icon).iconLabelOnBottom)
        #expect(settings.current.iconViewIconSize == 64 && settings.current.iconLabelOnBottom)
        // No background is an option like any other: the folder has none where every other folder has one.
        settings.update { $0.iconBackground = "#102030" }
        #expect(settings.inForce(at: a, in: .icon).iconBackground == nil && settings.inForce(at: b, in: .icon).iconBackground == "#102030")
        settings.update(at: b, in: .icon) { $0.iconBackground = "#FFFFFF" }
        #expect(settings.inForce(at: b, in: .icon).iconBackground == "#FFFFFF" && settings.current.iconBackground == "#102030")
        // Recents and the other places that are searches keep theirs like a folder.
        settings.update(at: .recents, in: .gallery) { $0.galleryThumbnailSize = 96 }
        #expect(settings.inForce(at: .recents, in: .gallery).galleryThumbnailSize == 96 && settings.current.galleryThumbnailSize == 48)
        withExtendedLifetime(listener) {}
    }

    /// Recents has a view of its own, kept with its order and its grouping. Only folders and smart
    /// folders are forgotten for room: Recents' record stays however long ago it was changed.
    @Test func recentsHasAViewOfItsOwnAndKeepsItsRecord() {
        let store = MemoryStore()
        let memory = ViewMemory(store: store)
        #expect(ViewMemory.hasViewOfItsOwn(.recents) && !ViewMemory.hasViewOfItsOwn(a) && !ViewMemory.hasViewOfItsOwn(.tag("Red")))
        #expect(memory.viewStyle(of: .recents) == nil)
        memory.rememberViewStyle(.column, of: .recents)
        #expect(memory.viewStyle(of: .recents) == .column)
        // A folder has none (its view is the window's, or "Always open in").
        memory.rememberViewStyle(.list, of: a)
        #expect(memory.viewStyle(of: a) == nil && store.dictionary(forKey: ViewMemory.key)?.count == 1)
        // The view stands beside Recents' order and grouping, and each leaves the others alone.
        memory.remember(ViewMemory.Entry(sortKey: .name, group: .kind), for: .recents, in: .list)
        #expect(memory.viewStyle(of: .recents) == .column)
        memory.rememberViewStyle(.gallery, of: .recents)
        #expect(memory.entry(for: .recents, in: .list) == ViewMemory.Entry(sortKey: .name, ascending: true, group: .kind))
        memory.forget(.recents, in: .list)
        #expect(memory.entry(for: .recents, in: .list) == nil && memory.viewStyle(of: .recents) == .gallery)
        // More folders than the limit, all changed after Recents: Recents' record is still there.
        func folder(_ number: Int) -> Location { .folder(URL(fileURLWithPath: "/fixtures/many/\(number)", isDirectory: true)) }
        for number in 0...ViewMemory.limit { memory.remember(ViewMemory.Entry(sortKey: .kind), for: folder(number), in: .list) }
        #expect(memory.viewStyle(of: .recents) == .gallery)
        #expect(memory.entry(for: folder(0), in: .list) == nil && memory.entry(for: folder(1), in: .list) == nil)
        #expect(memory.entry(for: folder(2), in: .list) != nil)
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

        /// Recents has a view of its own, as Finder keeps one for Recents apart from the folders': it is
        /// shown in it in every window, whatever view the window had, and at the next place the window has
        /// its view again. A view chosen in Recents is Recents', not what new windows start with.
        @Test func recentsHasAViewOfItsOwnInEveryWindow() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            world.settings.update { $0.viewStyle = .list }
            // Until a view is chosen for Recents, the one it is first shown in is its own.
            let controller = BrowserWindowController(services: world.services, location: a)
            #expect(controller.viewMemory.viewStyle(of: .recents) == nil)
            controller.open(.recents)
            #expect(controller.viewStyle == .list && controller.viewMemory.viewStyle(of: .recents) == .list)
            controller.setViewStyle(.icon)
            #expect(controller.viewMemory.viewStyle(of: .recents) == .icon)
            #expect(world.settings.current.viewStyle == .list)
            // The next place is in the window's view; Back and Forward count as going there.
            controller.open(b)
            #expect(controller.viewStyle == .list && stubContent(of: controller)?.style == .list)
            controller.goBack(nil)
            #expect(controller.location == .recents && controller.viewStyle == .icon && stubContent(of: controller)?.style == .icon)
            controller.goForward(nil)
            #expect(controller.location == b && controller.viewStyle == .list)
            // A view chosen in a folder is the window's and what new windows start with; Recents keeps
            // its own.
            controller.setViewStyle(.column)
            #expect(world.settings.current.viewStyle == .column)
            #expect(controller.viewMemory.viewStyle(of: .recents) == .icon)
            controller.open(.recents)
            #expect(controller.viewStyle == .icon)
            // Another window, as after a restart: it starts at Recents in Recents' view, and at the next
            // place it has the view new windows start with.
            let second = BrowserWindowController(services: world.services, location: .recents)
            #expect(second.viewStyle == .icon && stubContent(of: second)?.style == .icon)
            second.open(a)
            #expect(second.viewStyle == .column)
            // Chosen in the second window's Recents, a view is Recents' in the first window too.
            second.open(.recents)
            second.setViewStyle(.gallery)
            controller.open(a)
            controller.open(.recents)
            #expect(controller.viewStyle == .gallery)
            // A tab that comes back from the session file at Recents in another view than Recents' is
            // shown in Recents'.
            let state = BrowserState(history: NavigationHistory(.recents), viewStyle: .list)
            let restored = BrowserWindowController(services: world.services, state: state, places: .system())
            #expect(restored.viewStyle == .gallery)
            restored.open(b)
            #expect(restored.viewStyle == .column)
            for window in [controller, second, restored] { window.window?.close() }
        }

        /// Leaving Recents for a folder the file view went to by itself (column view browsing on), a view
        /// chosen there is the window's and stays at the next place. And a folder that always opens in a
        /// view keeps its rule on the way through Recents: the window's own view comes back after both.
        @Test func aViewChosenAfterRecentsStaysAndAFoldersRuleHoldsAroundIt() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            world.settings.update { $0.viewStyle = .column }
            let controller = BrowserWindowController(services: world.services, location: .recents)
            #expect(controller.viewStyle == .column)
            controller.state.go(to: a, as: .browsed)
            controller.setViewStyle(.list)
            #expect(world.settings.current.viewStyle == .list && controller.viewMemory.viewStyle(of: .recents) == .column)
            controller.open(b)
            #expect(controller.viewStyle == .list)

            // b always opens as icons, and folders opened from it do not keep that view.
            let folderB = URL(fileURLWithPath: "/fixtures/b", isDirectory: true)
            FolderViewRules(store: world.services.store).set(FolderViewRules.Rule(viewStyle: .icon, browses: false), for: folderB)
            controller.open(a)
            controller.open(b)
            #expect(controller.viewStyle == .icon)
            controller.open(.recents)
            #expect(controller.viewStyle == .column)
            controller.open(a)
            #expect(controller.viewStyle == .list)
            // From Recents straight to the folder with the rule, and on: the rule's view, then the window's.
            controller.open(.recents)
            controller.open(b)
            #expect(controller.viewStyle == .icon)
            controller.open(a)
            #expect(controller.viewStyle == .list)
            controller.window?.close()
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
            // (A new window there is in Recents' view, column view as the tab that came back, with
            // Recents' grouping.)
            let fresh = BrowserWindowController(services: other.services, location: .recents)
            #expect(fresh.viewStyle == .column && fresh.state.group == .size)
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

        /// View Options in a folder's list, icons or gallery: an option changed there is the folder's own,
        /// the next folder keeps the general ones, and the folder has its own again when it is shown
        /// again. "Use as Defaults" makes them every folder's that has none; "Restore to Defaults" gives the
        /// folder the general ones back. The status bar's slider sizes the icons of the place shown.
        @Test func viewOptionsAreTheFoldersOwnUntilUsedAsDefaults() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            world.settings.update { $0.viewStyle = .list }
            // (A Finder that was never set to anything: what "Restore to Defaults" gives back at the end.)
            world.services.finderPreferences = { FinderPreferences(finder: [:], global: [:]) }
            let controller = BrowserWindowController(services: world.services, location: a)
            controller.toggleViewOptions(nil)
            let options = try #require(ViewOptionsController.shared)
            defer { options.hide() }
            func popup(_ caption: String) throws -> NSPopUpButton { try #require(options.controls[caption] as? NSPopUpButton) }
            func button(_ caption: String) throws -> NSButton { try #require(options.controls[caption] as? NSButton) }
            func choose(_ caption: String, _ title: String) throws {
                let control = try popup(caption)
                control.selectItem(withTitle: title)
                control.sendAction(control.action, to: control.target)
            }
            func press(_ caption: String) throws {
                let control = try button(caption)
                control.sendAction(control.action, to: control.target)
            }
            func inForce(_ place: Location, _ style: ViewStyle) -> BrowserSettings { world.settings.inForce(at: place, in: style) }
            #expect(try !button("Restore to Defaults").isEnabled)
            try choose("Text size:", "16")
            #expect(inForce(a, .list).listTextSize == 16)
            #expect(world.settings.current.listTextSize == 13 && world.settings.current.ownSettings.isEmpty)
            #expect(controller.hasViewOfItsOwn)
            #expect(try button("Restore to Defaults").isEnabled)
            // The next folder is in the general size, and the window says so; back, the folder's own.
            controller.open(b)
            #expect(try popup("Text size:").titleOfSelectedItem == "13")
            #expect(try !button("Restore to Defaults").isEnabled && !controller.hasViewOfItsOwn)
            controller.goBack(nil)
            #expect(try popup("Text size:").titleOfSelectedItem == "16")
            // Its icons have their own options, apart from its list's.
            controller.setViewStyle(.icon)
            #expect(try popup("Text size:").titleOfSelectedItem == "12")
            try choose("Label position:", "Right")
            #expect(!inForce(a, .icon).iconLabelOnBottom && world.settings.current.iconLabelOnBottom)
            #expect(inForce(a, .list).listTextSize == 16)
            // The status bar's slider: the icons of this folder.
            controller.statusBar.onIconSize?(96)
            #expect(inForce(a, .icon).iconViewIconSize == 96 && world.settings.current.iconViewIconSize == 64)
            #expect(inForce(b, .icon).iconViewIconSize == 64 && inForce(b, .icon).iconLabelOnBottom)
            // Use as Defaults: every folder without icon options of its own is shown like this one.
            try press("Use as Defaults")
            #expect(world.settings.current.iconViewIconSize == 96 && !world.settings.current.iconLabelOnBottom)
            #expect(world.settings.current.ownSettings.isSuperset(of: ["iconViewIconSize", "iconLabelOnBottom"]))
            #expect(inForce(b, .icon).iconViewIconSize == 96 && !inForce(b, .icon).iconLabelOnBottom)
            // (Its list's are not made the defaults by that.)
            #expect(world.settings.current.listTextSize == 13)
            // Restore to Defaults: the folder's icons have the general options again (which are its own
            // of a moment ago); once more, where the folder has nothing of its own: the general options
            // changed in Explorer are as at the start again.
            #expect(controller.hasViewOfItsOwn)
            try press("Restore to Defaults")
            #expect(!world.settings.hasOptions(at: a, in: .icon) && world.settings.hasOptions(at: a, in: .list))
            #expect(inForce(a, .icon).iconViewIconSize == 96)
            #expect(try button("Restore to Defaults").isEnabled)
            try press("Restore to Defaults")
            #expect(world.settings.current.ownSettings.isEmpty)
            #expect(world.settings.current.iconViewIconSize == 64 && world.settings.current.iconLabelOnBottom)
            #expect(try !button("Restore to Defaults").isEnabled)
            // Column view's options are every place's.
            controller.setViewStyle(.column)
            #expect(!controller.keepsOptionsOfItsOwn)
            try choose("Text size:", "15")
            #expect(world.settings.current.columnTextSize == 15 && world.settings.current.ownSettings == ["columnTextSize"])
            // Use as Defaults in a folder's list: its columns, where it has its own, are the general ones.
            controller.open(b)
            controller.setViewStyle(.list)
            let columns: [[String: Any]] = [["id": "name", "width": 310.0, "hidden": false], ["id": "kind", "width": 140.0, "hidden": false]]
            controller.viewMemory.rememberColumns(columns, of: b)
            #expect(world.services.store.object(forKey: ListViewController.layoutKey) == nil)
            try press("Use as Defaults")
            #expect((world.services.store.object(forKey: ListViewController.layoutKey) as? [[String: Any]])?.count == 2)
            #expect(controller.viewMemory.columns(of: b)?.count == 2)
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
