import AppKit
import ExplorerCore

/// Where a window goes back to when a drag that sprang a place open in it ends without a drop there.
///
/// A drag that rests on a folder (a row of the sidebar, an icon in the file view) shows that folder in the
/// window, so that the files can be dropped in a folder inside it. Finder leaves the window there when the
/// drag ends in a drop in that window (in the folder's list, or on any row of the sidebar), and takes it back
/// to the place it showed before when the drag is cancelled or carried out of the window, in a step of its
/// own, so that Back leads to the folder that had sprung open. (Finder on macOS 26.7.3, tried with real drags:
/// dropped in the sprung folder's list, on its row and on another row, the window stayed; cancelled with
/// Escape, or carried out over the desktop, it went back, in the second case while the drag was still held.)
///
/// This keeps the place to go back to, from the first spring of a drag until that drag is over. A view the
/// drag has been over says when the drag is over (`ended`); a drop in the window is told by whoever takes it
/// (`dropped`). No view is told that a drag has left the window, so while a place is sprung the drag is
/// looked at a few times a second (`look`), and it is at such a look that the window goes back: never from
/// inside a view's own call about the drag. (A view hears that the drag is over from inside the system's end
/// of the drag, before the view the drag came from has been told. Shown another place right then, a collection
/// view that was the source of the drag kept wrong notes about it: at the next drag it no longer hid the icons
/// it hides.)
@MainActor final class SpringBack {
    /// Where the pointer is, on the screen.
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    /// Whether the mouse button a drag is held with is down.
    var buttonIsDown: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
    /// The window's frame on the screen; nil when there is no window.
    var windowFrame: () -> NSRect? = { nil }
    /// Takes the window back to a place.
    var goBack: (Location) -> Void = { _ in }
    /// The clock (tests set their own).
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    /// How often the drag is looked at while a place is sprung open.
    static let interval: TimeInterval = 0.05
    /// How long after the button was let go a drag that no view said was over is taken to be over.
    static let patience: TimeInterval = 0.5

    /// The place the window showed before the drag sprang another open; nil while nothing is sprung.
    private(set) var origin: Location?
    private var timer: Timer?
    private var buttonUpSince: TimeInterval?
    /// True once a view has said that the drag is over: the window goes back at the next look.
    private var isOver = false

    /// A drag is about to spring a place open in the window, which shows `location` now. A second spring of
    /// the same drag changes nothing: the window goes back to where it was before the first.
    func willSpring(from location: Location) {
        guard origin == nil else { return }
        origin = location
        buttonUpSince = nil
        isOver = false
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        // (In the common modes, so that it fires in whatever mode the run loop is while a drag is held.)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// The drag was dropped in this window: the window stays where it is.
    func dropped() {
        forget()
    }

    /// A view says that the drag is over. Unless it was dropped in this window (said before this, or right
    /// after), the window goes back at the next look.
    func ended() {
        guard origin != nil else { return }
        isOver = true
    }

    /// One look at the drag. Over, and not dropped here: the window goes back. Out of the window: it goes back
    /// at once, though the drag goes on. The button up for a while and no view has said the drag is over: it
    /// is over.
    func look() {
        guard let origin else { return }
        if !isOver {
            if let frame = windowFrame(), !frame.contains(pointer()) {
                // Out of the window.
            } else if buttonIsDown() {
                buttonUpSince = nil
                return
            } else {
                let time = now()
                guard let since = buttonUpSince else {
                    buttonUpSince = time
                    return
                }
                guard time - since >= Self.patience else { return }
            }
        }
        forget()
        goBack(origin)
    }

    private func forget() {
        origin = nil
        buttonUpSince = nil
        isOver = false
        timer?.invalidate()
        timer = nil
    }
}
