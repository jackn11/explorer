import AppKit

/// An outline view that looks again at where a drop would go once it has scrolled under a drag.
///
/// The system's outline view works out the place of a drop only when the pointer has moved in the window: it
/// compares the pointer's two positions (the system's table view compares the rows under them, and is right). A
/// drag held still near the top or the foot scrolls the list, and so does a turn of the wheel under a drag. Other
/// rows then lie under the pointer, and the outline view kept the row from before the scroll as the place of the
/// drop, still highlighted. Let go there, the files went into that row, which by then lay somewhere else or out
/// of sight, and not into what was under the pointer.
///
/// A scroll since the drag last moved is taken here as the drag coming in anew: the one call at which the system's
/// outline view looks at what is under the pointer whatever it knew before.
public class DropFollowingOutlineView: NSOutlineView {
    /// Where the list was scrolled to when the drag over it last moved; nil while no drag is over it.
    private var scrolledAtLastMove: NSPoint?

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        scrolledAtLastMove = visibleRect.origin
        return super.draggingEntered(sender)
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let scrolled = visibleRect.origin
        defer { scrolledAtLastMove = scrolled }
        guard let before = scrolledAtLastMove, before != scrolled else { return super.draggingUpdated(sender) }
        return super.draggingEntered(sender)
    }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        scrolledAtLastMove = nil
        super.draggingExited(sender)
    }

    /// Let go right after a scroll, before the list was told of the drag again: it looks once more first, and
    /// where nothing under the pointer takes the files, they are not dropped.
    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { scrolledAtLastMove = nil }
        if let before = scrolledAtLastMove, before != visibleRect.origin, super.draggingEntered(sender).isEmpty {
            super.draggingExited(sender)
            return false
        }
        return super.performDragOperation(sender)
    }
}
