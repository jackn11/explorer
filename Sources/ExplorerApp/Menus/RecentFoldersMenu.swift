import AppKit
import ExplorerCore

/// The folders opened last, newest first: what Go > Recent Folders lists. This is Explorer's own record
/// (Finder keeps one of its own, which Explorer neither reads nor writes), ten entries as in Finder.
final class RecentFolders {
    static let storeKey = "RecentFolders"
    static let limit = 10

    private let store: any KeyValueStoring
    /// False in tests that must leave nothing behind: the list then lives in memory only.
    private let persists: Bool
    private(set) var folders: [URL]

    init(store: any KeyValueStoring, persists: Bool) {
        self.store = store
        self.persists = persists
        let paths = persists ? (store.object(forKey: Self.storeKey) as? [String] ?? []) : []
        folders = paths.prefix(Self.limit).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// A place the user asked for. Only folders are kept; one that is already in the list moves to the top.
    func note(_ location: Location) {
        guard case .folder(let url) = location else { return }
        let key = Location.key(url)
        folders.removeAll { Location.key($0) == key }
        folders.insert(url, at: 0)
        if folders.count > Self.limit { folders.removeLast(folders.count - Self.limit) }
        save()
    }

    /// Go > Recent Folders > Clear Menu.
    func clear() {
        folders = []
        save()
    }

    private func save() {
        guard persists else { return }
        store.set(folders.map(\.path), forKey: Self.storeKey)
    }
}

/// Fills Go > Recent Folders each time it opens: the folders with their icons, then Clear Menu.
final class RecentFoldersMenu: NSObject, NSMenuDelegate, NSMenuItemValidation {
    static let menuIdentifier = NSUserInterfaceItemIdentifier("RecentFolders")

    private let recent: RecentFolders
    private let icons: any IconProviding
    /// Opens a folder the way the Go menu's other items do: in the window in front, or in a new one.
    private let open: (URL) -> Void

    init(recent: RecentFolders, icons: any IconProviding, open: @escaping (URL) -> Void) {
        self.recent = recent
        self.icons = icons
        self.open = open
    }

    /// Makes this object the filler of the Recent Folders submenu of a menu bar, if it has one.
    func attach(to bar: NSMenu) {
        for top in bar.items {
            for item in top.submenu?.items ?? [] where item.submenu?.identifier == Self.menuIdentifier {
                item.submenu?.delegate = self
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for url in recent.folders {
            let item = NSMenuItem(title: PlaceTitle.name(of: .folder(url)), action: #selector(openFolder(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            let asItem = FileItem(url: url, name: url.lastPathComponent, displayName: item.title, isDirectory: true)
            item.showPicture(Self.sized(icons.cachedIcon(for: asItem, pointSize: 16, scale: 2) ?? icons.typeIcon(for: asItem)))
            // The folder's own icon (a custom one, a volume's) is read off the main thread.
            let icons = self.icons
            Task { [weak item] in
                if let image = await icons.icon(for: asItem, pointSize: 16, scale: 2) {
                    item?.showPicture(Self.sized(image))
                }
            }
            menu.addItem(item)
        }
        if !recent.folders.isEmpty { menu.addItem(.separator()) }
        let clear = NSMenuItem(title: "Clear Menu", action: #selector(clearMenu(_:)), keyEquivalent: "")
        clear.target = self
        menu.addItem(clear)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action == #selector(clearMenu(_:)) ? !recent.folders.isEmpty : true
    }

    @objc private func openFolder(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        open(url)
    }

    @objc private func clearMenu(_ sender: Any?) {
        recent.clear()
    }

    private static func sized(_ image: NSImage) -> NSImage {
        let copy = image.copy() as? NSImage ?? image
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }
}
