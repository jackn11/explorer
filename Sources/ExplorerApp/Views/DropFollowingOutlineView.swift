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
///
/// The same when rows have come or gone under a drag held still. A folder that springs open in place under the
/// drag gets its rows under its own, and the outline view then no longer had any place for the drop: the files
/// let go on the folder's row, where the pointer had been all along, were not dropped at all.
public class DropFollowingOutlineView: NSOutlineView {
    /// Where the list was scrolled to when the drag over it last moved; nil while no drag is over it.
    private var scrolledAtLastMove: NSPoint?
    /// How many rows the list had when the drag over it last moved.
    private var rowsAtLastMove = 0
    /// True when a folder was opened or closed in place under the drag since its last move (an empty folder's
    /// opening changes no row, and the place of the drop is forgotten all the same).
    private var openedOrClosedSinceLastMove = false

    /// Whether the rows under the pointer may be others than at the drag's last move.
    private var changedSinceLastMove: Bool {
        guard let before = scrolledAtLastMove else { return false }
        return before != visibleRect.origin || rowsAtLastMove != numberOfRows || openedOrClosedSinceLastMove
    }

    /// How often the list has looked anew at a drag that had not moved (tests read it: what the system's outline
    /// view forgets under a real drag, it keeps under a test's stand-in for one).
    public private(set) var freshLooks = 0

    private func noteMove() {
        scrolledAtLastMove = visibleRect.origin
        rowsAtLastMove = numberOfRows
        openedOrClosedSinceLastMove = false
    }

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        noteMove()
        return super.draggingEntered(sender)
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let changed = changedSinceLastMove
        defer { noteMove() }
        guard changed else { return super.draggingUpdated(sender) }
        freshLooks += 1
        return super.draggingEntered(sender)
    }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        scrolledAtLastMove = nil
        super.draggingExited(sender)
    }

    public override func expandItem(_ item: Any?, expandChildren: Bool) {
        if scrolledAtLastMove != nil { openedOrClosedSinceLastMove = true }
        super.expandItem(item, expandChildren: expandChildren)
    }

    public override func collapseItem(_ item: Any?, collapseChildren: Bool) {
        if scrolledAtLastMove != nil { openedOrClosedSinceLastMove = true }
        super.collapseItem(item, collapseChildren: collapseChildren)
    }

    /// Let go right after a scroll or a change of the rows, before the list was told of the drag again: it
    /// looks once more first, and where nothing under the pointer takes the files, they are not dropped.
    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { scrolledAtLastMove = nil }
        if changedSinceLastMove {
            freshLooks += 1
            if super.draggingEntered(sender).isEmpty {
                super.draggingExited(sender)
                return false
            }
        }
        return super.performDragOperation(sender)
    }
}
