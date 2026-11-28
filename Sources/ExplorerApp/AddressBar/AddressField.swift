import AppKit
import ExplorerCore

/// The address bar's text field.
///
/// Whichever way it gets the keyboard (a click anywhere in it, a shortcut, the Tab key), editing starts with
/// the whole path in the field and the insertion point after its last character, nothing selected. Once it is
/// being edited, clicks place the insertion point as in any text field.
final class AddressField: NSTextField {
    override class var cellClass: AnyClass? {
        get { AddressFieldCell.self }
        set {}
    }

    /// What the field shows right now: its text, or, while it is not being edited and the text is a path
    /// too long for it, the path with its first folders left out. (The field's value is always the whole
    /// path: that is what is copied, read out and edited.)
    var shownText: String {
        guard currentEditor() == nil, let cell = cell as? AddressFieldCell else { return stringValue }
        return cell.shortened(in: bounds) ?? stringValue
    }

    /// True while the bar stands in the strip along the window's foot. There it takes the keyboard only when
    /// it is asked to (a click, Go to Folder, a path typed in the file view): a window looking for a view to
    /// give the keyboard to, as one does when it comes up with nothing holding it, passes the field by. (In
    /// the toolbar a window never looked at it. In the strip it was the first text field the window found,
    /// and a window whose file view had not taken the keyboard came up with its path being edited: seen in
    /// hidden windows, 2026-11-27, where the key that copies the path typed into the path instead.)
    var staysOutOfTheKeyLoop = false
    override var canBecomeKeyView: Bool { !staysOutOfTheKeyLoop && super.canBecomeKeyView }

    /// Called just before the field starts editing: the place to put the full path into it.
    var willBeginEditing: (() -> Void)?
    /// Called once the field editor is in place.
    var didBeginEditing: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        willBeginEditing?()
        let became = super.becomeFirstResponder()
        if became {
            moveInsertionPointToEnd()
            didBeginEditing?()
        }
        return became
    }

    /// The keyboard focus loop (Tab) arrives here; AppKit's own version selects all the text.
    override func selectText(_ sender: Any?) {
        super.selectText(sender)
        moveInsertionPointToEnd()
    }

    override func mouseDown(with event: NSEvent) {
        if currentEditor() == nil {
            // Not being edited yet: start, with the insertion point at the end wherever the click landed.
            window?.makeFirstResponder(self)
        } else {
            super.mouseDown(with: event)
        }
    }

    func moveInsertionPointToEnd() {
        guard let editor = currentEditor() else { return }
        let end = NSRange(location: (editor.string as NSString).length, length: 0)
        editor.selectedRange = end
        editor.scrollRangeToVisible(end)
    }
}

/// The address field's cell: a path too long for the field is drawn with its first folders left out
/// ("…/Contents/Resources", see `Paths.shortened`) instead of being cut letter by letter. Only the drawing
/// differs: the field's value stays the whole path. While the field is being edited the field editor draws
/// the text and this does nothing.
///
/// AppKit copies cells bit for bit, so the cell keeps nothing of its own: what to draw is worked out from
/// the field's value and width each time.
final class AddressFieldCell: NSTextFieldCell {
    /// The room a text needs besides its own width: the cell keeps 2 points free at each side of it, and
    /// one more so that a text that only just fits is never cut by a rounding.
    static let sideRoom: CGFloat = 5

    /// The text as drawn in a cell of `bounds`: nil when the cell's own text is drawn as it is (it fits,
    /// or it is not a path, or not even its last name fits and AppKit cuts it).
    func shortened(in bounds: NSRect) -> String? {
        let text = stringValue
        let room = titleRect(forBounds: bounds).width - Self.sideRoom
        let attributes: [NSAttributedString.Key: Any] = [.font: font ?? .systemFont(ofSize: NSFont.systemFontSize)]
        let shown = Paths.shortened(text) { ($0 as NSString).size(withAttributes: attributes).width <= room }
        return shown == text ? nil : shown
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard (controlView as? NSTextField)?.currentEditor() == nil, let shown = shortened(in: cellFrame),
              let stand = copy() as? NSTextFieldCell else {
            super.drawInterior(withFrame: cellFrame, in: controlView)
            return
        }
        // A copy of this cell with the shortened text draws it exactly as the field draws any text. (The
        // copy finds that its text fits and draws it as it is.)
        stand.stringValue = shown
        stand.lineBreakMode = .byClipping
        stand.drawInterior(withFrame: cellFrame, in: controlView)
    }
}
