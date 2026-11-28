import AppKit
import ExplorerCore

// Tags from a window: the favourite tags on Control-1 to Control-7 and in the menus' tag row, Control-0 to
// take every tag off, and the Tags… editor. The changes are made by `services.operations`, which keeps them
// on the undo list with Finder's names ("Undo Add Tag “Red”").
extension BrowserWindowController {
    /// The favourite tag (Finder's `FavoriteTagNames`) a menu item stands for: its tag, counted from 1.
    func favoriteTagName(of sender: Any?) -> String? {
        guard let number = (sender as? any NSValidatedUserInterfaceItem)?.tag else { return nil }
        let names = services.settings.current.favoriteTagNames
        return names.indices.contains(number - 1) ? names[number - 1] : nil
    }

    /// Control-1 to Control-7 and the menus' tag row: the tag goes on the selected items, or comes off them
    /// when every one of them has it already.
    @objc public func toggleFavoriteTag(_ sender: Any?) {
        guard let name = favoriteTagName(of: sender) else { return }
        toggleTag(name)
    }

    func toggleTag(_ name: String) {
        let items = content.selectedItems
        guard !items.isEmpty else { return }
        let everyOneHasIt = items.allSatisfy { Self.has(name, $0) }
        changeTags(everyOneHasIt ? .remove(name) : .add(name), of: items.map(\.url))
    }

    static func has(_ name: String, _ item: FileItem) -> Bool {
        item.tags.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Control-0: the selected items lose every tag.
    @objc public func removeAllTags(_ sender: Any?) {
        let items = content.selectedItems
        guard !items.isEmpty else { return }
        changeTags(.set([]), of: items.map(\.url))
    }

    /// File > Tags…, the toolbar's Edit Tags button: the selected items' tags in a field to change. With
    /// several items selected it shows the tags they all have; what is added there goes on each of them,
    /// what is taken out comes off each of them.
    @objc public func editTags(_ sender: Any?) {
        let items = content.selectedItems
        guard !items.isEmpty else { return }
        let shared = Self.sharedTags(of: items)
        let alert = NSAlert()
        alert.messageText = items.count == 1 ? "Tags of “\(items[0].displayName)”" : "Tags of \(items.count) items"
        alert.informativeText = items.count == 1
            ? "Type a tag and press Return to add it; select one and press Delete to take it off."
            : "These are the tags all of them have. A tag added here goes on each of them, one taken out comes off each of them."
        let field = NSTokenField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.objectValue = shared
        field.placeholderString = "Add a tag"
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        let urls = items.map(\.url)
        fileChange = Task { [weak self] in
            guard let self else { return }
            let answer = await self.services.windows.ask(alert, in: self.window)
            guard answer == .alertFirstButtonReturn else { return }
            let typed = Self.tagNames(in: field.objectValue)
            let change: TagChange
            if urls.count == 1 {
                change = .set(typed)
            } else {
                let added = typed.filter { name in !shared.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
                let removed = shared.filter { name in !typed.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
                guard !added.isEmpty || !removed.isEmpty else { return }
                change = .edit(add: added, remove: removed)
            }
            do throws(FileChangeError) {
                try await self.services.operations.changeTags(change, of: urls)
            } catch {
                await self.tell(RenameMessages.cannotTag(urls, because: error))
            }
        }
    }

    /// The tags every one of the items has, in the order the first one has them.
    static func sharedTags(of items: [FileItem]) -> [String] {
        guard let first = items.first else { return [] }
        return first.tags.filter { name in items.allSatisfy { has(name, $0) } }
    }

    /// The names a token field holds: its tokens, trimmed, the empty ones left out.
    static func tagNames(in value: Any?) -> [String] {
        let raw: [String]
        if let tokens = value as? [String] {
            raw = tokens
        } else if let text = value as? String {
            raw = text.components(separatedBy: ",")
        } else {
            raw = []
        }
        return raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    func changeTags(_ change: TagChange, of urls: [URL]) {
        fileChange = Task { [weak self] in
            guard let self else { return }
            do throws(FileChangeError) {
                try await self.services.operations.changeTags(change, of: urls)
            } catch {
                await self.tell(RenameMessages.cannotTag(urls, because: error))
            }
        }
    }
}

extension RenameMessages {
    static func cannotTag(_ items: [URL], because error: FileChangeError) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = items.count == 1 ? "The tags of “\(FileNames.shown(items[0].lastPathComponent))” can’t be changed."
                                             : "The tags of the items can’t be changed."
        alert.informativeText = "You don’t have permission to change them, or the item is no longer there."
        if case .notFound = error { alert.informativeText = "It is no longer there." }
        return alert
    }
}
