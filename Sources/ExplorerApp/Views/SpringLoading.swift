import AppKit
import ExplorerSystem

/// Spring-loaded folders: a drag that rests on a folder, or is pressed harder on it, opens the folder, so
/// that files can be dragged into folders inside folders, as in Finder.
///
/// The system does the waiting, the pressing and the blinking (`NSSpringLoadingDestination`, with the
/// user's own spring-loading setting and speed). A view of rows only has to say whether a folder is under
/// the pointer and to open it: it keeps one of these, tells it what is under a point (`target`) and how to
/// open that (`open`), and passes the protocol's calls on.
final class SpringLoader {
    /// The folder under a point of the view, as anything that tells one folder from another (a row, a
    /// path); nil when there is none there.
    var target: ((NSPoint) -> AnyHashable?)?
    /// Opens the folder `target` named.
    var open: ((AnyHashable) -> Void)?
    /// Told the folder the system flashes at this moment, before it springs it open, and nil when the flash is
    /// off again or over: for a view that draws the folder's highlight itself (the icon view).
    var flashed: ((AnyHashable?) -> Void)?
    /// The folder the drag is over now.
    private(set) var current: AnyHashable?
    /// Where the pointer was in the window when the drag was last looked at.
    private var pointer: NSPoint?
    private var isFlashing = false

    /// The drag came in or moved: whether what is under it can be sprung open.
    ///
    /// The wait starts over when the pointer is moved to another folder, or off one. A list that scrolls by
    /// itself under a pointer held still (near its top or its foot) brings other folders under the pointer
    /// without starting the wait over, as in Finder: the folder under the pointer when the wait is over opens.
    /// (Started over at every new row, the wait never ended while the list scrolled.)
    func updated(_ info: any NSDraggingInfo, in view: NSView) -> NSSpringLoadingOptions {
        let location = info.draggingLocation
        let moved = pointer.map { abs($0.x - location.x) > 0.5 || abs($0.y - location.y) > 0.5 } ?? true
        pointer = location
        let folder = target?(view.convert(location, from: nil))
        if folder != current {
            current = folder
            if moved { info.resetSpringLoading() }
        }
        return folder == nil ? [] : .enabled
    }

    /// The system changed the highlight of the place under the drag. Before it springs a place open it
    /// flashes it: the highlight is "emphasized" for a moment, back to the standard one, and so once more (on
    /// macOS 26.7.3 a tenth of a second each, the folder opening less than a tenth after the last).
    func highlightChanged(_ info: any NSDraggingInfo) {
        flash(info.springLoadingHighlight == .emphasized)
    }

    private func flash(_ on: Bool) {
        guard on != isFlashing else { return }
        isFlashing = on
        flashed?(on ? current : nil)
    }

    /// The wait is over (or the press was hard enough): the folder under the pointer now opens.
    func activated(_ isActive: Bool, _ info: any NSDraggingInfo, in view: NSView) {
        flash(false)
        guard isActive else { return }
        if let target { current = target(view.convert(info.draggingLocation, from: nil)) }
        guard let current else { return }
        open?(current)
    }

    func ended() {
        flash(false)
        current = nil
        pointer = nil
    }
}

/// Spring-loading kept by the view itself, for an outline view whose rows do not expand (the sidebar).
///
/// An outline view takes the system's spring-loading for its own hover-to-expand: at every move of a drag it
/// turns the system's wait on over a row that expands, and off over every other row. Over a folder's row in the
/// sidebar, which does not expand, the system's wait therefore never starts, and `NSSpringLoadingDestination` is
/// never told it is over (with a real pointer, the column view's folders opened and the sidebar's did not).
/// Finder's sidebar reaches the outline view's hover-to-expand through a delegate call that is not public. So
/// the wait is kept here, with the system's steps and times: the user's own setting and delay (System Settings >
/// Accessibility > Pointer Control) from the moment the pointer is held still; then the system's four steps a tenth
/// of a second apart, in which it flashes a place before springing it open (an outline view's row does not show
/// them); then, where the system does that (`systemFlashes`), the row flashes twice, on, off and on a tenth of a
/// second each, as an outline view flashes a row it springs open; then the folder opens. A list that scrolls by
/// itself under a pointer held still (at its top or its foot) does not start the wait over: the folder under the
/// pointer when the wait is over opens, as in Finder. The folder opens once for each rest; moving the pointer
/// starts a new one.
@MainActor final class RestingDragSpring {
    /// The folder under a point of the view, as anything that tells one folder from another (a row, a path);
    /// nil when there is none there.
    var target: ((NSPoint) -> AnyHashable?)?
    /// Opens the folder `target` named.
    var open: ((AnyHashable) -> Void)?
    /// Shows (true) or takes away (false) the flash on a folder's row before it opens.
    var flash: ((AnyHashable, Bool) -> Void)?
    /// Whether folders spring open and after how long a rest, read when a drag comes in; nil: on, with the
    /// system's default delay.
    var settings: () -> SpringLoading? = { nil }
    /// The clock (tests set their own).
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// The system's step while it flashes a place it is about to spring open: a tenth of a second.
    var flashStep: TimeInterval = 0.1
    /// The system's steps after the delay before it springs a place open.
    static let stepsBeforeOpening = 4
    /// Whether the system flashes a row before it springs it open. From macOS 27 it does. On macOS 26 it does
    /// not: the folder opens when the steps are over, the row's mark the same from the first frame to the last
    /// (Finder's sidebar on 26.7.3 in screen recordings: the folder opens 0.95 to 0.97 s after the pointer stops
    /// with the delay at half a second; the sidebar here, waiting three tenths more for a flash that never
    /// showed, opened it 1.22 to 1.23 s after).
    nonisolated static let systemFlashes: Bool = {
        if #available(macOS 27.0, *) { return true }
        return false
    }()
    /// Whether the row flashes before its folder opens: as the system does (tests set it either way).
    var flashes = RestingDragSpring.systemFlashes

    /// How far the pointer may wander, in points, and still be resting.
    static let stillness: CGFloat = 2

    private weak var view: NSView?
    private var isEnabled = true
    private var delay = SpringLoading.defaultDelay
    /// Where the pointer came to rest, in the window's coordinates; nil while no drag is over the view.
    private var restingAt: NSPoint?
    private var restingSince: TimeInterval = 0
    /// Whether this rest has opened its folder (or is flashing its row to).
    private var isDone = false
    /// The folder whose row is flashing now, whose flash is taken away if the rest ends first.
    private var flashing: AnyHashable?
    /// Counts rests: a wait that belongs to an earlier rest does nothing.
    private var rest = 0

    /// A drag came in over the view.
    func entered(_ info: any NSDraggingInfo, in view: NSView) {
        let found = settings()
        isEnabled = found?.isEnabled ?? true
        delay = found?.delay ?? SpringLoading.defaultDelay
        self.view = view
        restingAt = nil
        moved(info)
    }

    /// The drag moved, or the system asks again while it is held still (it does, over and over).
    func moved(_ info: any NSDraggingInfo) {
        let location = info.draggingLocation
        if let restingAt, abs(restingAt.x - location.x) <= Self.stillness, abs(restingAt.y - location.y) <= Self.stillness {
            check()
            return
        }
        // The pointer moved: a new rest begins, and the wait starts over.
        stopFlashing()
        restingAt = location
        restingSince = now()
        isDone = false
        rest += 1
        let this = rest
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.rest == this else { return }
                self.check()
            }
        }
    }

    /// The drag left the view, was dropped or ended.
    func left() {
        stopFlashing()
        restingAt = nil
        rest += 1
    }

    /// How long a rest lasts before the row starts to flash, or the folder opens where there is no flash: the
    /// delay, then the system's steps.
    private var wait: TimeInterval { delay + flashStep * Double(Self.stepsBeforeOpening) }

    /// When the wait is over and a folder is under the pointer, its row flashes, where the system flashes, and
    /// it opens. (Over a row that is no folder the rest goes on: a folder the list brings under the pointer opens
    /// when it comes.)
    func check() {
        guard isEnabled, !isDone, let view, let restingAt, now() - restingSince >= wait,
              let folder = target?(view.convert(restingAt, from: nil)) else { return }
        isDone = true
        guard flashes else {
            open?(folder)
            return
        }
        flashing = folder
        flashSteps([true, false, true, false][...], of: folder, rest: rest)
    }

    /// On, off, on, a step each; then the flash goes and the folder opens. Each step waits for the one before, as
    /// the system's own flash does, so that no two come closer than a step.
    private func flashSteps(_ steps: ArraySlice<Bool>, of folder: AnyHashable, rest this: Int) {
        guard let on = steps.first else { return }
        flash?(folder, on)
        if steps.count == 1 {
            flashing = nil
            open?(folder)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + flashStep) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.rest == this else { return }
                self.flashSteps(steps.dropFirst(), of: folder, rest: this)
            }
        }
    }

    private func stopFlashing() {
        if let flashing { flash?(flashing, false) }
        flashing = nil
    }
}

extension FileTableView: NSSpringLoadingDestination {
    public func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    public func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    public func springLoadingExited(_ draggingInfo: any NSDraggingInfo) { spring.ended() }
    public func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) { spring.activated(activated, draggingInfo, in: self) }
    public func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {}
}

extension FileOutlineView: NSSpringLoadingDestination {
    public func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    public func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    public func springLoadingExited(_ draggingInfo: any NSDraggingInfo) { spring.ended() }
    public func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) { spring.activated(activated, draggingInfo, in: self) }
    public func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {}
}

extension FileCollectionView: NSSpringLoadingDestination {
    func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    func springLoadingExited(_ draggingInfo: any NSDraggingInfo) { spring.ended() }
    func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) { spring.activated(activated, draggingInfo, in: self) }
    func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) { spring.highlightChanged(draggingInfo) }
}

