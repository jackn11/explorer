import AppKit
import ExplorerCore

/// Finder's Convert Image sheet: the format (JPEG, PNG, HEIF), the image size (Small, Medium, Large, Actual
/// Size) and "Preserve Metadata", with the button named after the format ("Convert to JPEG").
enum ConvertImageSheet {
    struct Choice: Equatable {
        var format: PictureEdits.Format
        var size: PictureEdits.Size
        var keepsDetails: Bool
    }

    /// The controls of the sheet, for the sheet itself and for tests.
    final class Form: NSView {
        let formats = NSPopUpButton()
        let sizes = NSPopUpButton()
        let keepsDetails = NSButton(checkboxWithTitle: "Preserve Metadata", target: nil, action: nil)
        /// Called when another format is chosen: the sheet's button is named after it.
        var onFormatChange: (() -> Void)?

        init() {
            super.init(frame: NSRect(x: 0, y: 0, width: 260, height: 96))
            formats.addItems(withTitles: PictureEdits.Format.allCases.map(\.title))
            sizes.addItems(withTitles: PictureEdits.Size.allCases.map(\.title))
            sizes.selectItem(withTitle: PictureEdits.Size.actual.title)
            keepsDetails.state = .on
            formats.target = self
            formats.action = #selector(formatChanged(_:))
            let grid = NSGridView(views: [
                [NSTextField(labelWithString: "Format:"), formats],
                [NSTextField(labelWithString: "Image Size:"), sizes],
                [NSGridCell.emptyContentView, keepsDetails],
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

        @objc private func formatChanged(_ sender: Any?) {
            onFormatChange?()
        }

        var choice: Choice {
            Choice(format: PictureEdits.Format.allCases[max(formats.indexOfSelectedItem, 0)],
                   size: PictureEdits.Size.allCases[max(sizes.indexOfSelectedItem, 0)], keepsDetails: keepsDetails.state == .on)
        }

        var buttonTitle: String { "Convert to " + choice.format.title }
    }

    /// Asks. Nil when the user cancelled.
    static func ask(services: AppServices, in window: NSWindow?) async -> Choice? {
        let form = Form()
        let alert = NSAlert()
        alert.messageText = "Convert Image"
        alert.accessoryView = form
        alert.addButton(withTitle: form.buttonTitle)
        alert.addButton(withTitle: "Cancel")
        form.onFormatChange = { [weak alert, weak form] in
            guard let form else { return }
            alert?.buttons.first?.title = form.buttonTitle
        }
        guard await services.windows.ask(alert, in: window) == .alertFirstButtonReturn else { return nil }
        return form.choice
    }
}
