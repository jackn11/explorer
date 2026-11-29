import AppKit

extension NSView {
    /// The part of `rect` (in this view's coordinates) that is not in the strip along the window's edges from
    /// which macOS resizes the window.
    ///
    /// That strip belongs to the window: a press in it resizes the window whatever view lies under it, and
    /// the pointer shows the resize arrows there. A cursor rect that reaches into it wins over those arrows,
    /// so a view at a window's edge with a pointer of its own (the divider on the last column, a column
    /// border in a list's header) hid them along that edge. Such a view sets its pointer only over what
    /// this returns.
    ///
    /// How wide the strip is is asked of the window, not assumed: a point in it is one where the window's
    /// frame view takes the press itself. The rect is cut back from each side for as long as the point at
    /// the middle of that side is such a point.
    func clearOfTheWindowsEdges(_ rect: NSRect) -> NSRect {
        guard let frameView = window?.contentView?.superview else { return rect }
        // (What lies outside the window, scrolled out of sight, is left as it is: no point there is the frame's.)
        var clear = convert(rect, to: nil)
        // (The frame view is the window's topmost view, so its points are the window's.)
        func taken(_ point: NSPoint) -> Bool { frameView.hitTest(point) === frameView }
        let step: CGFloat = 0.5
        while clear.width >= step, taken(NSPoint(x: clear.maxX - step / 2, y: clear.midY)) { clear.size.width -= step }
        while clear.width >= step, taken(NSPoint(x: clear.minX + step / 2, y: clear.midY)) { clear.origin.x += step; clear.size.width -= step }
        while clear.height >= step, taken(NSPoint(x: clear.midX, y: clear.maxY - step / 2)) { clear.size.height -= step }
        while clear.height >= step, taken(NSPoint(x: clear.midX, y: clear.minY + step / 2)) { clear.origin.y += step; clear.size.height -= step }
        guard clear.width >= step, clear.height >= step else { return .zero }
        return convert(clear, from: nil)
    }
}
