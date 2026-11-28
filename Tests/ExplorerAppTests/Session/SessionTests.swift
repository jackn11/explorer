import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

/// Windows, tabs and the session file. Windows are only recorded (`TestWorld`), never shown; the session
/// file is in a scratch folder.
extension UITests {
    @Suite struct SessionTests {
        /// A scheduler that only keeps the work, so a test decides when "a second later" is.
        private final class Later {
            var pending: [@MainActor () -> Void] = []
            var cancelled = 0

            var scheduler: SessionStore.Scheduler {
                { [self] _, work in
                    pending.append(work)
                    return { [self] in
                        cancelled += 1
                        if !pending.isEmpty { pending.removeLast() }
                    }
                }
            }

            func run() {
                let work = pending
                pending = []
                for each in work { each() }
            }
        }

        private func makeManager(_ world: TestWorld, places: SystemPlaces = .fixture()) -> WindowManager {
            WindowManager(services: world.services, places: places)
        }

        @Test func aNewWindowOpensAtHomeUntilTheFirstLaunchIsDealtWithThenWhereFinderSays() {
            let world = TestWorld()
            let manager = makeManager(world)
            #expect(manager.newWindow().location == folderPlace("/fixtures/home"))
            world.store.set(true, forKey: WindowManager.firstLaunchKey)
            world.settings.update { $0.newWindowTarget = .recents }
            #expect(manager.newWindow().location == .recents)
            world.settings.update { $0.newWindowTarget = .documents }
            #expect(manager.newWindow().location == .folder(SystemPlaces.fixture().documents))
            #expect(world.windows.shown.count == 3)
            #expect(manager.controllers.count == 3)
        }

        @Test func aTabGoesRightAfterItsWindowAndAClosedOneIsForgotten() {
            let world = TestWorld()
            let manager = makeManager(world)
            let first = manager.newWindow(at: folderPlace("/fixtures/a"))
            let second = manager.newTab(in: first, at: folderPlace("/fixtures/b"))
            let third = manager.newTab(in: first, at: folderPlace("/fixtures/c"))
            #expect(world.windows.shown.count == 1)
            #expect(world.windows.tabs.count == 2)
            // The newest tab sits right after the one it was opened from.
            #expect(manager.controllers.map(\.location) == [folderPlace("/fixtures/a"), folderPlace("/fixtures/c"), folderPlace("/fixtures/b")])
            #expect(manager.frontController === third)
            second.window?.close()
            #expect(manager.controllers.map(\.location) == [folderPlace("/fixtures/a"), folderPlace("/fixtures/c")])
            first.window?.close()
            third.window?.close()
            #expect(manager.controllers.isEmpty)
        }

        @Test func aFolderFromAnotherAppOpensInATabOrAWindowAsTheSettingSaysAndAFileSelectsItself() async {
            let world = TestWorld()
            let manager = makeManager(world)
            manager.newWindow(at: folderPlace("/fixtures/a"))
            world.settings.update { $0.opensFoldersInTabs = true }
            await manager.open([URL(fileURLWithPath: "/fixtures/b", isDirectory: true)]).value
            #expect(world.windows.tabs.count == 1)
            world.settings.update { $0.opensFoldersInTabs = false }
            await manager.open([URL(fileURLWithPath: "/fixtures/c", isDirectory: true)]).value
            #expect(world.windows.shown.count == 2)
            // A file: its folder, with the file selected.
            await manager.open([URL(fileURLWithPath: "/fixtures/d/report.pdf", isDirectory: false)]).value
            let last = manager.controllers[manager.controllers.count - 1]
            #expect(last.location == folderPlace("/fixtures/d"))
            #expect(world.components.contentViews.last?.shown.last?.selecting.map(\.lastPathComponent) == ["report.pdf"])
        }

        @Test func windowsTabsPlacesViewsAndHistoriesComeBackFromTheFile() async throws {
            let scratch = try BrowserScratch()
            let file = scratch.url.appendingPathComponent("Session.json")
            let world = TestWorld()
            let manager = makeManager(world)
            let store = SessionStore(file: file, scheduler: Later().scheduler)
            manager.session = store
            let first = manager.newWindow(at: folderPlace("/fixtures/a"))
            first.open(folderPlace("/fixtures/a/deeper"))
            let tab = manager.newTab(in: first, at: folderPlace("/fixtures/b"))
            tab.setViewStyle(.list)
            tab.state.chooseSort(by: .size)
            let other = manager.newWindow(at: .recents)
            other.toggleHiddenFiles(nil)
            // Hidden files are one switch for every window, as Finder's key is: the others followed.
            #expect(first.state.showsHidden && tab.state.showsHidden)
            store.saveNow()

            let saved = try #require(await SessionStore.load(from: file))
            #expect(saved.windows.map(\.tabs.count) == [2, 1])
            #expect(saved.windows[0].selectedTab == 1)

            // A new run of the app: other services, another manager, the same file.
            let nextWorld = TestWorld()
            let next = makeManager(nextWorld)
            #expect(await next.restore(saved))
            #expect(next.controllers.map(\.location) == [folderPlace("/fixtures/a/deeper"), folderPlace("/fixtures/b"), .recents])
            #expect(nextWorld.windows.shown.count == 2)
            #expect(nextWorld.windows.tabs.count == 1)
            #expect(nextWorld.windows.selectedTabs.count == 2)
            let restoredFirst = next.controllers[0], restoredTab = next.controllers[1], restoredOther = next.controllers[2]
            // The history came back: Back leads to where the first tab was before.
            #expect(restoredFirst.history.backList.map(\.location) == [folderPlace("/fixtures/a")])
            #expect(restoredTab.viewStyle == .list)
            #expect(restoredTab.state.sort.key == .size)
            #expect(restoredOther.state.showsHidden)
            #expect(restoredFirst.state.showsHidden)
            for controller in manager.controllers + next.controllers { controller.window?.close() }
        }

        /// A new window always opens at the default size, whatever size the last one was left at. A window
        /// that comes back from the session keeps the size it was saved with, and on a screen the default
        /// does not fit on, a new window is made to fit.
        @Test func aNewWindowOpensAtTheDefaultSizeWhateverTheLastOneWasLeftAt() async throws {
            let size = BrowserWindowController.defaultWindowSize
            #expect(size == NSSize(width: 814, height: 471))
            let world = TestWorld()
            let manager = makeManager(world)
            let first = manager.newWindow(at: folderPlace("/fixtures/a"))
            let firstWindow = try #require(first.window)
            #expect(firstWindow.frame.size == size)
            // Left larger, somewhere else: the next new window is the default size again.
            let left = NSRect(x: 300, y: 200, width: 1300, height: 900)
            firstWindow.setFrame(left, display: false)
            let second = manager.newWindow(at: folderPlace("/fixtures/b"))
            #expect(second.window?.frame.size == size)
            #expect(firstWindow.frame == left)
            // One that comes back from the session keeps the size it was saved with.
            let saved = manager.snapshot()
            let next = makeManager(TestWorld())
            #expect(await next.restore(saved))
            #expect(next.controllers.first?.window?.frame == left)
            #expect(next.controllers.last?.window?.frame.size == size)
            // A screen smaller than the default: the new window is made to fit on it.
            let small = TestWorld()
            small.windows.screenFrames = [CGRect(x: 0, y: 0, width: 600, height: 400)]
            let cramped = makeManager(small)
            #expect(cramped.newWindow(at: folderPlace("/fixtures/a")).window?.frame == CGRect(x: 0, y: 0, width: 600, height: 400))
            for controller in manager.controllers + next.controllers + cramped.controllers { controller.window?.close() }
        }

        /// Opening Explorer never brings old tabs back: a launch opens one new window whatever the session
        /// file holds, unless "Reopen windows from last time" was switched on in Explorer's Settings, or an
        /// install started Explorer again in place of the copy that was open.
        @Test func aLaunchOpensOneNewWindowAndBringsNothingBackUnlessAsked() async throws {
            #expect(!BrowserSettings().reopensWindows)
            #expect(!AppDelegate.bringsBackWindows(setting: false, arguments: ["Explorer"]))
            #expect(AppDelegate.bringsBackWindows(setting: true, arguments: ["Explorer"]))
            #expect(AppDelegate.bringsBackWindows(setting: false, arguments: ["Explorer", AppDelegate.resumeArgument]))
            // What was stored while it was on by default is not followed; a choice made since is.
            #expect(!BrowserSettings(dictionary: ["reopensWindows": true], startingFrom: BrowserSettings()).reopensWindows)
            var chosen = BrowserSettings()
            chosen.reopensWindows = true
            #expect(BrowserSettings(dictionary: chosen.dictionary(), startingFrom: BrowserSettings()).reopensWindows)

            // A session of one window with two tabs is on disk.
            let scratch = try BrowserScratch()
            let file = scratch.url.appendingPathComponent("Session.json")
            let before = TestWorld()
            let manager = makeManager(before)
            let store = SessionStore(file: file, scheduler: Later().scheduler)
            manager.session = store
            let first = manager.newWindow(at: folderPlace("/fixtures/a"))
            manager.newTab(in: first, at: folderPlace("/fixtures/b"))
            store.saveNow()
            manager.session = nil
            for controller in manager.controllers { controller.window?.close() }
            let saved = try Data(contentsOf: file)

            // Each launch reads a copy of its own (a launch writes its file again as its windows open).
            func launch(_ name: String, setting: Bool, arguments: [String]) async throws -> [Location] {
                let copy = scratch.url.appendingPathComponent(name)
                try saved.write(to: copy)
                let world = TestWorld()
                world.settings.update { $0.reopensWindows = setting }
                let delegate = AppDelegate(services: { world.services }, places: .fixture(), sessionFile: copy,
                                           initialSearchScope: { .thisMac }, fullDiskAccess: { .granted }, arguments: arguments)
                delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
                await delegate.launch?.value
                let shown = delegate.windows?.controllers.map(\.location) ?? []
                delegate.windows?.controllers.forEach { $0.window?.close() }
                return shown
            }
            let fresh = try await launch("Fresh.json", setting: false, arguments: ["Explorer"])
            #expect(fresh.count == 1)
            #expect(fresh != [folderPlace("/fixtures/a")])
            let chosenOn = try await launch("Chosen.json", setting: true, arguments: ["Explorer"])
            #expect(chosenOn == [folderPlace("/fixtures/a"), folderPlace("/fixtures/b")])
            let afterAnInstall = try await launch("Install.json", setting: false, arguments: ["Explorer", AppDelegate.resumeArgument])
            #expect(afterAnInstall == [folderPlace("/fixtures/a"), folderPlace("/fixtures/b")])
        }

        /// A window that was on a display which is no longer attached came back at its saved place: off
        /// every screen, where it could not be seen or reached. It comes back on a screen that is there.
        @Test func aWindowSavedOnAScreenThatIsGoneComesBackOnOneThatIsThere() async throws {
            let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
            // On the screen: kept to the point.
            let fine = CGRect(x: 200, y: 150, width: 980, height: 620)
            #expect(WindowFrames.onScreen(fine, screens: [screen]) == fine)
            // Partly over the right edge with its top in reach: kept too (the user put it there).
            let hanging = CGRect(x: 1500, y: 150, width: 980, height: 620)
            #expect(WindowFrames.onScreen(hanging, screens: [screen]) == hanging)
            // On a second display to the right that is gone: moved onto the screen, same size.
            let gone = CGRect(x: 2100, y: 300, width: 980, height: 620)
            let back = WindowFrames.onScreen(gone, screens: [screen])
            #expect(back.size == gone.size)
            #expect(screen.contains(back))
            // The same window while that display is attached stays where it is.
            let second = CGRect(x: 1920, y: 0, width: 2560, height: 1440)
            #expect(WindowFrames.onScreen(gone, screens: [screen, second]) == gone)
            // Only a sliver of its top left on the screen (under 100 points): brought in.
            let sliver = CGRect(x: 1850, y: 300, width: 980, height: 620)
            #expect(screen.contains(WindowFrames.onScreen(sliver, screens: [screen])))
            // Bigger than the screen there is now: made to fit.
            let huge = CGRect(x: 4000, y: -300, width: 2400, height: 1400)
            let fitted = WindowFrames.onScreen(huge, screens: [screen])
            #expect(fitted == screen)
            // Above the screen's top (the toolbar out of reach): brought down.
            let high = CGRect(x: 200, y: 900, width: 980, height: 620)
            #expect(WindowFrames.onScreen(high, screens: [screen]).maxY == screen.maxY)
            // Of two screens, the one the window overlaps most takes it.
            let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
            let above = CGRect(x: -1500, y: 800, width: 980, height: 620)
            #expect(left.contains(WindowFrames.onScreen(above, screens: [screen, left])))
            // One that overlaps none goes to the main screen.
            let nowhere = CGRect(x: -1500, y: -900, width: 980, height: 620)
            #expect(screen.contains(WindowFrames.onScreen(nowhere, screens: [screen, left])))
            // No screens known, or no frame to speak of: nothing is changed.
            #expect(WindowFrames.onScreen(gone, screens: []) == gone)
            #expect(WindowFrames.onScreen(.zero, screens: [screen]) == .zero)

            // And a restored session uses it.
            let world = TestWorld()
            world.windows.screenFrames = [screen]
            let manager = makeManager(world)
            var snapshot = SessionSnapshot()
            let state = BrowserState(location: folderPlace("/fixtures/a"), viewStyle: .list)
            snapshot.windows = [SessionSnapshot.Window(tabs: [state.sessionTab], selectedTab: 0, frame: SessionSnapshot.Frame(gone))]
            #expect(await manager.restore(snapshot))
            let frame = try #require(manager.controllers.first?.window?.frame)
            #expect(screen.contains(frame))
            #expect(frame.size == gone.size)
            for controller in manager.controllers { controller.window?.close() }
        }

        @Test func theFileIsWrittenOnceASecondAfterTheLastChange() async throws {
            let scratch = try BrowserScratch()
            let file = scratch.url.appendingPathComponent("Session.json")
            let world = TestWorld()
            let manager = makeManager(world)
            let later = Later()
            let store = SessionStore(file: file, scheduler: later.scheduler)
            manager.session = store
            let window = manager.newWindow(at: folderPlace("/fixtures/a"))
            window.open(folderPlace("/fixtures/b"))
            window.open(folderPlace("/fixtures/c"))
            // Several changes, one write waiting, nothing on disk yet.
            #expect(store.hasPendingChange)
            #expect(later.pending.count == 1)
            #expect(!FileManager.default.fileExists(atPath: file.path))
            later.run()
            await store.waitForWrites()
            #expect(!store.hasPendingChange)
            let saved = try #require(await SessionStore.load(from: file))
            #expect(saved.windows.first?.tabs.first?.place.location == folderPlace("/fixtures/c"))
            window.window?.close()
        }

        @Test func aFolderThatIsGoneGivesWayToTheNearestOneAboveItAndAnUnreadableFileRestoresNothing() async throws {
            let scratch = try BrowserScratch()
            let file = scratch.url.appendingPathComponent("Session.json")
            let world = TestWorld()
            let manager = makeManager(world)
            let store = SessionStore(file: file, scheduler: Later().scheduler)
            manager.session = store
            manager.newWindow(at: folderPlace("/fixtures/gone/deep"))
            store.saveNow()
            let saved = try #require(await SessionStore.load(from: file))

            var places = SystemPlaces.fixture()
            places.nearestExistingFolder = { _ in URL(fileURLWithPath: "/fixtures", isDirectory: true) }
            let nextWorld = TestWorld()
            let next = makeManager(nextWorld, places: places)
            #expect(await next.restore(saved))
            #expect(next.controllers.map(\.location) == [folderPlace("/fixtures")])

            // Nothing at all is left of the place: no window for it.
            places.nearestExistingFolder = { _ in nil }
            let emptyWorld = TestWorld()
            let empty = makeManager(emptyWorld, places: places)
            #expect(await empty.restore(saved) == false)
            #expect(empty.controllers.isEmpty)

            // A file that is not a session restores nothing and breaks nothing.
            try Data("not a session".utf8).write(to: file)
            #expect(await SessionStore.load(from: file) == nil)
            #expect(await SessionStore.load(from: scratch.url.appendingPathComponent("missing.json")) == nil)
            for controller in manager.controllers + next.controllers { controller.window?.close() }
        }
    }
}
