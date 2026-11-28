import AppKit
import Testing
@testable import ExplorerApp

/// The test harness itself: real windows that can never be seen. Every UI test relies on these two
/// placements, so they are tested first.
extension UITests {
    @Suite struct HiddenWindowTests {
        private func makeWindow() -> (ExplorerWindow, NSTextField) {
            let window = ExplorerWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 200),
                                        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.title = "Explorer test"
            let field = NSTextField(string: "")
            field.frame = NSRect(x: 20, y: 140, width: 380, height: 24)
            window.contentView?.addSubview(field)
            return (window, field)
        }

        /// The copy progress window is a titled utility panel that centres itself before it is shown. With
        /// the screen unlocked it came up in the middle of the display instead of where it was parked
        /// (2026-11-25: transparent, and taken down by the harness). Such a panel must park like a window.
        @Test func aCentredUtilityPanelParksOutsideEveryDisplay() throws {
            defer { HiddenWindows.closeAll() }
            let panel = ExplorerPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 84),
                                      styleMask: [.titled, .utilityWindow], backing: .buffered, defer: true)
            panel.isReleasedWhenClosed = false
            panel.isFloatingPanel = false
            panel.hidesOnDeactivate = false
            panel.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 84))
            panel.center()
            let centred = panel.frame
            try HiddenWindows.show(panel, .offDisplay)
            // Where the window server has it is what decides whether it can be seen. (AppKit's own record of the
            // frame was seen to say a display's corner while the window server had the panel parked, with more
            // than one display attached.)
            let parked = try #require(HiddenWindows.serverWindows().first { $0.id == panel.windowNumber }?.bounds)
            print("utility panel: centred at \(centred), parked at \(parked) (AppKit says \(panel.frame))")
            #expect(!HiddenWindows.displays().contains { $0.intersects(parked) })
            try HiddenWindows.checkNothingVisible()
            #expect(!NSApp.isActive)
        }

        @Test func offDisplayWindowTakesTypedKeysWithoutFocus() throws {
            defer { HiddenWindows.closeAll() }
            let (window, field) = makeWindow()
            try HiddenWindows.show(window, .offDisplay)
            #expect(window.screen == nil)
            window.makeFirstResponder(field)
            HiddenWindows.type("abc", into: window)
            #expect(field.stringValue == "abc")
            #expect(!NSApp.isActive)
            // Which app is in front may change meanwhile; it must never be this one.
            #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier)
            try HiddenWindows.checkNothingVisible()
        }

        @Test(.enabled(if: HiddenWindows.picturesPossible)) func windowBehindTheWallpaperCanBeCaptured() throws {
            defer { HiddenWindows.closeAll() }
            let (window, _) = makeWindow()
            try HiddenWindows.show(window, .belowDesktop)
            try HiddenWindows.checkNothingVisible()
            let png = try HiddenWindows.capturePNG(window)
            let rep = try #require(NSBitmapImageRep(data: png))
            let scale = NSScreen.screens.first?.backingScaleFactor ?? 2
            #expect(rep.pixelsWide == Int(window.frame.width * scale))
            #expect(rep.pixelsHigh == Int(window.frame.height * scale))
            try HiddenWindows.saveSnapshot(window, named: "harness-window")
        }
    }
}
