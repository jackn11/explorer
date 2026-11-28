import AppKit
import ExplorerCore

/// The controls of Finder's "Rename N Items…" window (its `BulkRenameWindow.nib` in Finder 27.0): "Rename
/// Finder Items:" with Replace Text, Add Text or Format; for Replace Text "Find:" and "Replace with:"; for
/// Add Text the text and where it goes; for Format "Name Format:", "Where:", "Custom Format:" and "Start
/// numbers at:"; and an example of the first item's new name, which follows every key typed. The controls
/// carry the identifiers Finder's do ("Find Text", "Format Popup", …).
///
/// It is the accessory of a question with Rename and Cancel (`BrowserWindowController.renameSeveral`).
final class BatchRenameForm: NSObject, NSTextFieldDelegate {
    let view: NSGridView
    let kindPopup = NSPopUpButton()
    let findField = NSTextField()
    let replaceField = NSTextField()
    let addField = NSTextField()
    let addPlacePopup = NSPopUpButton()
    let formatPopup = NSPopUpButton()
    let formatPlacePopup = NSPopUpButton()
    let customField = NSTextField()
    let startField = NSTextField()
    let exampleLabel = NSTextField(labelWithString: "")

    private let firstName: String
    private let firstIsFolder: Bool
    private var rows: [(kind: Int?, row: NSGridRow)] = []

    /// `first` is the first item as the view shows them: the example is its new name.
    init(first: FileItem) {
        firstName = FileNames.shown(first.name)
        firstIsFolder = first.isFolder
        view = NSGridView(numberOfColumns: 2, rows: 0)
        super.init()
        kindPopup.addItems(withTitles: ["Replace Text", "Add Text", "Format"])
        kindPopup.setAccessibilityIdentifier("Format Popup")
        addPlacePopup.addItems(withTitles: BatchRename.Place.allCases.map(\.rawValue))
        addPlacePopup.setAccessibilityIdentifier("Where Popup")
        formatPopup.addItems(withTitles: BatchRename.Format.allCases.map(\.rawValue))
        formatPopup.setAccessibilityIdentifier("Name Format Popup")
        formatPlacePopup.addItems(withTitles: BatchRename.Place.allCases.map(\.rawValue))
        formatPlacePopup.setAccessibilityIdentifier("Where Popup")
        for (field, identifier) in [(findField, "Find Text"), (replaceField, "Replace Text"), (addField, "Text To Add"),
                                    (customField, "Custom Format Text"), (startField, "Start Numbers At Text")] {
            field.setAccessibilityIdentifier(identifier)
            field.delegate = self
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        }
        customField.stringValue = "Untitled"
        startField.stringValue = "1"
        for popup in [kindPopup, addPlacePopup, formatPopup, formatPlacePopup] {
            popup.target = self
            popup.action = #selector(changed(_:))
        }
        exampleLabel.textColor = .secondaryLabelColor
        exampleLabel.lineBreakMode = .byTruncatingMiddle

        add(nil, "Rename Finder Items:", kindPopup)
        add(0, "Find:", findField)
        add(0, "Replace with:", replaceField)
        let addRow = NSStackView(views: [addField, addPlacePopup])
        addRow.spacing = 8
        add(1, "", addRow)
        add(2, "Name Format:", formatPopup)
        add(2, "Where:", formatPlacePopup)
        add(2, "Custom Format:", customField)
        add(2, "Start numbers at:", startField)
        add(nil, "", exampleLabel)
        view.column(at: 0).xPlacement = .trailing
        view.rowAlignment = .firstBaseline
        view.rowSpacing = 8
        view.columnSpacing = 8
        update()
        view.frame.size = view.fittingSize
    }

    private func add(_ kind: Int?, _ caption: String, _ control: NSView) {
        let row = view.addRow(with: [NSTextField(labelWithString: caption), control])
        rows.append((kind, row))
    }

    /// Which kind of renaming is chosen: 0 Replace Text, 1 Add Text, 2 Format.
    var kind: Int {
        get { kindPopup.indexOfSelectedItem }
        set {
            kindPopup.selectItem(at: newValue)
            update()
        }
    }

    /// What the window says to do.
    var rule: BatchRename.Rule {
        switch kind {
        case 0:
            return .replace(find: findField.stringValue, with: replaceField.stringValue)
        case 1:
            return .add(text: addField.stringValue, place: BatchRename.Place.allCases[max(addPlacePopup.indexOfSelectedItem, 0)])
        default:
            return .format(BatchRename.Format.allCases[max(formatPopup.indexOfSelectedItem, 0)], text: customField.stringValue,
                           place: BatchRename.Place.allCases[max(formatPlacePopup.indexOfSelectedItem, 0)],
                           startAt: Int(startField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 1)
        }
    }

    /// Shows the controls of the kind chosen, and the example.
    func update() {
        for (rowKind, row) in rows {
            row.isHidden = rowKind.map { $0 != kind } ?? false
        }
        // (Start numbers at: only for a number.)
        if let startRow = rows.last(where: { $0.kind == 2 })?.row {
            startRow.isHidden = kind != 2 || formatPopup.indexOfSelectedItem == 2
        }
        let example = BatchRename.newNames(for: [firstName], isFolder: [firstIsFolder], rule: rule).first ?? firstName
        exampleLabel.stringValue = "Example: \(example)"
    }

    @objc private func changed(_ sender: Any?) { update() }

    func controlTextDidChange(_ obj: Notification) { update() }
}
