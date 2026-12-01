import AppKit

/// The small icon at the left of the address bar: the stand-in for the folder shown, like the icon next to
/// a window's title (which this window does not draw, the address bar being where the title would be).
///
///  - Dragging it drags the folder (to another app, to the Dock, into a message).
///  - A Command-click or a right-click lists the enclosing folders, as a Command-click on a window's
///    title does.
///  - A plain click starts editing the path, like a click anywhere else in the bar.
final class ProxyIconView: DisplayImageView, NSDraggingSource {
    /// The folder the icon stands for; nil for a place that is not a folder (nothing to drag).
    var url: URL?
    /// A plain click.
    var onClick: (() -> Void)?
    /// Builds the menu of enclosing folders; nil when there is nothing to list.
    var menuProvider: (() -> NSMenu?)?

    /// How far the mouse has to move with the button down before it is a drag.
    static let dragThreshold: CGFloat = 3

    override func menu(for event: NSEvent) -> NSMenu? {
        ContextMenus.shown(menuProvider?())
    }

    /// A press on the icon is the icon's (a click, a drag of the folder), never a drag of the window: in a
    /// toolbar, a view that says otherwise is part of the area the window is moved by, and never hears of
    /// the press (see `AddressBarView.mouseDownCanMoveWindow`).
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            // AppKit's own route for a view's menu: it asks `menu(for:)` and shows what comes back, in
            // the right place, exactly as for a right-click.
            super.rightMouseDown(with: event)
            return
        }
        guard let window else { return }
        let start = event.locationInWindow
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp {
                onClick?()
                return
            }
            let now = next.locationInWindow
            if hypot(now.x - start.x, now.y - start.y) >= Self.dragThreshold {
                // A place that is not a folder has nothing to drag; the click is then just given up.
                if let item = draggingItem() { beginDraggingSession(with: [item], event: event, source: self) }
                return
            }
        }
    }

    /// What a drag of the icon carries: the folder's file URL, shown as the icon itself.
    func draggingItem() -> NSDraggingItem? {
        guard let url else { return nil }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        // AppKit refuses a dragging frame of no size (the icon before it has been laid out).
        let frame = bounds.isEmpty ? NSRect(x: 0, y: 0, width: 16, height: 16) : bounds
        item.setDraggingFrame(frame, contents: image)
        return item
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        FileDrags.allowedOutsideTheAppForThePlaceShown
    }
}
