import AppKit
import ExplorerCore

/// Quick Actions > Add Password: the question for the password, in the words of the system's own "Encrypt
/// PDF Documents" action. The password is typed twice, in fields that show dots; the button can be pressed
/// once both hold the same password. What is typed goes to the PDF writer and nowhere else: it is not
/// kept, logged or shown.
enum PasswordSheet {
    /// The two fields of the sheet, for the sheet itself and for tests.
    final class Form: NSView, NSTextFieldDelegate {
        let password = NSSecureTextField()
        let verify = NSSecureTextField()
        /// "Passwords do not match." while they do not.
        let note = NSTextField(labelWithString: "")
        /// Called when what is typed changed.
        var onChange: (() -> Void)?

        init() {
            super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 84))
            for field in [password, verify] {
                field.delegate = self
                field.widthAnchor.constraint(equalToConstant: 200).isActive = true
            }
            note.textColor = .secondaryLabelColor
            note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            let grid = NSGridView(views: [
                [NSTextField(labelWithString: "Password:"), password],
                [NSTextField(labelWithString: "Verify:"), verify],
                [NSGridCell.emptyContentView, note],
            ])
            grid.column(at: 0).xPlacement = .trailing
            grid.rowSpacing = 8
            grid.translatesAutoresizingMaskIntoConstraints = false
            addSubview(grid)
            NSLayoutConstraint.activate([
                grid.leadingAnchor.constraint(equalTo: leadingAnchor),
                grid.topAnchor.constraint(equalTo: topAnchor),
                grid.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
                grid.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        /// The password, once both fields hold the same one.
        var chosen: String? {
            let typed = password.stringValue
            return !typed.isEmpty && typed == verify.stringValue ? typed : nil
        }

        func controlTextDidChange(_ obj: Notification) {
            refresh()
        }

        /// What was typed changed: the note and whoever listens follow.
        func refresh() {
            note.stringValue = !verify.stringValue.isEmpty && chosen == nil ? "Passwords do not match." : ""
            onChange?()
        }
    }

    static let explanation = "Enter a password to encrypt the PDF file(s). Passwords are not stored securely. "
        + "If you forget this password, you will not be able to open the file(s) or recover the password."

    /// Asks. Nil when the user cancelled.
    static func ask(services: AppServices, in window: NSWindow?) async -> String? {
        let form = Form()
        let alert = NSAlert()
        alert.messageText = "Add Password"
        alert.informativeText = explanation
        alert.accessoryView = form
        let add = alert.addButton(withTitle: "Add Password")
        alert.addButton(withTitle: "Cancel")
        add.isEnabled = false
        form.onChange = { [weak add, weak form] in add?.isEnabled = form?.chosen != nil }
        alert.window.initialFirstResponder = form.password
        guard await services.windows.ask(alert, in: window) == .alertFirstButtonReturn else { return nil }
        return form.chosen
    }
}
