import AppKit
import ExplorerCore

/// Turns the name label of a file into an editor for a rename, and back.
///
/// The label itself becomes the editor (a field editor on top of it, as in any text field), in place, with
/// the name selected up to its extension, as Finder does. It ends in one of two ways: committed (Return,
/// Enter, Tab, or the keyboard going elsewhere) with what was typed, or given up (Escape, or the row going
/// away) with nothing. The owner is told once.
final class NameEditor: NSObject, NSTextFieldDelegate {
    private weak var field: NSTextField?
    private var onEnd: ((String?) -> Void)?
    /// What the label showed before, and how it looked: put back when the edit ends.
    private var before: (text: String, lineBreak: NSLineBreakMode, drawsBackground: Bool, textColor: NSColor?, lines: Int)?

    /// True while the label is being edited.
    var isEditing: Bool { onEnd != nil }

    /// Starts editing `field`. `text` is what the editor starts with: the name as Finder shows it, or what
    /// was typed before when a name was refused. Returns false when the field cannot take the keyboard
    /// (it is in no window); `onEnd` is then never called.
    @discardableResult
    func begin(in field: NSTextField, text: String, onEnd: @escaping (String?) -> Void) -> Bool {
        if isEditing { cancel() }
        guard let window = field.window else { return false }
        before = (field.stringValue, field.lineBreakMode, field.drawsBackground, field.textColor, field.maximumNumberOfLines)
        self.field = field
        self.onEnd = onEnd
        field.stringValue = text
        field.isEditable = true
        field.isSelectable = true
        field.lineBreakMode = .byClipping
        field.maximumNumberOfLines = 1
        field.cell?.isScrollable = true
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.textColor = .textColor
        field.focusRingType = .default
        field.delegate = self
        guard window.makeFirstResponder(field) else {
            restore()
            self.onEnd = nil
            return false
        }
        // The part before the extension is selected, so typing replaces the name and keeps the kind.
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: (FileNames.stem(of: text) as NSString).length)
        return true
    }

    /// Gives the edit up: the label shows what it showed before, and the owner hears nil.
    func cancel() {
        guard isEditing else { return }
        field?.abortEditing()
        finish(nil)
    }

    /// The text in the editor right now (for tests).
    var currentText: String? {
        guard isEditing else { return nil }
        return field?.currentEditor()?.string ?? field?.stringValue
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard isEditing, let field else { return }
        // A label that has left its window was taken away with its row: that is not a commit.
        finish(field.window == nil ? nil : field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            cancel()
            return true
        }
        return false
    }

    private func finish(_ text: String?) {
        let end = onEnd
        onEnd = nil
        // A committed name stays in the label until the folder's listing confirms it (or the owner puts
        // the old one back): the old name must not flash by in between.
        restore(showing: text)
        end?(text)
    }

    private func restore(showing text: String? = nil) {
        guard let field, let before else { return }
        field.isEditable = false
        field.isSelectable = false
        field.delegate = nil
        field.cell?.isScrollable = false
        field.lineBreakMode = before.lineBreak
        field.maximumNumberOfLines = before.lines
        field.drawsBackground = before.drawsBackground
        field.textColor = before.textColor
        field.focusRingType = .none
        field.stringValue = text ?? before.text
        self.before = nil
    }
}
