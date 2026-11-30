import AppKit
import ExplorerCore

/// The list of suggestions under the address bar: a small table in a borderless child window of the browser
/// window. It never takes the keyboard (typing stays in the address bar); the address bar moves the highlight
/// and takes the highlighted row. Finder's own Go to Folder list is built the same way (its own window with a
/// table), which also keeps this list testable out of sight.
final class SuggestionPanel: ExplorerPanel, NSTableViewDataSource, NSTableViewDelegate {
    static let rowHeight: CGFloat = 26
    static let padding: CGFloat = 5
    static let minimumWidth: CGFloat = 320

    /// A row was clicked.
    var onPick: ((Int) -> Void)?
    /// Where the rows' icons come from (read off the main thread).
    var icons = PathIcons.shared

    private(set) var suggestions: [PathSuggestion] = []
    private let table = NSTableView()
    private let scroll = NSScrollView()

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.minimumWidth, height: 100),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        animationBehavior = .none
        isExcludedFromWindowsMenu = true
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]

        let backdrop = NSVisualEffectView()
        backdrop.material = .menu
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 10
        backdrop.layer?.masksToBounds = true
        contentView = backdrop

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.setAccessibilityLabel("Suggestions")

        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: Self.padding),
            scroll.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -Self.padding),
            scroll.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: Self.padding),
            scroll.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor, constant: -Self.padding),
        ])
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var highlightedRow: Int? {
        get { table.selectedRow >= 0 ? table.selectedRow : nil }
        set {
            if let row = newValue, suggestions.indices.contains(row) {
                table.selectRowIndexes([row], byExtendingSelection: false)
                table.scrollRowToVisible(row)
            } else {
                table.deselectAll(nil)
            }
        }
    }

    /// Shows the suggestions under `anchor` (the address field's frame in screen coordinates), or with
    /// `above` over it, as a child of `parent`, at the parent's window level so that it is covered by
    /// whatever covers the parent.
    func show(_ suggestions: [PathSuggestion], under anchor: NSRect, of parent: NSWindow, above: Bool = false) {
        self.suggestions = suggestions
        table.reloadData()
        table.deselectAll(nil)

        let height = CGFloat(suggestions.count) * Self.rowHeight + 2 * Self.padding
        let width = max(anchor.width, Self.minimumWidth)
        let below = anchor.minY - 4 - height, over = anchor.maxY + 4
        var frame = NSRect(x: anchor.minX, y: above ? over : below, width: width, height: height)
        // Keep it on the parent's screen: on the other side of the field when there is no room on its own
        // side, and pulled in from the right edge. (A window with no screen, as in tests, is left where
        // the field is.)
        if let visible = parent.screen?.visibleFrame {
            if above {
                if frame.maxY > visible.maxY, below >= visible.minY { frame.origin.y = below }
            } else if frame.minY < visible.minY, over + height <= visible.maxY {
                frame.origin.y = over
            }
            if frame.maxX > visible.maxX { frame.origin.x = max(visible.minX, visible.maxX - width) }
        }
        setFrame(frame, display: true)

        hiddenPlacement = (parent as? any HiddenPlaceable)?.hiddenPlacement
        level = parent.level
        if self.parent !== parent {
            self.parent?.removeChildWindow(self)
            parent.addChildWindow(self, ordered: .above)
        }
        orderFront(nil)
    }

    func hide() {
        guard isVisible || parent != nil else { return }
        parent?.removeChildWindow(self)
        orderOut(nil)
        suggestions = []
        table.reloadData()
    }

    @objc private func rowClicked() {
        let row = table.clickedRow
        if suggestions.indices.contains(row) { onPick?(row) }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { suggestions.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("suggestion")
        let cell: SuggestionCell
        if let reused = tableView.makeView(withIdentifier: identifier, owner: nil) as? SuggestionCell {
            cell = reused
        } else {
            cell = SuggestionCell()
            cell.identifier = identifier
            let image = DisplayImageView()
            image.imageScaling = .scaleProportionallyUpOrDown
            image.translatesAutoresizingMaskIntoConstraints = false
            let label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingMiddle
            label.font = .systemFont(ofSize: NSFont.systemFontSize)
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(image)
            cell.addSubview(label)
            cell.imageView = image
            cell.textField = label
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16),
                image.heightAnchor.constraint(equalToConstant: 16),
                label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        let suggestion = suggestions[row]
        cell.textField?.stringValue = suggestion.name
        // The plain icon for its kind at once; its own when that has been read, off the main thread (this
        // runs for every row at every key typed).
        let path = suggestion.path
        cell.path = path
        cell.imageView?.image = icons.immediate(for: path, isFolder: suggestion.isFolder)
        if !icons.hasOwnIcon(for: path) {
            Task { [weak cell, icons] in
                // The row may show another suggestion by the time the icon has been read.
                guard let own = await icons.own(for: path), let cell, cell.path == path else { return }
                cell.imageView?.image = own
            }
        }
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { EmphasizedRowView() }
}

/// A row of the list: which path its icon is for, so that an icon read for an earlier suggestion is not put
/// on a row that shows another one by then.
final class SuggestionCell: NSTableCellView {
    var path: String?
}

/// The highlighted suggestion is drawn in the accent colour although the list never has the keyboard.
private final class EmphasizedRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set {}
    }
}
