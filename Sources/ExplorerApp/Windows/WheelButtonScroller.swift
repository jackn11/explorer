import AppKit

/// Scrolling with the mouse wheel's button, as on Windows and in Firefox.
///
/// The wheel is pressed over something that scrolls, and the pointer moved away from that place: what is
/// under the place scrolls that way, up and down and sideways, faster the further away the pointer is. With
/// the wheel held while the pointer moves, letting go stops it. A press and release without a move leaves
/// it on with no button held, until the next click, key or turn of the wheel.
///
/// Each direction goes to the nearest view around the place that can still move that way: in column view
/// a column scrolls up and down and the strip of columns sideways, and a view at its end leaves the
/// direction to the one around it, as a turn of the wheel does.
final class WheelButtonScroller {
    /// What the scroller is told of an event: its kind, where the pointer is in the window, and for a button
    /// which one (the wheel's is 2).
    struct Input {
        enum Kind {
            case buttonDown, buttonUp, buttonDragged, pointerMoved, otherButtonDown, key, wheel
        }
        var kind: Kind
        var location: NSPoint
    }

    /// The pointer has to be this far from the place the wheel was pressed at before anything moves, in
    /// each direction on its own.
    static let stillZone: CGFloat = 8
    static let fastest: CGFloat = 9000

    /// How fast the view scrolls, in points a second, with the pointer `distance` points from the place the
    /// wheel was pressed at (in one direction): nothing inside the still zone, slow just outside it for
    /// reading along, fast far out.
    static func speed(at distance: CGFloat) -> CGFloat {
        let beyond = abs(distance) - stillZone
        guard beyond > 0 else { return 0 }
        return min(beyond * 6 + beyond * beyond * 0.07, fastest)
    }

    private weak var window: NSWindow?
    private var origin = NSPoint.zero
    private var pointer = NSPoint.zero
    /// The scroll views around the place, the innermost first.
    private var chain: [Weak] = []
    private struct Weak {
        weak var view: NSScrollView?
    }
    /// True once the pointer has left the still zone with the wheel held: letting go then stops.
    private var movedWhileHeld = false
    private var isHeld = false
    private var timer: Timer?
    private var lastStep: TimeInterval = 0
    private var acceptedMovesBefore = false
    /// What is left over of a step, under a point: carried to the next step so that slow scrolling moves.
    private var carried = NSPoint.zero
    let marker = WheelScrollMarker()

    /// True while the wheel's button scrolls something.
    private(set) var isOn = false
    /// The clock (tests set their own).
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    init(window: NSWindow) {
        self.window = window
    }

    /// The kind of thing an event is to the scroller; nil for events it has no part in.
    static func input(for event: NSEvent) -> Input? {
        let kind: Input.Kind
        switch event.type {
        case .otherMouseDown: kind = event.buttonNumber == 2 ? .buttonDown : .otherButtonDown
        case .otherMouseUp:
            guard event.buttonNumber == 2 else { return nil }
            kind = .buttonUp
        case .otherMouseDragged:
            guard event.buttonNumber == 2 else { return nil }
            kind = .buttonDragged
        case .mouseMoved: kind = .pointerMoved
        case .leftMouseDown, .rightMouseDown: kind = .otherButtonDown
        case .keyDown: kind = .key
        case .scrollWheel: kind = .wheel
        default: return nil
        }
        return Input(kind: kind, location: event.locationInWindow)
    }

    /// Looks at an event of the window before the window's views do, and says whether it took it.
    func handle(_ event: NSEvent) -> Bool {
        guard let input = Self.input(for: event) else { return false }
        return handle(input)
    }

    func handle(_ input: Input) -> Bool {
        switch input.kind {
        case .buttonDown:
            if isOn {
                // Left on without a button: the next press of the wheel switches it off.
                stop()
                return true
            }
            return start(at: input.location)
        case .buttonDragged:
            guard isOn else { return false }
            pointer = input.location
            if isHeld, abs(pointer.x - origin.x) > Self.stillZone || abs(pointer.y - origin.y) > Self.stillZone { movedWhileHeld = true }
            return true
        case .buttonUp:
            guard isOn else { return false }
            isHeld = false
            if movedWhileHeld { stop() }
            return true
        case .pointerMoved:
            guard isOn, !isHeld else { return false }
            pointer = input.location
            return false
        case .otherButtonDown:
            guard isOn else { return false }
            // The click that ends it is not also a click on what is under it.
            stop()
            return true
        case .key, .wheel:
            if isOn { stop() }
            return false
        }
    }

    /// Begins at a place in the window. False when nothing under it can scroll.
    private func start(at location: NSPoint) -> Bool {
        guard let window, let content = window.contentView, let hit = content.hitTest(content.convert(location, from: nil)) else { return false }
        let around = Self.scrollViews(around: hit)
        let found = (vertical: around.contains { Self.room($0).vertical }, horizontal: around.contains { Self.room($0).horizontal })
        guard found.vertical || found.horizontal else { return false }
        chain = around.map { Weak(view: $0) }
        origin = location
        pointer = location
        movedWhileHeld = false
        isHeld = true
        isOn = true
        carried = .zero
        lastStep = now()
        acceptedMovesBefore = window.acceptsMouseMovedEvents
        window.acceptsMouseMovedEvents = true
        marker.show(at: content.convert(location, from: nil), in: content, vertical: found.vertical, horizontal: found.horizontal)
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        return true
    }

    func stop() {
        guard isOn else { return }
        isOn = false
        isHeld = false
        timer?.invalidate()
        timer = nil
        marker.hide()
        window?.acceptsMouseMovedEvents = acceptedMovesBefore
        chain = []
    }

    private func tick() {
        let time = now()
        step(time - lastStep)
        lastStep = time
    }

    /// Scrolls as far as `seconds` at the pointer's distance make it.
    func step(_ seconds: TimeInterval) {
        guard isOn, seconds > 0 else { return }
        let dx = pointer.x - origin.x
        // (The window's y grows upwards: a pointer under the place scrolls down.)
        let down = origin.y - pointer.y
        let right = (dx < 0 ? -1 : 1) * Self.speed(at: dx) * CGFloat(seconds) + carried.x
        let lower = (down < 0 ? -1 : 1) * Self.speed(at: down) * CGFloat(seconds) + carried.y
        let wholeRight = right.rounded(.towardZero), wholeLower = lower.rounded(.towardZero)
        carried = NSPoint(x: right - wholeRight, y: lower - wholeLower)
        // Each direction: the innermost view that can still move that way.
        if wholeRight != 0 {
            for each in chain { if let view = each.view, Self.scroll(view, right: wholeRight, down: 0) { break } }
        }
        if wholeLower != 0 {
            for each in chain { if let view = each.view, Self.scroll(view, right: 0, down: wholeLower) { break } }
        }
    }

    /// Moves what a scroll view shows, never past its ends. False when it did not move (it is at its end
    /// that way, or has nothing to scroll).
    @discardableResult
    static func scroll(_ scrollView: NSScrollView, right: CGFloat, down: CGFloat) -> Bool {
        let clip = scrollView.contentView
        var bounds = clip.bounds
        bounds.origin.x += right
        bounds.origin.y += (scrollView.documentView?.isFlipped ?? clip.isFlipped) ? down : -down
        let allowed = clip.constrainBoundsRect(bounds)
        guard abs(allowed.origin.x - clip.bounds.origin.x) >= 0.5 || abs(allowed.origin.y - clip.bounds.origin.y) >= 0.5 else { return false }
        clip.scroll(to: allowed.origin)
        scrollView.reflectScrolledClipView(clip)
        return true
    }

    /// The scroll views a view is in, the innermost first.
    static func scrollViews(around view: NSView) -> [NSScrollView] {
        var found: [NSScrollView] = []
        var current: NSView? = view
        while let each = current {
            if let scrollView = each as? NSScrollView, scrollView.documentView != nil { found.append(scrollView) }
            current = each.superview
        }
        return found
    }

    /// Whether a scroll view's content is higher, and wider, than the room it has.
    static func room(_ scrollView: NSScrollView) -> (vertical: Bool, horizontal: Bool) {
        guard let document = scrollView.documentView else { return (false, false) }
        let clip = scrollView.contentView.bounds
        let insets = scrollView.contentInsets
        return (document.frame.height > clip.height - insets.top - insets.bottom + 0.5,
                document.frame.width > clip.width - insets.left - insets.right + 0.5)
    }
}

/// The mark at the place the wheel was pressed at: a small round sign with arrows for the directions that
/// scroll, as Windows shows one. It takes no clicks.
final class WheelScrollMarker: NSView {
    static let side: CGFloat = 28
    private let sign = DisplayImageView()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        wantsLayer = true
        layer?.cornerRadius = Self.side / 2
        layer?.borderWidth = 1
        sign.frame = bounds.insetBy(dx: 5, dy: 5)
        sign.imageScaling = .scaleProportionallyUpOrDown
        addSubview(sign)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.9).cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
    }

    override var wantsUpdateLayer: Bool { true }

    func show(at point: NSPoint, in host: NSView, vertical: Bool, horizontal: Bool) {
        let name = vertical && horizontal ? "arrow.up.and.down.and.arrow.left.and.right" : vertical ? "arrow.up.and.down" : "arrow.left.and.right"
        sign.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        sign.contentTintColor = .secondaryLabelColor
        frame = NSRect(x: (point.x - Self.side / 2).rounded(), y: (point.y - Self.side / 2).rounded(), width: Self.side, height: Self.side)
        host.addSubview(self, positioned: .above, relativeTo: nil)
    }

    func hide() {
        removeFromSuperview()
    }
}
