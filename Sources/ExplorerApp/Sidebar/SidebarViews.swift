import AppKit

/// The sidebar's outline view. It never takes the keyboard (a click in Finder's sidebar leaves the keyboard
/// with the files), and it reports each click on a row with the modifier keys that were held.
final class SidebarOutlineView: DropFollowingOutlineView {
    /// Places spring open under a drag that rests on them (`RestingDragSpring` in `SpringLoading.swift`: the
    /// outline view keeps the system's spring-loading from rows that do not expand).
    let restingDrag = RestingDragSpring()
    /// Called for a click on a row: the row, and the modifier keys held when the mouse went down.
    var onRowClick: ((Int, NSEvent.ModifierFlags) -> Void)?

    /// Called at every whole reload; tests count them (changes are applied row by row, not by reloading).
    var onReload: (() -> Void)?

    /// Called when a drag leaves the sidebar, is dropped or ends.
    var onDragLeft: (() -> Void)?

    /// Called when a drag that had been over the sidebar is over: true when it was dropped on the sidebar,
    /// false when it was dropped somewhere else or cancelled.
    var onDragEnded: ((Bool) -> Void)?
    /// Whether the drag being ended was dropped here.
    private var tookDrop = false

    /// Called at every move of a drag over the sidebar, with what a drop there would do. The system's list has
    /// settled on a place by then: for one position of the pointer it tries several (a gap between rows, then
    /// the row itself) and asks about each in turn.
    var onDragHeld: ((NSDragOperation, any NSDraggingInfo) -> Void)?

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let operation = super.draggingEntered(sender)
        onDragHeld?(operation, sender)
        restingDrag.entered(sender, in: self)
        return operation
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let operation = super.draggingUpdated(sender)
        onDragHeld?(operation, sender)
        restingDrag.moved(sender)
        return operation
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        restingDrag.left()
        onDragLeft?()
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let done = super.performDragOperation(sender)
        if done { tookDrop = true }
        return done
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        super.concludeDragOperation(sender)
        restingDrag.left()
        onDragLeft?()
        dragIsOver()
    }

    /// The drag ended, here or somewhere else. The system's list has no method of its own for this (it is one of
    /// a drag destination's optional calls, which a subclass can pass on all the same): passed on, it raised an
    /// exception in the middle of the system's own end of the drag, and that step was never finished. The
    /// system then took a drag to be in progress for as long as Explorer stayed open, and no window showed the
    /// resize arrows at its edges. So it is passed on only where there is something to pass it on to.
    override func draggingEnded(_ sender: any NSDraggingInfo) {
        if Self.systemListEndsDrags { super.draggingEnded(sender) }
        restingDrag.left()
        onDragLeft?()
        dragIsOver()
    }

    /// Says once that the drag is over, and whether it was dropped here. (After a drop the system says both
    /// that the drop is concluded and that the drag has ended.)
    private func dragIsOver() {
        let dropped = tookDrop
        tookDrop = false
        onDragEnded?(dropped)
    }

    /// Whether the system's list answers the end of a drag itself (on macOS 26 and 27 it does not).
    static let systemListEndsDrags = NSOutlineView.instancesRespond(to: #selector(NSDraggingDestination.draggingEnded(_:)))

    private var clickModifiers: NSEvent.ModifierFlags = []
    /// Whether AppKit sent the action for the press being handled.
    private var didReportClick = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        target = self
        action = #selector(rowAction(_:))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { false }

    /// Builds the menu for a right-click (or Control-click) on a row; nil for a row that has none.
    var menuForRow: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        return row >= 0 ? ContextMenus.shown(menuForRow?(row)) : nil
    }

    override func reloadData() {
        onReload?()
        super.reloadData()
    }

    /// AppKit's action for a click: it has followed the press to its release on a row.
    @objc private func rowAction(_ sender: Any?) {
        didReportClick = true
        let row = clickedRow
        if row >= 0 {
            onRowClick?(row, clickModifiers)
        }
    }

    override func mouseDown(with event: NSEvent) {
        clickModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        didReportClick = false
        super.mouseDown(with: event)
        // AppKit follows the press to its release and sends the action. It does not when the app is not
        // the active one (seen in the tests, whose windows are never active: it returns at once and leaves
        // the release in the event queue). A click must not be lost then: when the release is still
        // waiting and it is on the row that was pressed, the click is reported from here.
        guard !didReportClick, let release = MouseRelease.take(after: event, in: window) else { return }
        let pressed = row(at: convert(event.locationInWindow, from: nil))
        guard pressed >= 0, pressed == row(at: convert(release.locationInWindow, from: nil)) else { return }
        onRowClick?(pressed, clickModifiers)
    }
}

/// The release of a mouse press that AppKit did not follow, still waiting in the event queue.
enum MouseRelease {
    /// The left-mouse-up that belongs to `press`, if it is the next mouse button event waiting. A press
    /// that AppKit followed has had its release taken out already; what waits then, if anything, starts
    /// with the next press and is left alone.
    private static func waiting(after press: NSEvent, in window: NSWindow?) -> NSEvent? {
        guard let window,
              let next = window.nextEvent(matching: [.leftMouseDown, .leftMouseUp], until: .distantPast,
                                          inMode: .eventTracking, dequeue: false),
              next.type == .leftMouseUp, next.windowNumber == press.windowNumber,
              next.timestamp >= press.timestamp else { return nil }
        return next
    }

    /// Whether the release of `press` is waiting.
    static func isWaiting(after press: NSEvent, in window: NSWindow?) -> Bool {
        waiting(after: press, in: window) != nil
    }

    /// Takes the release of `press` out of the queue, if it is waiting.
    static func take(after press: NSEvent, in window: NSWindow?) -> NSEvent? {
        guard waiting(after: press, in: window) != nil else { return nil }
        return window?.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .eventTracking, dequeue: true)
    }
}

/// The eject button of a volume's row. It remembers the modifier keys of the click that pressed it
/// (Option and Control decide what Eject means on a disk with several volumes).
final class SidebarEjectButton: NSButton {
    /// The modifier keys held when the mouse went down on the button.
    private(set) var clickModifiers: NSEvent.ModifierFlags = []
    private var didSendAction = false

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        didSendAction = true
        return super.sendAction(action, to: target)
    }

    override func mouseDown(with event: NSEvent) {
        clickModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        didSendAction = false
        super.mouseDown(with: event)
        // As in the outline view: when AppKit did not follow the press and its release is waiting, the
        // button's own cell follows it (and sends the action if the release is on the button).
        guard !didSendAction, MouseRelease.isWaiting(after: event, in: window) else { return }
        _ = cell?.trackMouse(with: event, in: bounds, of: self, untilMouseUp: true)
    }
}

/// A row of the sidebar. Its one addition to the system's row: the flash of a folder's row before it springs open.
///
/// The system shows a row that is the place of a drop like a selected row: a rounded view whose colour layer holds
/// the selection colour. An outline view flashes a row it springs open by turning that colour, while the window is
/// the key one, into its "pressed" variant and back (lighter in the dark appearance, darker in the light one), but
/// only for rows it is asked about through a call that is not public. Here the same colour layer gets the same
/// colour: in pictures of both, the system's flash and this one are alike to the last pixel, in both appearances.
/// In a window that is not the key one the system flashes the grey mark through settings that are not public;
/// there the row does not flash. All of this is macOS 27's: on macOS 26 the system does not flash a row before it
/// springs it open, its mark is another view, and the sidebar does not ask for the flash there
/// (`RestingDragSpring.systemFlashes`).
final class SidebarRowView: NSTableRowView {
    /// The colour layer that holds the flash, and the colours it had before and has during it.
    private var flashed: (layer: CALayer, before: CGColor, during: CGColor)?

    /// Whether the row shows the flash of a place about to spring open.
    var isSpringFlashing: Bool {
        get { flashed != nil }
        set {
            guard newValue != isSpringFlashing else { return }
            newValue ? startFlash() : endFlash()
        }
    }

    private func startFlash() {
        guard isTargetForDropOperation,
              let mark = subviews.lazy.compactMap({ $0 as? NSVisualEffectView }).first, mark.isEmphasized,
              let layer = mark.layer?.sublayers?.first(where: { $0.backgroundColor != nil }), let before = layer.backgroundColor else { return }
        var during: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            during = NSColor(cgColor: before)?.withSystemEffect(.pressed).usingColorSpace(.sRGB)?.cgColor
        }
        guard let during else { return }
        set(layer, during)
        flashed = (layer, before, during)
    }

    private func endFlash() {
        guard let flashed else { return }
        self.flashed = nil
        // Only the flash's own colour is put back: one the system set meanwhile stays.
        if flashed.layer.backgroundColor == flashed.during { set(flashed.layer, flashed.before) }
    }

    private func set(_ layer: CALayer, _ color: CGColor) {
        // At once, as the system changes it: no fade.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.backgroundColor = color
        CATransaction.commit()
    }
}

/// A row of the sidebar: a template icon, the title, and for a volume that can be ejected an eject button
/// at the right.
///
/// The icon and the title are the cell view's standard `imageView` and `textField`, so AppKit sizes them for
/// the system's sidebar icon size; the button is placed here.
final class SidebarCellView: NSTableCellView {
    let iconView = DisplayImageView()
    let titleField = SidebarTitleField(labelWithString: "")
    let ejectButton = SidebarEjectButton()

    /// Whether the row is drawn dimmed: a favourite that cannot be reached now.
    private(set) var isDimmed = false

    private static let buttonSide: CGFloat = 18
    private static let buttonGap: CGFloat = 4

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: NSRect(x: 0, y: 0, width: 180, height: 28))
        self.identifier = identifier

        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)
        imageView = iconView

        titleField.lineBreakMode = .byTruncatingTail
        titleField.cell?.truncatesLastVisibleLine = true
        addSubview(titleField)
        textField = titleField

        ejectButton.isBordered = false
        ejectButton.bezelStyle = .accessoryBarAction
        ejectButton.image = NSImage(systemSymbolName: "eject.fill", accessibilityDescription: "Eject")
        ejectButton.imagePosition = .imageOnly
        ejectButton.imageScaling = .scaleProportionallyDown
        ejectButton.contentTintColor = .secondaryLabelColor
        ejectButton.toolTip = "Eject"
        ejectButton.setAccessibilityLabel("Eject")
        ejectButton.isHidden = true
        addSubview(ejectButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Fills the row.
    func show(title: String, image: NSImage?, isDimmed: Bool, canEject: Bool) {
        titleField.stringValue = title
        iconView.image = image
        self.isDimmed = isDimmed
        titleField.textColor = isDimmed ? .tertiaryLabelColor : .labelColor
        iconView.alphaValue = isDimmed ? 0.45 : 1
        ejectButton.isHidden = !canEject
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard !ejectButton.isHidden else {
            titleField.trailingLimit = nil
            return
        }
        let side = Self.buttonSide
        ejectButton.frame = NSRect(x: bounds.maxX - side - 2, y: ((bounds.height - side) / 2).rounded(), width: side, height: side)
        // The title ends before the button.
        titleField.trailingLimit = ejectButton.frame.minX - Self.buttonGap
    }
}

/// The title of a sidebar row. AppKit places it (it is the cell view's `textField`), and not always while
/// the row lays itself out: macOS 26 sets its frame again afterwards, which undid a width shortened in
/// `layout`. So the title itself keeps to a limit on its right, whenever and by whomever its frame is set,
/// and remembers the width it was asked to have, to take it again when the limit goes.
final class SidebarTitleField: NSTextField {
    /// Where the title ends at the latest, in its superview's coordinates: the left edge of the row's
    /// eject button, less a gap. Nil: no limit.
    var trailingLimit: CGFloat? {
        didSet {
            guard trailingLimit != oldValue else { return }
            super.setFrameSize(limited(NSSize(width: askedWidth ?? frame.width, height: frame.height)))
        }
    }
    /// The width the title was last asked to have, before the limit.
    private var askedWidth: CGFloat?

    override func setFrameSize(_ newSize: NSSize) {
        askedWidth = newSize.width
        super.setFrameSize(limited(newSize))
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        // The limit counts from where the title now starts.
        guard let askedWidth else { return }
        let size = limited(NSSize(width: askedWidth, height: frame.height))
        if size.width != frame.width { super.setFrameSize(size) }
    }

    private func limited(_ size: NSSize) -> NSSize {
        guard let trailingLimit else { return size }
        return NSSize(width: max(0, min(size.width, trailingLimit - frame.minX)), height: size.height)
    }
}

/// A heading of the sidebar ("Favorites"). The outline view styles the text of a group row itself.
final class SidebarHeadingCellView: NSTableCellView {
    let titleField = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: NSRect(x: 0, y: 0, width: 180, height: 24))
        self.identifier = identifier
        titleField.lineBreakMode = .byTruncatingTail
        addSubview(titleField)
        textField = titleField
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The frame this view last gave the title, to tell AppKit's placing from its own.
    private var placedFrame: NSRect?

    /// The outline view places a heading's title itself; Finder's stands 2 points lower in its row.
    override func layout() {
        super.layout()
        var frame = titleField.frame
        guard frame != placedFrame, !frame.isEmpty else { return }
        frame.origin.y -= 2
        titleField.frame = frame
        placedFrame = frame
    }
}
