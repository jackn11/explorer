import AppKit
import Testing
@testable import ExplorerApp

/// Scrolling with the wheel's button, in a window nobody sees: a list that scrolls up and down inside a strip
/// that scrolls sideways, as a column of column view is.
extension UITests {
    @Suite struct WheelButtonScrollerTests {
        private final class Flipped: NSView {
            override var isFlipped: Bool { true }
        }

        /// The window, the strip (2000 wide in a room of 400) and the list in it (3000 high in a room of 300).
        private func makeRig() throws -> (window: ExplorerWindow, strip: NSScrollView, list: NSScrollView, scroller: WheelButtonScroller) {
            let window = ExplorerWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled, .resizable],
                                        backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let strip = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
            strip.hasHorizontalScroller = true
            let wide = Flipped(frame: NSRect(x: 0, y: 0, width: 2000, height: 300))
            strip.documentView = wide
            let list = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
            list.hasVerticalScroller = true
            // (As wide as the list shows: beside its bar the list has nothing to scroll sideways.)
            list.documentView = Flipped(frame: NSRect(x: 0, y: 0, width: list.contentSize.width, height: 3000))
            wide.addSubview(list)
            window.contentView = strip
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 400, height: 300))
            let scroller = WheelButtonScroller(window: window)
            // The clock stands still: only the steps the test takes scroll anything.
            scroller.now = { 0 }
            return (window, strip, list, scroller)
        }

        private func input(_ kind: WheelButtonScroller.Input.Kind, _ x: CGFloat, _ y: CGFloat) -> WheelButtonScroller.Input {
            WheelButtonScroller.Input(kind: kind, location: NSPoint(x: x, y: y))
        }

        @Test func nothingMovesNearThePlaceAndFarOutItIsFast() {
            #expect(WheelButtonScroller.speed(at: 0) == 0)
            #expect(WheelButtonScroller.speed(at: WheelButtonScroller.stillZone) == 0)
            #expect(WheelButtonScroller.speed(at: -WheelButtonScroller.stillZone) == 0)
            let near = WheelButtonScroller.speed(at: 20), far = WheelButtonScroller.speed(at: 200)
            #expect(near > 0 && near < 150)
            #expect(far > 2000)
            #expect(WheelButtonScroller.speed(at: -200) == far)
            #expect(WheelButtonScroller.speed(at: 100_000) == WheelButtonScroller.fastest)
        }

        /// The wheel held and the pointer moved right and down: the list scrolls down and the strip
        /// around it sideways, each as fast as the pointer is far; letting go stops it; neither goes past
        /// its end.
        @Test func heldAndMovedItScrollsDownAndSidewaysAndStopsWhenLetGo() throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            #expect(rig.scroller.handle(input(.buttonDown, 100, 150)))
            #expect(rig.scroller.isOn)
            #expect(rig.scroller.marker.superview != nil)
            // Not yet moved: nothing scrolls.
            rig.scroller.step(1)
            #expect(rig.list.contentView.bounds.minY == 0 && rig.strip.contentView.bounds.minX == 0)
            // 60 to the right and 80 down (the window's y grows upwards).
            #expect(rig.scroller.handle(input(.buttonDragged, 160, 70)))
            rig.scroller.step(0.5)
            let right = WheelButtonScroller.speed(at: 60) * 0.5, down = WheelButtonScroller.speed(at: 80) * 0.5
            #expect(abs(rig.strip.contentView.bounds.minX - right) <= 1, "the strip stands at \(rig.strip.contentView.bounds.minX), expected \(right)")
            #expect(abs(rig.list.contentView.bounds.minY - down) <= 1, "the list stands at \(rig.list.contentView.bounds.minY), expected \(down)")
            // Back up and to the left of the place: it scrolls back.
            #expect(rig.scroller.handle(input(.buttonDragged, 40, 230)))
            rig.scroller.step(0.25)
            #expect(rig.strip.contentView.bounds.minX < right - 20)
            #expect(rig.list.contentView.bounds.minY < down - 20)
            // Never past an end.
            #expect(rig.scroller.handle(input(.buttonDragged, 400, -300)))
            rig.scroller.step(100)
            #expect(rig.strip.contentView.bounds.minX == 1600)
            #expect(rig.list.contentView.bounds.maxY == 3000)
            // Let go after a move: it stops, and the mark is gone.
            #expect(rig.scroller.handle(input(.buttonUp, 400, -300)))
            #expect(!rig.scroller.isOn)
            #expect(rig.scroller.marker.superview == nil)
            rig.scroller.step(1)
            #expect(rig.strip.contentView.bounds.minX == 1600)
        }

        /// A press and release without a move leaves it on with no button held: the pointer's moves steer
        /// it; a click ends it and is not a click on what is under it, and so does another press of the
        /// wheel; a key or a turn of the wheel ends it and goes on to the window.
        @Test func pressedAndLetGoInPlaceItStaysOnUntilAClickAKeyOrTheWheel() throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            #expect(rig.scroller.handle(input(.buttonDown, 100, 150)))
            #expect(rig.scroller.handle(input(.buttonUp, 100, 150)))
            #expect(rig.scroller.isOn)
            #expect(rig.window.acceptsMouseMovedEvents)
            // The pointer's moves are not taken from the window.
            #expect(!rig.scroller.handle(input(.pointerMoved, 100, 50)))
            rig.scroller.step(0.5)
            #expect(rig.list.contentView.bounds.minY > 100)
            #expect(rig.strip.contentView.bounds.minX == 0)
            // A click ends it and is taken.
            #expect(rig.scroller.handle(input(.otherButtonDown, 100, 50)))
            #expect(!rig.scroller.isOn)
            // On again, and off with the wheel's button.
            #expect(rig.scroller.handle(input(.buttonDown, 100, 150)))
            #expect(rig.scroller.handle(input(.buttonUp, 100, 150)))
            #expect(rig.scroller.handle(input(.buttonDown, 100, 150)))
            #expect(!rig.scroller.isOn)
            // A key and a turn of the wheel end it and are the window's.
            for kind in [WheelButtonScroller.Input.Kind.key, .wheel] {
                #expect(rig.scroller.handle(input(.buttonDown, 100, 150)))
                #expect(rig.scroller.handle(input(.buttonUp, 100, 150)))
                #expect(!rig.scroller.handle(input(kind, 100, 150)))
                #expect(!rig.scroller.isOn)
            }
            // With nothing going, clicks, keys and moves are nobody's business here.
            #expect(!rig.scroller.handle(input(.otherButtonDown, 100, 150)))
            #expect(!rig.scroller.handle(input(.buttonUp, 100, 150)))
            #expect(!rig.scroller.handle(input(.pointerMoved, 100, 150)))
        }

        /// Over something that cannot scroll the press is left to the window; beside the list, only the
        /// strip scrolls; and the window hands its events to whoever looks at them first.
        @Test func onlyWhatCanScrollIsScrolled() throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            // Right of the list, over the strip alone: sideways only.
            #expect(rig.scroller.handle(input(.buttonDown, 350, 150)))
            #expect(rig.scroller.handle(input(.buttonDragged, 390, 60)))
            rig.scroller.step(0.5)
            #expect(rig.strip.contentView.bounds.minX > 0)
            #expect(rig.list.contentView.bounds.minY == 0)
            rig.scroller.stop()
            // A window whose content does not scroll: not taken.
            let plain = ExplorerWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
            plain.isReleasedWhenClosed = false
            try HiddenWindows.show(plain, .offDisplay, size: NSSize(width: 300, height: 200))
            let other = WheelButtonScroller(window: plain)
            #expect(!other.handle(input(.buttonDown, 100, 100)))
            #expect(!other.isOn)
            // The window asks its looker first, for every event.
            var seen = 0
            plain.pointerCommand = { _ in seen += 1; return true }
            let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 10, y: 10), modifierFlags: [], timestamp: 0,
                                                        windowNumber: plain.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            plain.sendEvent(event)
            #expect(seen == 1)
        }
    }
}
