import AppKit

/// A drag of files, as a file view's drop methods are handed one: what it carries is on a pasteboard of
/// its own (never the clipboard), and nothing is on any screen.
final class FakeDraggingInfo: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingSequenceNumber: Int
    var draggingSourceOperationMask: NSDragOperation

    init(files: [URL], sequence: Int, allows mask: NSDragOperation = [.copy, .move, .generic, .link]) {
        draggingPasteboard = NSPasteboard.withUniqueName()
        draggingPasteboard.clearContents()
        draggingPasteboard.writeObjects(files.map { $0 as NSURL })
        draggingSequenceNumber = sequence
        draggingSourceOperationMask = mask
    }

    isolated deinit { draggingPasteboard.releaseGlobally() }

    /// The window the drag is held over (none, unless a test says so).
    var destinationWindow: NSWindow?
    var draggingDestinationWindow: NSWindow? { destinationWindow }
    /// Where the pointer is, in the window's coordinates.
    var draggingLocation: NSPoint = .zero
    /// How often the wait for a folder to spring open was started over.
    private(set) var springLoadingResets = 0
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    /// What the drag began in, when it began in this app (none: it comes from another app).
    var source: Any?
    var draggingSource: Any? { source }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    // (NSObject has a method of this name already, from the old way of dragging: this replaces it.)
    nonisolated override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    /// What the system says about the highlight of the place the drag would spring open.
    var springLoadingHighlight: NSSpringLoadingHighlight = .none
    func resetSpringLoading() { springLoadingResets += 1 }
}
