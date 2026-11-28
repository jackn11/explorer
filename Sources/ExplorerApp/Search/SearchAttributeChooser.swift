import AppKit
import ExplorerSearch

/// The list "Other…" opens in a criteria row, as in Finder: every attribute a row can be about, with the
/// system's description of it, a box to keep it in the pop-up ("In Menu"), and a field to find one by a
/// word of its name or description. Shown inside a question (`SearchAttributeChooser.alert`), so it goes
/// on screen through the app's services like every other dialog.
final class AttributeListView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    /// Everything that can be chosen.
    let attributes: [SearchAttribute]
    /// What the list shows now: all of them, or those matching the words typed.
    private(set) var shown: [SearchAttribute]
    /// The names ticked "In Menu".
    private(set) var inMenu: Set<String>
    let table = NSTableView()
    let searchField = NSSearchField()

    init(attributes: [SearchAttribute], inMenu: [String]) {
        self.attributes = attributes
        shown = attributes
        self.inMenu = Set(inMenu)
        super.init(frame: NSRect(x: 0, y: 0, width: 560, height: 340))

        searchField.placeholderString = "Search"
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.setAccessibilityLabel("Find an attribute")

        for (identifier, title, width) in [("name", "Attribute", 170.0), ("summary", "Description", 290.0), ("menu", "In Menu", 56.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = false
        table.usesAlternatingRowBackgroundColors = true
        table.rowSizeStyle = .small
        table.setAccessibilityLabel("Search attributes")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        addSubview(searchField)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: topAnchor),
            searchField.trailingAnchor.constraint(equalTo: trailingAnchor),
            searchField.widthAnchor.constraint(equalToConstant: 220),
            scroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The attribute of the selected row.
    var selected: SearchAttribute? {
        shown.indices.contains(table.selectedRow) ? shown[table.selectedRow] : nil
    }

    /// Shows the attributes with every word of `text` in their name or description (all of them for no
    /// text), keeping the selection when it is still listed.
    func filter(_ text: String) {
        let kept = selected
        let words = text.lowercased().split(separator: " ")
        shown = words.isEmpty ? attributes : attributes.filter { attribute in
            let hay = (attribute.title + " " + attribute.summary).lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
        table.reloadData()
        if let kept, let row = shown.firstIndex(of: kept) { table.selectRowIndexes([row], byExtendingSelection: false) }
    }

    /// Selects an attribute by its name in queries; false when it is not listed now.
    @discardableResult
    func select(named name: String) -> Bool {
        guard let row = shown.firstIndex(where: { $0.name == name }) else { return false }
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
        return true
    }

    /// Ticks or unticks "In Menu" for an attribute.
    func setInMenu(_ name: String, _ isIn: Bool) {
        if isIn { inMenu.insert(name) } else { inMenu.remove(name) }
        table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<shown.count), columnIndexes: [2])
    }

    @objc private func searchChanged(_ sender: Any?) {
        filter(searchField.stringValue)
    }

    func controlTextDidChange(_ obj: Notification) {
        filter(searchField.stringValue)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard shown.indices.contains(row), let identifier = tableColumn?.identifier else { return nil }
        let attribute = shown[row]
        if identifier.rawValue == "menu" {
            let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(boxClicked(_:)))
            box.state = inMenu.contains(attribute.name) ? .on : .off
            box.tag = row
            box.setAccessibilityLabel("In Menu: \(attribute.title)")
            return box
        }
        let label = NSTextField(labelWithString: identifier.rawValue == "name" ? attribute.title : attribute.summary)
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = identifier.rawValue == "name" ? attribute.name : attribute.summary
        return label
    }

    @objc private func boxClicked(_ sender: NSButton) {
        guard shown.indices.contains(sender.tag) else { return }
        let name = shown[sender.tag].name
        if sender.state == .on { inMenu.insert(name) } else { inMenu.remove(name) }
    }
}

enum SearchAttributeChooser {
    /// The question that holds the list: OK takes the selected attribute for the row.
    static func alert(with list: AttributeListView) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Select a search attribute"
        alert.informativeText = "The attribute you choose stays in the pop-up. Tick “In Menu” to keep others there too."
        alert.accessoryView = list
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = list.searchField
        return alert
    }
}

/// The system's attribute list, read once (off the main thread) and kept for every window.
actor SearchAttributeCache {
    static let shared = SearchAttributeCache()
    private var loaded: [SearchAttribute]?

    func all() -> [SearchAttribute] {
        if let loaded { return loaded }
        let read = SearchAttributeCatalog.load()
        loaded = read
        return read
    }
}
