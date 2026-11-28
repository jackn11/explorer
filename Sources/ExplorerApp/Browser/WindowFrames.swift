import CoreGraphics

/// Where a window that is put back from the last session goes.
nonisolated enum WindowFrames {
    /// How much of a window's top edge (where its toolbar is, and what it is dragged by) has to be on a
    /// screen for the window to count as reachable.
    static let reachableWidth: CGFloat = 100
    static let reachableHeight: CGFloat = 20

    /// The frame a restored window gets on the screens there are now (`screens`: the part of each that
    /// windows may use, the first one being the main screen).
    ///
    /// A frame whose top can be reached on one of the screens is kept exactly as it was saved. One that
    /// cannot (the display the window was on is no longer attached, or the displays are arranged another
    /// way now) is moved onto the screen it overlaps most, else the main screen, and made to fit there:
    /// a window never comes back where it cannot be seen. With no screens known, nothing is changed.
    static func onScreen(_ frame: CGRect, screens: [CGRect]) -> CGRect {
        guard let main = screens.first, frame.width > 0, frame.height > 0 else { return frame }
        let top = CGRect(x: frame.minX, y: frame.maxY - 30, width: frame.width, height: 30)
        let isReachable = screens.contains { screen in
            let part = screen.intersection(top)
            return !part.isNull && part.width >= min(reachableWidth, frame.width) && part.height >= reachableHeight
        }
        if isReachable { return frame }
        var best = main
        var bestArea: CGFloat = 0
        for screen in screens {
            let part = screen.intersection(frame)
            let area = part.isNull ? 0 : part.width * part.height
            if area > bestArea {
                best = screen
                bestArea = area
            }
        }
        var fitted = frame
        fitted.size.width = min(frame.width, best.width)
        fitted.size.height = min(frame.height, best.height)
        fitted.origin.x = min(max(frame.minX, best.minX), best.maxX - fitted.width)
        fitted.origin.y = min(max(frame.minY, best.minY), best.maxY - fitted.height)
        return fitted
    }
}
