import AppKit

/// Dragging files out of the app: what every view that files are dragged from has in common.
enum FileDrags {
    /// What another app may do with files dragged out of this one: what it may do with files dragged out of
    /// Finder (copy, link, generic, move and delete; Finder's windows allow exactly these).
    ///
    /// The app the files are dropped on picks one operation, and whether the drop then goes through is that
    /// app's to say. A browser built on Chromium refuses a drop on a page that asks for an operation the
    /// source does not allow: files dragged out of a view that allowed copying and linking alone could not be
    /// dropped on a page that asks to move them, where the same files dragged out of Finder could.
    static let allowedOutsideTheApp: NSDragOperation = [.copy, .link, .generic, .move, .delete]

    /// The same for the folder a window shows and the folders of its path (the icon in the address bar, the
    /// steps of the path bar), without "delete": nothing is done when one of these is dropped on the Trash
    /// in the Dock. The place a window stands in is not thrown away by a drag that strays onto the Dock.
    static let allowedOutsideTheAppForThePlaceShown: NSDragOperation = [.copy, .link, .generic, .move]

    /// The files a drag carried, when it ended on the Trash in the Dock; none for any other end.
    ///
    /// The Trash moves nothing itself. A drag that ends on it is reported to the drag's source as "delete"
    /// (whatever the source allows: seen on macOS 26.7), and moving the items to the Trash is then the
    /// source's part. A source that does not do it leaves a drop the Trash seemed to take and a file that
    /// stayed where it was.
    static func filesDroppedOnTrash(operation: NSDragOperation, pasteboard: NSPasteboard) -> [URL] {
        guard operation == .delete else { return [] }
        let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ?? []
        return objects.compactMap { $0 as? URL }
    }
}
