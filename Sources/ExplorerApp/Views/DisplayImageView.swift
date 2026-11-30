import AppKit

/// An image view that only shows its picture: nothing can be dropped on it.
///
/// The system's image view signs up to be given dragged pictures and files, also when it takes none (it is not
/// editable), and a drag goes to the innermost view under the pointer that has signed up. A picture inside a
/// list or a page that takes files therefore took the drag away from it and refused it: in the icon view files
/// could not be dropped on a folder's picture (only on its name), a folder did not spring open under a drag
/// resting on its picture, and the same held for the icon of a row in a list, in the sidebar and on a page
/// that takes files. This one signs up for nothing, so a drag over it goes to whatever it lies in. Every
/// picture the app shows is one of these (`scripts/check-sources.sh`).
public class DisplayImageView: NSImageView {
    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        unregisterDraggedTypes()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }

    /// (The system's view signs itself up when it is made, and may again later; this one never is.)
    public override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}
}
