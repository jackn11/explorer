import AppKit
import ExplorerCore

/// The favourite tags in a menu, as in Finder: one row of colour dots (the system's own palette menu). A
/// dot is on when every selected item has its tag; a click puts the tag on the selected items or takes it
/// off them.
enum TagMenus {
    /// The row, or nil when there are no favourite tags.
    static func paletteItem(in window: BrowserWindowController) -> NSMenuItem? {
        let names = Array(window.services.settings.current.favoriteTagNames.prefix(7))
        guard !names.isEmpty else { return nil }
        let colors = names.map { name in
            TagPalette.color(forLabelNumber: window.services.tagColors.labelNumber(forTag: name)) ?? NSColor.tertiaryLabelColor
        }
        let selected = window.content.selectedItems
        // What is on now; kept up to date, since several dots may be clicked while the menu stays open.
        let on = OnTags(names.filter { name in !selected.isEmpty && selected.allSatisfy { BrowserWindowController.has(name, $0) } })
        let palette = NSMenu.palette(colors: colors, titles: names) { [weak window] menu in
            guard let window else { return }
            for item in menu.items where (item.state == .on) != on.names.contains(item.title) {
                if item.state == .on { on.names.insert(item.title) } else { on.names.remove(item.title) }
                window.toggleTag(item.title)
            }
        }
        palette.selectionMode = .selectAny
        palette.selectedItems = palette.items.filter { on.names.contains($0.title) }
        let item = NSMenuItem(title: "Tags", action: nil, keyEquivalent: "")
        item.submenu = palette
        return item
    }

    private final class OnTags {
        var names: Set<String>
        init(_ names: [String]) { self.names = Set(names) }
    }
}

/// Keeps the File menu's row of tag dots in step with the window in front: when the menu is about to open,
/// the row is made for that window's selection (which dots are on), or hidden when nothing is selected.
final class FileMenuTags: NSObject, NSMenuDelegate {
    static let shared = FileMenuTags()
    static let rowIdentifier = NSUserInterfaceItemIdentifier("FileMenuTagRow")

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let row = menu.items.first(where: { $0.identifier == Self.rowIdentifier }) else { return }
        update(row, for: NSApp.mainWindow?.windowController as? BrowserWindowController)
    }

    /// The row for a window: its dots, or hidden when the window has nothing selected (or there is none).
    func update(_ row: NSMenuItem, for window: BrowserWindowController?) {
        guard let window, !window.content.selectedItems.isEmpty, window.window?.attachedSheet == nil,
              let palette = TagMenus.paletteItem(in: window)?.submenu else {
            row.submenu = nil
            row.isHidden = true
            return
        }
        row.submenu = palette
        row.isHidden = false
    }
}
