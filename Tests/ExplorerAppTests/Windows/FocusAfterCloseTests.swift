import AppKit
import Testing
@testable import ExplorerApp

extension UITests {
    /// Closing the Explorer window being worked in: the keyboard goes to the window that stood right behind
    /// it. When that is another app's window, that app is made active and Explorer's other windows cannot take
    /// the keyboard meanwhile, so the system brings none of them forward from behind other windows.
    @Suite struct FocusAfterCloseTests {
        private func window(_ number: Int, explorer: Bool = false, owner: pid_t = 0) -> StackedWindow {
            StackedWindow(number: number, isExplorer: explorer, owner: owner)
        }

        /// A window of Explorer's kind for the hidden harness (not released by AppKit when closed: Swift
        /// holds it).
        private func testWindow() -> ExplorerWindow {
            let made = ExplorerWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            made.isReleasedWhenClosed = false
            return made
        }

        @Test func theAppBehindTheClosedWindow() {
            let stack = [window(10, explorer: true), window(1, owner: 501), window(11, explorer: true)]
            #expect(FocusAfterClose.appBehind(10, in: stack) == 501)
            // An Explorer window right behind: the system's choice is that one anyway.
            #expect(FocusAfterClose.appBehind(10, in: [window(10, explorer: true), window(11, explorer: true), window(1, owner: 501)]) == nil)
            // Nothing behind it, an owner that is not known, a window that is not in the list.
            #expect(FocusAfterClose.appBehind(10, in: [window(1, owner: 501), window(10, explorer: true)]) == nil)
            #expect(FocusAfterClose.appBehind(10, in: [window(10, explorer: true), window(1)]) == nil)
            #expect(FocusAfterClose.appBehind(99, in: stack) == nil)
        }

        @Test func closingTheWindowBeingWorkedInHandsTheKeyboardToTheAppBehind() async throws {
            defer { HiddenWindows.closeAll() }
            let screen = RecordingWindows()
            let focus = FocusAfterClose(windows: screen)
            var active = true
            focus.isActive = { active }
            focus.passOverFor = .milliseconds(300)
            let closing = testWindow()
            let other = testWindow()
            focus.appWindows = { [closing, other] }
            try HiddenWindows.show(closing, .offDisplay)
            try HiddenWindows.show(other, .offDisplay)
            closing.drawAsFocusedWindow()   // it has the keyboard, as the window being worked in does
            focus.start()
            defer { focus.stop() }
            // Another app's window right behind the one that closes; one of Explorer's further back.
            screen.windowStack = [window(closing.windowNumber, explorer: true), window(1, owner: 4242), window(other.windowNumber, explorer: true)]
            closing.close()
            #expect(screen.activated == [4242])
            #expect(other.passedOverForKeyboard && !other.canBecomeKey && !other.canBecomeMain)
            try await Task.sleep(for: .milliseconds(500))
            #expect(!other.passedOverForKeyboard && other.canBecomeKey, "able to take the keyboard again soon after")

            // An Explorer window right behind: the system's way stands, nothing is passed over.
            let second = testWindow()
            focus.appWindows = { [second, other] }
            try HiddenWindows.show(second, .offDisplay)
            second.drawAsFocusedWindow()
            screen.windowStack = [window(second.windowNumber, explorer: true), window(other.windowNumber, explorer: true), window(1, owner: 4242)]
            second.close()
            #expect(screen.activated == [4242])
            #expect(!other.passedOverForKeyboard)

            // While Explorer is not the active app, or for a window without the keyboard: nothing.
            let third = testWindow()
            focus.appWindows = { [third, other] }
            try HiddenWindows.show(third, .offDisplay)
            third.drawAsFocusedWindow()
            screen.windowStack = [window(third.windowNumber, explorer: true), window(1, owner: 4242), window(other.windowNumber, explorer: true)]
            active = false
            third.close()
            active = true
            let fourth = testWindow()
            try HiddenWindows.show(fourth, .offDisplay)
            screen.windowStack = [window(fourth.windowNumber, explorer: true), window(1, owner: 4242), window(other.windowNumber, explorer: true)]
            fourth.close()
            #expect(screen.activated == [4242])
            #expect(!other.passedOverForKeyboard)
            try HiddenWindows.checkNothingVisible()
        }
    }
}
