import AppKit
import ExplorerCore
import ExplorerSystem

/// The inside of Finder's Connect to Server window: the address field, whose list holds the favourite
/// servers and then the ones connected to last, and Finder's two small buttons beside it. "+" adds the
/// address typed to the favourites; the clock's menu lists the favourite and the recent servers (choosing
/// one puts it in the field) and ends with "Remove from Favorite Servers" and "Clear Recent Servers…".
/// Both lists are Explorer's own, kept in its settings store (Finder keeps its own).
final class ConnectToServerForm: NSView, NSMenuDelegate {
    static let favoritesKey = "FavoriteServers"
    static let recentsKey = "RecentServers"

    let field = NSComboBox()
    let addButton = NSButton()
    let listButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private let store: any KeyValueStoring

    var favorites: [String] {
        get { store.object(forKey: Self.favoritesKey) as? [String] ?? [] }
        set {
            if newValue.isEmpty { store.removeObject(forKey: Self.favoritesKey) } else { store.set(newValue, forKey: Self.favoritesKey) }
        }
    }

    var recents: [String] { store.object(forKey: Self.recentsKey) as? [String] ?? [] }

    init(store: any KeyValueStoring) {
        self.store = store
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 28))
        field.placeholderString = "Server Address"
        field.completes = true
        field.setAccessibilityIdentifier("Server Address")
        field.translatesAutoresizingMaskIntoConstraints = false
        addButton.bezelStyle = .rounded
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Add to Favorite Servers")
        addButton.imagePosition = .imageOnly
        addButton.toolTip = "Add to Favorite Servers"
        addButton.target = self
        addButton.action = #selector(addFavorite(_:))
        addButton.translatesAutoresizingMaskIntoConstraints = false
        listButton.bezelStyle = .rounded
        listButton.toolTip = "Favorite and recent servers"
        listButton.menu?.delegate = self
        listButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        addSubview(addButton)
        addSubview(listButton)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
            addButton.leadingAnchor.constraint(equalTo: field.trailingAnchor, constant: 6),
            addButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: 30),
            listButton.leadingAnchor.constraint(equalTo: addButton.trailingAnchor, constant: 4),
            listButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            listButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            listButton.widthAnchor.constraint(equalToConstant: 44),
        ])
        reload()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The address typed, as the address it stands for ("nas.local" is "smb://nas.local"); nil when it is
    /// no address.
    var typedAddress: String? { ServerAddress.url(field.stringValue)?.absoluteString }

    /// Fills the field's list and the clock's menu from the two lists.
    func reload() {
        let favorites = favorites
        field.removeAllItems()
        field.addItems(withObjectValues: favorites + recents.filter { !favorites.contains($0) })
        fill(listButton.menu ?? NSMenu())
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        fill(menu)
    }

    private func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        // (A pull-down's first item is what the button itself shows.)
        let face = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        face.image = NSImage(systemSymbolName: "clock", accessibilityDescription: "Favorite and recent servers")
        menu.addItem(face)
        func heading(_ title: String) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        func server(_ address: String) {
            let item = NSMenuItem(title: address, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = address
            item.indentationLevel = 1
            menu.addItem(item)
        }
        let favorites = favorites, recents = recents
        if !favorites.isEmpty {
            heading("Favorite Servers")
            favorites.forEach(server)
        }
        if !recents.isEmpty {
            heading("Recent Servers")
            recents.forEach(server)
        }
        if menu.items.count > 1 { menu.addItem(.separator()) }
        let remove = NSMenuItem(title: "Remove from Favorite Servers", action: #selector(removeFavorite(_:)), keyEquivalent: "")
        remove.target = self
        remove.isEnabled = typedAddress.map(favorites.contains) ?? false
        menu.addItem(remove)
        let clear = NSMenuItem(title: "Clear Recent Servers…", action: #selector(clearRecents(_:)), keyEquivalent: "")
        clear.target = self
        clear.isEnabled = !recents.isEmpty
        menu.addItem(clear)
    }

    @objc func choose(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String else { return }
        field.stringValue = address
    }

    /// "+": the address typed joins the favourites (once; something that is no address does not).
    @objc func addFavorite(_ sender: Any?) {
        guard let address = typedAddress, !favorites.contains(address) else { return }
        favorites.append(address)
        reload()
    }

    @objc func removeFavorite(_ sender: Any?) {
        guard let address = typedAddress else { return }
        favorites.removeAll { $0 == address }
        reload()
    }

    @objc func clearRecents(_ sender: Any?) {
        store.removeObject(forKey: Self.recentsKey)
        reload()
    }
}
