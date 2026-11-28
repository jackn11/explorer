import AppKit
import Testing
@testable import ExplorerApp

extension UITests {
    /// Spotlight's launch brings every Explorer window forward; only the new one stays there.
    @Suite struct WindowStackKeeperTests {
        private func window(_ number: Int, explorer: Bool = false) -> StackedWindow { StackedWindow(number: number, isExplorer: explorer) }

        /// A window of Explorer's kind for the hidden harness (not released by AppKit when closed: Swift
        /// holds it).
        private func testWindow() -> ExplorerWindow {
            let made = ExplorerWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
            made.isReleasedWhenClosed = false
            return made
        }

        /// Front to back, each of Explorer's windows goes just below the nearest window that stood above it
        /// and is still there: below another app's window, or below another Explorer window it stood right
        /// behind. The new window, a window that is gone and one that stood in front of all stay put.
        @Test func eachWindowGoesBackBelowTheWindowThatStoodAboveIt() {
            // Before: Mail(1), Explorer A(10), Notes(2), Explorer B(11), Explorer C(12), Safari(3).
            let before = [window(1), window(10, explorer: true), window(2), window(11, explorer: true), window(12, explorer: true), window(3)]
            // After the launch: the new window (20) and every Explorer window in front.
            let after = [window(20, explorer: true), window(10, explorer: true), window(11, explorer: true), window(12, explorer: true),
                         window(1), window(2), window(3)]
            let moves = WindowStackKeeper.moves(record: before, now: after, keeping: 20)
            #expect(moves.map(\.window) == [10, 11, 12])
            #expect(moves.map(\.below) == [1, 2, 11])
            // Notes closed meanwhile: B goes below the next one up that is still there (A).
            let noNotes = after.filter { $0.number != 2 }
            #expect(WindowStackKeeper.moves(record: before, now: noNotes, keeping: 20).map(\.below) == [1, 10, 11])
            // A window that stood in front of all, or that is gone, is left alone.
            let frontmost = [window(10, explorer: true), window(1), window(11, explorer: true)]
            #expect(WindowStackKeeper.moves(record: frontmost, now: frontmost, keeping: 20).map(\.window) == [11])
            #expect(WindowStackKeeper.moves(record: before, now: [window(20, explorer: true), window(1)], keeping: 20).isEmpty)
        }

        /// The order is noted while Explorer is in the background, but a note in which every Explorer window
        /// stands in front of every other (the raise already happened) does not replace the last one.
        @Test func aNoteTakenAfterTheRaiseIsNotKept() {
            let screen = RecordingWindows()
            let keeper = WindowStackKeeper(windows: screen)
            screen.windowStack = [window(1), window(10, explorer: true), window(2)]
            keeper.note()
            screen.windowStack = [window(10, explorer: true), window(1), window(2)]
            keeper.note()
            #expect(keeper.record.map(\.number) == [1, 10, 2])
            // With nothing noted before, it is all there is.
            let fresh = WindowStackKeeper(windows: screen)
            fresh.note()
            #expect(fresh.record.map(\.number) == [10, 1, 2])
            #expect(WindowStackKeeper.isRaised([window(10, explorer: true), window(1)]))
            #expect(!WindowStackKeeper.isRaised([window(10, explorer: true)]))
            #expect(!WindowStackKeeper.isRaised([window(1), window(10, explorer: true)]))
        }

        /// The order is noted from the start, whenever Explorer is not the active app (a copy started in
        /// the background, as an install starts it, never goes to the background, and had noted nothing
        /// when Spotlight first brought it forward), and not while it is the active app.
        @Test func theOrderIsNotedFromTheStartWhileExplorerIsInTheBackground() async {
            let screen = RecordingWindows()
            let keeper = WindowStackKeeper(windows: screen)
            var active = false
            keeper.isActive = { active }
            screen.windowStack = [window(1), window(10, explorer: true)]
            keeper.start()
            defer { keeper.stop() }
            #expect(keeper.record.map(\.number) == [1, 10])
            active = true
            screen.windowStack = [window(10, explorer: true), window(1), window(2)]
            await HiddenWindows.settle(0.8)
            #expect(keeper.record.map(\.number) == [1, 10])
            active = false
            screen.windowStack = [window(2), window(10, explorer: true), window(1)]
            await HiddenWindows.settle(0.8)
            #expect(keeper.record.map(\.number) == [2, 10, 1])
        }

        /// Only a window opened right after the launch made Explorer active sends the others back; one opened
        /// while Explorer was already in front (File > New Explorer Window) leaves them where they are.
        @Test func onlyALaunchSendsTheOthersBack() async throws {
            defer { HiddenWindows.closeAll() }
            let screen = RecordingWindows()
            let keeper = WindowStackKeeper(windows: screen)
            var clock: TimeInterval = 100
            keeper.now = { clock }
            keeper.isActive = { true }   // the launch has made Explorer active by the time its window opens
            let old = testWindow()
            let new = testWindow()
            try HiddenWindows.show(old, .offDisplay)
            try HiddenWindows.show(new, .offDisplay)
            screen.windowStack = [window(1), window(old.windowNumber, explorer: true), window(2)]
            keeper.appResignedActive()
            keeper.appWillBecomeActive()
            screen.windowStack = [window(new.windowNumber, explorer: true), window(old.windowNumber, explorer: true), window(1), window(2)]
            keeper.putBack(except: new)
            #expect(screen.orders.count == 1 && screen.orders.first?.window == old.windowNumber && screen.orders.first?.below == 1)
            // Long after becoming active: nothing moves.
            clock += 10
            keeper.putBack(except: new)
            try await Task.sleep(for: .milliseconds(400))
            #expect(screen.orders.count == 2, "the second pass of the launch, and nothing for the later window")
            try HiddenWindows.checkNothingVisible()
        }

        /// The request for the new window can come before Explorer becomes the active app (2026-11-27: the
        /// log said "became active too long ago" and the window behind another app's came forward). The
        /// others then go back once Explorer has become active; an activation too late, or with no launch
        /// waiting, moves nothing.
        @Test func aLaunchThatComesBeforeTheActivationWaitsForIt() async throws {
            defer { HiddenWindows.closeAll() }
            let screen = RecordingWindows()
            let keeper = WindowStackKeeper(windows: screen)
            var clock: TimeInterval = 100
            keeper.now = { clock }
            var active = false
            keeper.isActive = { active }
            let old = testWindow()
            let new = testWindow()
            try HiddenWindows.show(old, .offDisplay)
            try HiddenWindows.show(new, .offDisplay)
            screen.windowStack = [window(1), window(old.windowNumber, explorer: true), window(2)]
            keeper.appResignedActive()
            // The request first: nothing moves yet.
            keeper.putBack(except: new)
            #expect(screen.orders.isEmpty)
            // Then Explorer becomes active, and every window with it: the old one goes back.
            clock += 0.5
            active = true
            keeper.appWillBecomeActive()
            screen.windowStack = [window(new.windowNumber, explorer: true), window(old.windowNumber, explorer: true), window(1), window(2)]
            keeper.appDidBecomeActive()
            #expect(screen.orders.count == 1 && screen.orders.first?.window == old.windowNumber && screen.orders.first?.below == 1)
            try await Task.sleep(for: .milliseconds(400))
            #expect(screen.orders.count == 2, "at once and a moment later")
            // Becoming active again with no launch waiting moves nothing.
            keeper.appDidBecomeActive()
            // A request whose activation comes too late moves nothing either.
            active = false
            keeper.putBack(except: new)
            clock += 5
            active = true
            keeper.appDidBecomeActive()
            try await Task.sleep(for: .milliseconds(400))
            #expect(screen.orders.count == 2)
            try HiddenWindows.checkNothingVisible()
        }

        /// With the window server: putting a parked window back asks the system, reads the list again and
        /// leaves the new window in front. Whether the window really goes behind another app's window cannot
        /// be seen here: a test process is never the active app, and the system lets a background app order
        /// its windows against another app's neither way (just below it, or behind all: both left the window
        /// in front, 2026-11-27); the installed app logs which way it went.
        @Test func puttingAWindowBackAsksTheSystemAndKeepsTheNewWindowInFront() throws {
            defer { HiddenWindows.closeAll() }
            let ours = testWindow()
            let new = testWindow()
            try HiddenWindows.show(ours, .offDisplay)
            let screen = ScreenWindowPresenter()
            guard let other = screen.windowStack.first(where: { !$0.isExplorer }) else { return }
            try HiddenWindows.show(new, .offDisplay)
            let keeper = WindowStackKeeper(windows: screen)
            keeper.replaceRecord([StackedWindow(number: other.number, isExplorer: false), StackedWindow(number: ours.windowNumber, isExplorer: true)])
            let outcome = keeper.apply(except: new.windowNumber)
            let after = screen.windowStack.map(\.number)
            print("put back from a background process: \(outcome); ours at \(String(describing: after.firstIndex(of: ours.windowNumber))) of \(after.count), the other app's at \(String(describing: after.firstIndex(of: other.number)))")
            #expect(outcome != .nothingToDo)
            #expect(after.firstIndex(of: new.windowNumber) == 0, "the new window stays in front")
            try HiddenWindows.checkNothingVisible()
        }

        /// When the system will not order against another app's window, the windows go behind every window,
        /// the front one first, so they keep their order among themselves.
        @Test func whenOrderingIsRefusedTheWindowsGoToTheBackInTheirOrder() throws {
            defer { HiddenWindows.closeAll() }
            let screen = RecordingWindows()
            let keeper = WindowStackKeeper(windows: screen)
            let a = testWindow(), b = testWindow(), new = testWindow()
            try HiddenWindows.show(a, .offDisplay)
            try HiddenWindows.show(b, .offDisplay)
            try HiddenWindows.show(new, .offDisplay)
            keeper.replaceRecord([window(1), window(a.windowNumber, explorer: true), window(2), window(b.windowNumber, explorer: true)])
            // The stand-in screen never changes: every ordering was "refused".
            screen.windowStack = [window(new.windowNumber, explorer: true), window(a.windowNumber, explorer: true), window(b.windowNumber, explorer: true), window(1), window(2)]
            #expect(keeper.apply(except: new.windowNumber) == .atTheBack)
            #expect(screen.sentBack == [a.windowNumber, b.windowNumber])
            try HiddenWindows.checkNothingVisible()
        }
    }
}
