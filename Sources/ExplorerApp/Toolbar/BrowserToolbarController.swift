import AppKit
import ExplorerCore
import ExplorerSearch
import UniformTypeIdentifiers

/// The toolbar of one browser window: Finder's default items in Finder's order, with the address bar where
/// Finder shows the folder's name.
///
/// Labels and help texts are Finder 27.0's own (`TL…` and `TL_HELP_…` in its `LocalizableMerged.strings`).
/// Every window has its own toolbar and its own items; toolbars with one identifier share their layout, as
/// AppKit arranges.
public final class BrowserToolbarController: NSObject, NSToolbarDelegate, NSMenuDelegate,
    NSSharingServicePickerToolbarItemDelegate, NSSearchFieldDelegate {
    /// Never change this: a saved toolbar layout is stored under it.
    public static let identifier = "ExplorerBrowserToolbar"

    public static let navigation = NSToolbarItem.Identifier("ExplorerNavigation")
    public static let address = NSToolbarItem.Identifier("ExplorerAddress")
    public static let viewSwitcher = NSToolbarItem.Identifier("ExplorerViewSwitcher")
    public static let group = NSToolbarItem.Identifier("ExplorerGroup")
    public static let share = NSToolbarItem.Identifier("ExplorerShare")
    public static let editTags = NSToolbarItem.Identifier("ExplorerEditTags")
    public static let action = NSToolbarItem.Identifier("ExplorerAction")
    public static let search = NSToolbarItem.Identifier("ExplorerSearch")
    /// Explorer's own: the button right of the search field that switches searching by meaning on and off
    /// (lit while the search field searches by meaning).
    public static let semanticSearch = NSToolbarItem.Identifier("ExplorerSemanticSearch")
    // The items of Finder's Customize Toolbar sheet that are not in the default toolbar.
    public static let path = NSToolbarItem.Identifier("ExplorerPath")
    public static let delete = NSToolbarItem.Identifier("ExplorerDelete")
    public static let connect = NSToolbarItem.Identifier("ExplorerConnect")
    public static let getInfo = NSToolbarItem.Identifier("ExplorerGetInfo")
    public static let quickLook = NSToolbarItem.Identifier("ExplorerQuickLook")
    public static let eject = NSToolbarItem.Identifier("ExplorerEject")
    public static let newFolder = NSToolbarItem.Identifier("ExplorerNewFolder")
    public static let airDrop = NSToolbarItem.Identifier("ExplorerAirDrop")
    public static let preview = NSToolbarItem.Identifier("ExplorerPreview")
    /// Those items, in the order of Finder's sheet.
    public static let paletteItems: [NSToolbarItem.Identifier] = [path, delete, connect, getInfo, quickLook, eject, newFolder, airDrop, preview]

    /// Finder's order, with the address bar after Back/Forward and the separator that keeps everything after
    /// it over the file view, right of the sidebar. The least the address bar is ever given. (Finder's name
    /// of the folder was 204 points wide in a window of 850 with every item shown; at 800 its view buttons
    /// folded into one.)
    static let addressMinimumWidth: CGFloat = 200

    /// How wide the search field is in a window `windowWidth` wide whose sidebar ends at `sidebarEnd`:
    /// Finder's rule, read from a Finder window made 1300 to 600 points wide (2026-11-26). Its field takes
    /// three quarters of the toolbar's spare room and its folder name the rest: the field is 227.5 points
    /// at 1100, 302.5 at 1200, never more than 325.5, measured on its glass (its Accessibility frame is 3.5
    /// points wider). With less room than makes a field of 171.5 points it is a round button (Finder's
    /// field was 189.5 points at 1050 and a button at 1000). Nil for the button.
    static func searchFieldWidth(windowWidth: CGFloat, sidebarEnd: CGFloat) -> CGFloat? {
        let width = min(0.75 * (windowWidth - sidebarEnd) - 478.25, 325.5)
        return width >= 171.5 ? (width * 2).rounded() / 2 : nil
    }

    /// What stands right of the address bar besides the search field when every item is shown: the view
    /// buttons (160), Group (46), Share with Edit Tags and Action (111), the gaps of 8 between them and
    /// after the address bar, and the 8 points between the search field and the window's edge.
    static let itemsRightOfAddress: CGFloat = 357

    /// The collapsed search field: a round button this wide.
    static let searchButtonWidth: CGFloat = 36
    /// The room the Semantic Search button takes right of the search field: the button and the gap before
    /// it. With it in the toolbar, the other items share the room as Finder's would in a window that much
    /// narrower.
    static let semanticButtonRoom: CGFloat = 44
    /// The four view buttons, and the one button they fold into.
    static let viewButtonsWidth: CGFloat = 160
    static let foldedViewButtonsWidth: CGFloat = 46

    /// Sizes the search field and the address bar by Finder's rule for a toolbar whose address bar starts at
    /// `addressX` in a window `windowWidth` wide: the field as `searchFieldWidth` says, the address
    /// bar what is left, as Finder's folder name. The bar asks for exactly that, no more: a bar that asks
    /// for every point there is leaves the toolbar no room for the field (it stayed a button however wide
    /// the window was made) and makes it fold the view buttons long before Finder does (seen in hidden
    /// windows, 2026-11-26). With items taken out of the toolbar or added to it, the bar asks for all the
    /// room again, as before.
    func fitToolbar(windowWidth: CGFloat, addressX: CGFloat, sidebarEnd: CGFloat) {
        // (With the path along the foot of the window there is no bar here to size: the window's title
        // stands in its place, and `addressX` is where the title starts.)
        let bar = pathAtBottom ? nil : owner?.addressBar.view
        guard pathAtBottom || bar != nil else { return }
        let wide = bar?.constraints.first { $0.identifier == "AddressWide" }
        // The bar is also held to that width at most. The toolbar lays its items out before the window says
        // it has changed size, with the bar's last wish; a bar that could take more then kept the room the
        // view buttons gave up when they folded into one, and the buttons stayed folded (seen in hidden
        // windows, 2026-11-26).
        let cap = bar.map { bar in
            bar.constraints.first { $0.identifier == "AddressCap" } ?? {
                let made = bar.widthAnchor.constraint(lessThanOrEqualToConstant: 10_000)
                made.identifier = "AddressCap"
                made.priority = NSLayoutConstraint.Priority(999)
                made.isActive = true
                return made
            }()
        }
        let shown = toolbar.items.map(\.itemIdentifier)
        let defaults = pathAtBottom ? Self.defaultItemsWithoutAddress : Self.defaultItems
        let isDefault = shown == defaults || shown == defaults + [Self.semanticSearch]
        let windowWidth = windowWidth - (shown.contains(Self.semanticSearch) ? Self.semanticButtonRoom : 0)
        let field = searchItem?.searchField
        let constraint = field?.constraints.first { $0.identifier == "SearchFieldWidth" }
        let search = isDefault ? Self.searchFieldWidth(windowWidth: windowWidth, sidebarEnd: sidebarEnd) : nil
        if let search, let constraint {
            if constraint.constant != search { constraint.constant = search }
            if !constraint.isActive { constraint.isActive = true }
        } else if let constraint, constraint.isActive {
            constraint.isActive = false
        }
        var room = windowWidth - addressX - Self.itemsRightOfAddress - (search ?? Self.searchButtonWidth)
        // The view buttons fold into one only when the address bar would otherwise be narrower than its
        // least: Explorer decides it, by the same room. (Left to the toolbar, they folded as the window was
        // made narrower, the toolbar laying out before the bar had been given its new width, and did not
        // unfold again: seen in hidden windows at 1200 to 1050 points, 2026-11-26. Finder's fold between
        // 850 and 800 points wide.)
        if isDefault, let viewGroup {
            let fold = room < Self.addressMinimumWidth
            let wanted: NSToolbarItemGroup.ControlRepresentation = fold ? .collapsed : .expanded
            if viewGroup.controlRepresentation != wanted { viewGroup.controlRepresentation = wanted }
            if fold { room += Self.viewButtonsWidth - Self.foldedViewButtonsWidth }
        } else if let viewGroup, viewGroup.controlRepresentation != .automatic {
            viewGroup.controlRepresentation = .automatic
        }
        let address = isDefault ? max(room, Self.addressMinimumWidth).rounded(.down) : 3000
        if let wide, wide.constant != address { wide.constant = address }
        let most = isDefault ? address : 10_000
        if let cap, cap.constant != most { cap.constant = most }
    }

    /// The same toolbar without the address bar, for a window that has its path along its foot: the
    /// window's title stands after Back and Forward, as Finder's does, and the other items at the right
    /// end.
    public static let defaultItemsWithoutAddress: [NSToolbarItem.Identifier] = [
        .sidebarTrackingSeparator, navigation, .flexibleSpace, viewSwitcher, .space, group, .space, share, editTags, action,
        .space, search,
    ]

    /// True while the window has its path along its foot (`BrowserSettings.showsPathAtBottom`): the
    /// toolbar then holds no address bar. Set by the window, with `placeAddress`.
    private(set) var pathAtBottom = false

    /// The widths the toolbar gives the address bar (they must not hold it anywhere else).
    static let addressWidthConstraints: Set<String> = ["AddressMinimumWidth", "AddressWide", "AddressCap"]

    /// Brings the toolbar in line with where the path stands. At the foot of the window: the address bar's
    /// item leaves the toolbar (the bar itself is the window's to put elsewhere), and room that pushes the
    /// other items to the right end takes its place. In the toolbar: the item comes back after Back and
    /// Forward, with the bar in it. Toolbars of other windows follow by themselves (AppKit keeps toolbars
    /// of one identifier alike), each window then moves its own bar.
    func placeAddress(atBottom: Bool) {
        pathAtBottom = atBottom
        let bar = owner?.addressBar.view
        if atBottom {
            // The bar leaves the item first, and is no longer held to the widths the toolbar gave it.
            addressItem?.view = nil
            addressItem = nil
            bar?.constraints.filter { Self.addressWidthConstraints.contains($0.identifier ?? "") }.forEach { $0.isActive = false }
            guard let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == Self.address }) else { return }
            toolbar.removeItem(at: index)
            if !toolbar.items.contains(where: { $0.itemIdentifier == .flexibleSpace }) {
                toolbar.insertItem(withItemIdentifier: .flexibleSpace, at: min(index, toolbar.items.count))
            }
            return
        }
        if let item = toolbar.items.first(where: { $0.itemIdentifier == Self.address }) {
            // Put there already (by another window's change, while this window still had its path at its
            // foot): the bar goes into it now.
            if item.view == nil { attachAddressBar(to: item) }
            return
        }
        let identifiers = toolbar.items.map(\.itemIdentifier)
        let index = identifiers.firstIndex(of: Self.navigation).map { $0 + 1 } ?? min(1, identifiers.count)
        // (The room that stood in for it goes.)
        if identifiers.indices.contains(index), identifiers[index] == .flexibleSpace { toolbar.removeItem(at: index) }
        toolbar.insertItem(withItemIdentifier: Self.address, at: min(index, toolbar.items.count))
    }

    public static let defaultItems: [NSToolbarItem.Identifier] = [
        .sidebarTrackingSeparator, navigation, address, viewSwitcher, .space, group, .space, share, editTags, action,
        .space, search,
    ]

    /// The same where Semantic Search exists, with its button right of the search field.
    public static let defaultItemsWithSemanticSearch: [NSToolbarItem.Identifier] = defaultItems + [semanticSearch]

    /// Whether this window's toolbar offers the Semantic Search button (the service exists).
    let hasSemanticSearch: Bool

    /// What this window's toolbar holds until it is customized.
    var ownDefaultItems: [NSToolbarItem.Identifier] {
        let items = pathAtBottom ? Self.defaultItemsWithoutAddress : Self.defaultItems
        return hasSemanticSearch ? items + [Self.semanticSearch] : items
    }

    /// The view switcher's segments, in Finder's order.
    public static let viewStyles: [ViewStyle] = [.icon, .list, .column, .gallery]

    /// How many places a history menu lists.
    public static let historyMenuLimit = 20

    public let toolbar: NSToolbar
    weak var owner: BrowserWindowController?

    // The items now in the toolbar (the toolbar may ask for more copies, for its customization sheet).
    public private(set) var navigationGroup: NSToolbarItemGroup?
    public private(set) var viewGroup: NSToolbarItemGroup?
    public private(set) var groupItem: NSMenuToolbarItem?
    public private(set) var shareItem: NSSharingServicePickerToolbarItem?
    public private(set) var editTagsItem: NSToolbarItem?
    public private(set) var actionItem: NSMenuToolbarItem?
    public private(set) var searchItem: NSSearchToolbarItem?
    public private(set) var semanticItem: NSToolbarItemGroup?
    public private(set) var addressItem: NSToolbarItem?

    /// The menus under Back and Forward (press and hold), filled when they open.
    public let backMenu = NSMenu(title: "Back")
    public let forwardMenu = NSMenu(title: "Forward")
    /// The Group button's menu: Sort By, until grouping exists.
    public let sortMenu = NSMenu(title: "Sort By")
    /// The Action button's menu, filled from the window's `actionMenuProvider` when it opens.
    public let actionMenu = NSMenu(title: "Action")

    init(savesConfiguration: Bool, hasSemanticSearch: Bool = false, pathAtBottom: Bool = false) {
        toolbar = NSToolbar(identifier: Self.identifier)
        self.hasSemanticSearch = hasSemanticSearch
        self.pathAtBottom = pathAtBottom
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = savesConfiguration
        for menu in [backMenu, forwardMenu, sortMenu, actionMenu] { menu.delegate = self }
        sortMenu.autoenablesItems = false
        backMenu.autoenablesItems = false
        forwardMenu.autoenablesItems = false
    }

    // MARK: NSToolbarDelegate

    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        ownDefaultItems
    }

    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // (The address bar's item is allowed wherever the path stands: with the path along the foot of the
        // window it is a plain button that puts the keyboard in the bar. Each identifier once.)
        var seen = Set<NSToolbarItem.Identifier>()
        return (ownDefaultItems + [Self.address] + Self.paletteItems + [.flexibleSpace]).filter { seen.insert($0).inserted }
    }

    /// The address bar cannot be dragged out of the toolbar or moved.
    public func toolbarImmovableItemIdentifiers(_ toolbar: NSToolbar) -> Set<NSToolbarItem.Identifier> {
        [Self.address]
    }

    // An item added or taken away in the customization sheet changes who has which room: the toolbar is
    // fitted again once it has placed its items (`fitToolbar` sizes only the default set by Finder's rule).
    public func toolbarWillAddItem(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.owner?.fitSearchField() }
    }

    public func toolbarDidRemoveItem(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.owner?.fitSearchField() }
    }

    public func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                        willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch itemIdentifier {
        case Self.navigation: return makeNavigation(inserted: flag)
        case Self.address: return makeAddress(inserted: flag)
        case Self.viewSwitcher: return makeViewSwitcher(inserted: flag)
        case Self.group: return makeGroup(inserted: flag)
        case Self.share: return makeShare(inserted: flag)
        case Self.editTags: return makeEditTags(inserted: flag)
        case Self.action: return makeAction(inserted: flag)
        case Self.search: return makeSearch(inserted: flag)
        case Self.semanticSearch: return hasSemanticSearch ? makeSemanticSearch(inserted: flag) : nil
        case Self.path: return makePath(inserted: flag)
        default: return Self.buttons[itemIdentifier].map { makeButton(itemIdentifier, $0) }
        }
    }

    /// What one of the plain buttons of Finder's sheet is: Finder's label and tooltip for it, a symbol, and
    /// the window's command it stands for (which also switches it on and off, as it does the menu item).
    struct Button {
        var label: String
        var help: String
        var symbol: String
        var action: Selector
    }

    static let buttons: [NSToolbarItem.Identifier: Button] = [
        delete: Button(label: "Delete", help: "Move the selected items to the Trash", symbol: "trash",
                       action: #selector(BrowserWindowController.moveToTrash(_:))),
        connect: Button(label: "Connect", help: "Connect to a server", symbol: "network",
                        action: #selector(BrowserWindowController.connectToServer(_:))),
        getInfo: Button(label: "Get Info", help: "See information about the selected files and folders", symbol: "info.circle",
                        action: #selector(BrowserWindowController.getInfo(_:))),
        quickLook: Button(label: "Quick Look", help: "Show items with Quick Look or as an instant slideshow", symbol: "eye",
                          action: #selector(BrowserWindowController.quickLookSelection(_:))),
        eject: Button(label: "Eject", help: "Eject disks and unmount servers", symbol: "eject",
                      action: #selector(BrowserWindowController.ejectVolume(_:))),
        newFolder: Button(label: "New Folder", help: "Create a new folder in the current location", symbol: "folder.badge.plus",
                          action: #selector(BrowserWindowController.newFolder(_:))),
        airDrop: Button(label: "AirDrop", help: "Share the selected items using AirDrop", symbol: "dot.radiowaves.left.and.right",
                        action: #selector(BrowserWindowController.airDropSelection(_:))),
        preview: Button(label: "Preview", help: "Show or hide the Preview pane", symbol: "sidebar.right",
                        action: #selector(BrowserWindowController.togglePreviewPane(_:))),
    ]

    private func makeButton(_ identifier: NSToolbarItem.Identifier, _ button: Button) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = button.label
        item.paletteLabel = button.label
        item.toolTip = button.help
        item.image = Self.symbol(button.symbol, button.label)
        item.isBordered = true
        item.target = owner
        item.action = button.action
        return item
    }

    /// Finder's Path button: a menu of the folder shown and the folders around it, nearest first; choosing
    /// one goes there. (The same list as a Command-click on the address bar's icon.)
    public let pathMenu = NSMenu(title: "Path")

    private func makePath(inserted: Bool) -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: Self.path)
        item.label = "Path"
        item.paletteLabel = "Path"
        item.toolTip = "See the location of the current folder"
        item.image = Self.symbol("list.bullet.indent", "Path")
        pathMenu.delegate = self
        item.menu = inserted ? pathMenu : NSMenu(title: "Path")
        return item
    }

    // MARK: Items

    private static func symbol(_ name: String, _ description: String) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: description) ?? NSImage(size: NSSize(width: 16, height: 16))
    }

    private func makeNavigation(inserted: Bool) -> NSToolbarItem {
        let images = [Self.symbol("chevron.left", "back"), Self.symbol("chevron.right", "forward")]
        // Made without labels: with them the pair is 86 points wide, without them 74, next to Finder's 73
        // (measured in hidden windows, 2026-11-26). The images carry the words for VoiceOver.
        let group = NSToolbarItemGroup(itemIdentifier: Self.navigation, images: images, selectionMode: .momentary,
                                       labels: nil, target: owner,
                                       action: #selector(BrowserWindowController.navigationSegmentClicked(_:)))
        group.label = "Back/Forward"
        group.paletteLabel = "Back/Forward"
        group.toolTip = "See folders you viewed previously"
        group.isNavigational = true
        // Always two buttons. Left to itself, the toolbar of a narrow window folded them into one button with
        // a chevron, whose menu was two lines without words: a small grey square. With too little room the
        // view buttons fold (`fitToolbar`), then the last buttons go behind ».
        group.controlRepresentation = .expanded
        // Back and Forward keep the ordinary priority. Ranked high, they would never go behind », but the
        // toolbar then fades its other buttons out and in for about a second after every change of the
        // window's width (measured in pictures 0.6 and 1.6 seconds after each change, 2026-11-25). They stay
        // in view because the window is never narrower than they and the address bar need
        // (`BrowserWindowController.minimumWidth`).
        // Each button is its command, so the toolbar and the Go menu are switched on and off by one rule.
        let actions = [#selector(BrowserWindowController.goBack(_:)), #selector(BrowserWindowController.goForward(_:))]
        for ((subitem, action), title) in zip(zip(group.subitems, actions), ["Back", "Forward"]) {
            subitem.target = owner
            subitem.action = action
            // In the » menu of a narrow window each button is a line with its name (made without labels,
            // the lines would be blank).
            let line = NSMenuItem(title: title, action: action, keyEquivalent: "")
            line.target = owner
            subitem.menuFormRepresentation = line
        }
        // Press and hold on a button lists the places it would go through.
        if let control = group.view as? NSSegmentedControl {
            control.setMenu(backMenu, forSegment: 0)
            control.setMenu(forwardMenu, forSegment: 1)
        }
        if inserted {
            navigationGroup = group
            update()
        }
        return group
    }

    private func makeAddress(inserted: Bool) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: Self.address)
        item.label = "Address"
        item.paletteLabel = "Address"
        // The last thing to leave a window too narrow for everything.
        item.visibilityPriority = .high
        // The one real address bar goes into the toolbar; a copy asked for the customization sheet only
        // stands for it. So does an item asked for while the window has its path along its foot (a saved
        // arrangement of the toolbar, or another window's change, may still name it: `placeAddress`).
        guard inserted, !pathAtBottom, owner?.addressBar.view != nil, addressItem == nil || addressItem?.toolbar == nil else {
            item.image = Self.symbol("folder", "address")
            // (As a button it puts the keyboard in the bar, wherever the bar stands.)
            item.toolTip = "Type a path"
            item.isBordered = true
            item.target = owner
            item.action = #selector(BrowserWindowController.focusAddressBar(_:))
            return item
        }
        attachAddressBar(to: item)
        return item
    }

    /// Puts the window's address bar into its toolbar item.
    private func attachAddressBar(to item: NSToolbarItem) {
        guard let view = owner?.addressBar.view else { return }
        item.image = nil
        item.target = nil
        item.action = nil
        item.isBordered = false
        // The toolbar gives a custom view its own glass capsule (seen in a picture of the real window), so
        // the bar must not draw a second one. Its ring while editing stays.
        view.drawsCapsule = false
        view.translatesAutoresizingMaskIntoConstraints = false
        // Sized by Auto Layout alone: never narrower than `addressMinimumWidth`, and otherwise as wide as the toolbar
        // lets it be (the low-priority width asks for more than any window has).
        if !view.constraints.contains(where: { $0.identifier == "AddressMinimumWidth" }) {
            let minimum = view.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.addressMinimumWidth)
            minimum.identifier = "AddressMinimumWidth"
            let wide = view.widthAnchor.constraint(equalToConstant: 3000)
            wide.identifier = "AddressWide"
            wide.priority = NSLayoutConstraint.Priority(100)
            NSLayoutConstraint.activate([minimum, wide])
            view.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
            view.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        }
        item.view = view
        addressItem = item
    }

    private func makeViewSwitcher(inserted: Bool) -> NSToolbarItem {
        let images = [
            Self.symbol("square.grid.2x2", "icon view"), Self.symbol("list.bullet", "list view"),
            Self.symbol("rectangle.split.3x1", "column view"), Self.symbol("squares.below.rectangle", "gallery view"),
        ]
        let group = NSToolbarItemGroup(itemIdentifier: Self.viewSwitcher, images: images, selectionMode: .selectOne,
                                       labels: ["as Icons", "as List", "as Columns", "as Gallery"], target: owner,
                                       action: #selector(BrowserWindowController.viewSegmentClicked(_:)))
        group.label = "View"
        group.paletteLabel = "View"
        group.toolTip = "Show items as icons, in a list, in columns, or in a gallery"
        // The group picks one value (a view), it is not a row of tabs. macOS 27 can be told so; macOS 26 has
        // no such property and draws a group one way only.
        if #available(macOS 27.0, *) {
            group.role = .valueSelection
        }
        let actions = [
            #selector(BrowserWindowController.viewAsIcons(_:)), #selector(BrowserWindowController.viewAsList(_:)),
            #selector(BrowserWindowController.viewAsColumns(_:)), #selector(BrowserWindowController.viewAsGallery(_:)),
        ]
        for (subitem, action) in zip(group.subitems, actions) {
            subitem.target = owner
            subitem.action = action
        }
        if inserted {
            viewGroup = group
            update()
        }
        return group
    }

    private func makeGroup(inserted: Bool) -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: Self.group)
        item.label = "Group"
        item.paletteLabel = "Group"
        // Finder's button: what to group by, and with Option held what to sort by. The menu is filled
        // when it opens (`fillGroupMenu`).
        item.toolTip = "Change the item grouping (hold down Option to change the sort)"
        item.image = NSImage(systemSymbolName: "square.grid.3x1.below.line.grid.1x2", accessibilityDescription: "Group")
            ?? Self.symbol("arrow.up.arrow.down", "Group")
        item.menu = inserted ? sortMenu : NSMenu(title: "Group By")
        if inserted { groupItem = item }
        return item
    }

    private func makeShare(inserted: Bool) -> NSToolbarItem {
        let item = NSSharingServicePickerToolbarItem(itemIdentifier: Self.share)
        item.label = "Share"
        item.paletteLabel = "Share"
        item.toolTip = "Share the selected items"
        item.delegate = self
        // Switched on and off by hand: the item has nothing a validator could be asked about.
        item.autovalidates = false
        if inserted {
            shareItem = item
            update()
        }
        return item
    }

    private func makeEditTags(inserted: Bool) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: Self.editTags)
        item.label = "Edit Tags"
        item.paletteLabel = "Edit Tags"
        item.toolTip = "Edit Tags"
        item.image = Self.symbol("tag", "Add Tags")
        item.isBordered = true
        item.action = #selector(BrowserWindowController.editTags(_:))
        // Switched on and off with the selection, as Share is.
        item.autovalidates = false
        if inserted {
            editTagsItem = item
            update()
        }
        return item
    }

    private func makeAction(inserted: Bool) -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: Self.action)
        item.label = "Action"
        item.paletteLabel = "Action"
        item.toolTip = "Perform tasks with the selected items"
        // Finder's button is three plain dots with no arrow beside them, in one capsule with Share and Edit
        // Tags (seen in a Finder window, 2026-11-25).
        item.image = Self.symbol("ellipsis", "Action")
        item.showsIndicator = false
        item.menu = inserted ? actionMenu : NSMenu(title: "Action")
        if inserted { actionItem = item }
        return item
    }

    private func makeSearch(inserted: Bool) -> NSToolbarItem {
        let item = NSSearchToolbarItem(itemIdentifier: Self.search)
        item.label = "Search"
        item.paletteLabel = "Search"
        if inserted {
            let field = item.searchField
            // Return (and emptying the field) reports; typing is passed on as it happens through
            // `controlTextDidChange`.
            field.sendsWholeSearchString = true
            // Tokens (suggestions that were chosen) stand in the field's text as attachments.
            field.allowsEditingTextAttributes = true
            field.target = self
            field.action = #selector(searchFieldAction(_:))
            field.delegate = self
            // The field's width follows Finder's rule (`searchFieldWidth`), set by `fitToolbar`.
            // Without it the address bar, which asks for every point there is, leaves the field none and the
            // toolbar folds it into a round button whatever the window's width.
            if !field.constraints.contains(where: { $0.identifier == "SearchFieldWidth" }) {
                let wide = field.widthAnchor.constraint(equalToConstant: 231)
                wide.identifier = "SearchFieldWidth"
                wide.priority = NSLayoutConstraint.Priority(999)
                wide.isActive = true
            }
            searchItem = item
            update()
        }
        return item
    }

    /// The words the search field holds now.
    var searchWords: String { searchItem.map { searchContent(of: $0.searchField).words } ?? "" }

    /// The button right of the search field: searching by meaning, on or off. A button that stays lit is
    /// a group of one that can be selected (a plain toolbar button has no lit state).
    private func makeSemanticSearch(inserted: Bool) -> NSToolbarItem {
        let group = NSToolbarItemGroup(itemIdentifier: Self.semanticSearch, images: [Self.symbol("sparkle.magnifyingglass", "Semantic Search")],
                                       selectionMode: .selectAny, labels: nil, target: owner,
                                       action: #selector(BrowserWindowController.toggleSemanticSearch(_:)))
        group.label = "Semantic Search"
        group.paletteLabel = "Semantic Search"
        group.toolTip = "Semantic Search: find files by what they say or show"
        // Always the one button: a group folded by the toolbar would be a menu of one line.
        group.controlRepresentation = .expanded
        // In the » menu of a narrow window the button is a line with its name, ticked while it is lit
        // (made without a label, the line would be blank).
        if let subitem = group.subitems.first {
            let line = NSMenuItem(title: "Semantic Search", action: #selector(BrowserWindowController.toggleSemanticSearch(_:)), keyEquivalent: "")
            line.target = owner
            subitem.menuFormRepresentation = line
        }
        if inserted {
            semanticItem = group
            update()
        }
        return group
    }

    /// Finder's names for the sort keys (View > Sort By).
    public static func title(of key: SortKey) -> String {
        switch key {
        case .name: return "Name"
        case .kind: return "Kind"
        case .dateLastOpened: return "Date Last Opened"
        case .dateAdded: return "Date Added"
        case .dateModified: return "Date Modified"
        case .dateCreated: return "Date Created"
        case .size: return "Size"
        case .tags: return "Tags"
        case .relevance: return "Relevance"
        }
    }

    // MARK: Keeping the items in line with the window

    /// Brings the buttons in line with the window: Back and Forward, the view shown, Share, the search
    /// text. Called by the window controller after every change.
    func update() {
        guard let owner else { return }
        let state = owner.state
        if let items = navigationGroup?.subitems, items.count == 2 {
            items[0].isEnabled = state.canGoBack
            items[1].isEnabled = state.canGoForward
        }
        if let viewGroup {
            viewGroup.selectedIndex = Self.viewStyles.firstIndex(of: state.viewStyle) ?? -1
            for (index, style) in Self.viewStyles.enumerated() where viewGroup.subitems.indices.contains(index) {
                viewGroup.subitems[index].isEnabled = BrowserWindowController.isAvailable(style)
            }
        }
        shareItem?.isEnabled = !owner.content.selectedItems.isEmpty
        editTagsItem?.isEnabled = !owner.content.selectedItems.isEmpty
        // Lit while what is typed in the search field is looked for by meaning. (A click switches the
        // button by itself first; what it shows is always what the window says.)
        if let semanticItem {
            let lit = owner.searchKindInForce == .semantic
            if semanticItem.isSelected(at: 0) != lit { semanticItem.setSelected(lit, at: 0) }
        }
        if let field = searchItem?.searchField {
            var text = ""
            var tokens: [SearchToken] = []
            if case .search(let searched, _, let filter, _) = state.location {
                text = searched
                tokens = filter?.searchTokens ?? []
            }
            // While the user types (words that wait for the typing to pause), the field is theirs.
            let shown = searchContent(of: field)
            if shown.words != text || shown.tokens != tokens, field.currentEditor() == nil || !owner.isTypingSearch {
                setSearchContent(words: text, tokens: tokens, in: field)
            }
        }
    }

    // MARK: NSMenuDelegate

    public func menuNeedsUpdate(_ menu: NSMenu) {
        guard let owner else { return }
        if menu === backMenu {
            fillHistoryMenu(menu, with: owner.state.history.backList, direction: -1)
        } else if menu === forwardMenu {
            fillHistoryMenu(menu, with: owner.state.history.forwardList, direction: 1)
        } else if menu === sortMenu {
            fillGroupMenu(menu, sorting: optionIsHeld())
        } else if menu === pathMenu {
            menu.removeAllItems()
            guard let provided = owner.addressBar.enclosingFoldersMenu() else { return }
            Self.addTitleRow(to: menu)
            for entry in provided.items {
                provided.removeItem(entry)
                menu.addItem(entry)
            }
        } else if menu === actionMenu {
            menu.removeAllItems()
            guard let provided = owner.actionMenuProvider?() else { return }
            Self.addTitleRow(to: menu)
            for entry in provided.items {
                provided.removeItem(entry)
                menu.addItem(entry)
            }
        }
    }

    /// A toolbar button with a menu is a pull-down button: it takes the menu's first item for its own title
    /// and never shows it. This empty one is there to be taken, in place of the menu's first command.
    private static func addTitleRow(to menu: NSMenu) {
        let title = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        title.isHidden = true
        menu.addItem(title)
    }

    /// Whether the Option key is held, asked when the Group button's menu opens. Tests answer for it.
    var optionIsHeld: () -> Bool = { NSEvent.modifierFlags.contains(.option) }

    /// The Group button's menu, as Finder's: what to group by (None first), the key in use ticked; with
    /// Option held, what to sort by instead.
    func fillGroupMenu(_ menu: NSMenu, sorting: Bool) {
        guard let owner else { return }
        menu.removeAllItems()
        Self.addTitleRow(to: menu)
        func add(_ title: String, _ action: Selector, _ key: String, ticked: Bool) {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = owner
            entry.representedObject = key
            entry.state = ticked ? .on : .off
            menu.addItem(entry)
        }
        if sorting {
            for key in owner.sortKeysOffered {
                add(Self.title(of: key), #selector(BrowserWindowController.sortBy(_:)), key.rawValue, ticked: key == owner.state.sort.key)
            }
        } else {
            for key in owner.groupKeys {
                add(key.title, #selector(BrowserWindowController.groupBy(_:)), key.rawValue, ticked: key == owner.state.group)
                if key == .none { menu.addItem(.separator()) }
            }
        }
    }

    /// Places as a history menu lists them: nearest first, each by its name. The tag is the number of
    /// steps to go: negative for Back.
    private func fillHistoryMenu(_ menu: NSMenu, with entries: [NavigationHistory.Entry], direction: Int) {
        menu.removeAllItems()
        // The plain folder icon (a copy, so that resizing it changes nobody else's image): each folder's
        // own icon would have to be read from disk while the menu opens.
        let folderIcon = NSWorkspace.shared.icon(for: .folder).copy() as? NSImage
        folderIcon?.size = NSSize(width: 16, height: 16)
        for (index, entry) in entries.prefix(Self.historyMenuLimit).enumerated() {
            let item = NSMenuItem(title: PlaceTitle.name(of: entry.location),
                                  action: #selector(BrowserWindowController.goToHistoryItem(_:)), keyEquivalent: "")
            item.target = owner
            item.tag = direction * (index + 1)
            if entry.location.folderURL != nil { item.showPicture(folderIcon) }
            menu.addItem(item)
        }
    }

    // MARK: Share

    public func items(for pickerToolbarItem: NSSharingServicePickerToolbarItem) -> [Any] {
        (owner?.content.selectedItems ?? []).map { $0.url as NSURL }
    }

    // MARK: Search

    @objc private func searchFieldAction(_ sender: NSSearchField) {
        suggestionPanel.hide()
        let content = searchContent(of: sender)
        owner?.searchFieldCommitted(content.words, tokens: content.tokens, leavingField: Self.leavesSearchField(currentEvent()))
    }

    // MARK: Tokens

    /// What the search field holds now: its tokens (suggestions that were chosen) and the words typed.
    func searchContent(of field: NSSearchField) -> (words: String, tokens: [SearchToken]) {
        if let editor = field.currentEditor() as? NSTextView, let storage = editor.textStorage {
            return SearchFieldContent.read(storage)
        }
        return SearchFieldContent.read(field.attributedStringValue)
    }

    /// True while the field's text is being set from here: that change is nobody typing.
    private var isSettingSearchContent = false

    /// Puts tokens and words into the search field. While the field is being typed in, its text is changed
    /// under the insertion point, which goes to the end: the typing goes on (setting the field's value
    /// would end it and leave the keyboard nowhere). The change goes the text view's own way, so that Undo
    /// there stays in step with the text.
    func setSearchContent(words: String, tokens: [SearchToken], in field: NSSearchField) {
        let font = field.font ?? .systemFont(ofSize: NSFont.systemFontSize)
        let text = SearchFieldContent.text(words: words, tokens: tokens, font: font)
        isSettingSearchContent = true
        defer { isSettingSearchContent = false }
        if let editor = field.currentEditor() as? NSTextView, let storage = editor.textStorage {
            let whole = NSRange(location: 0, length: storage.length)
            if editor.shouldChangeText(in: whole, replacementString: text.string) {
                storage.replaceCharacters(in: whole, with: text)
                editor.didChangeText()
            }
            editor.setSelectedRange(NSRange(location: storage.length, length: 0))
            editor.typingAttributes = SearchFieldContent.plain(font)
        } else if tokens.isEmpty {
            field.stringValue = words
        } else {
            field.attributedStringValue = text
        }
    }

    /// The event being handled now, as far as the search field's action needs it: its kind, and for a key
    /// its code (only a key event has one). Tests put their own here.
    var currentEvent: () -> (type: NSEvent.EventType, keyCode: UInt16)? = {
        guard let event = NSApp.currentEvent else { return nil }
        return (event.type, event.type == .keyDown || event.type == .keyUp ? event.keyCode : 0)
    }

    /// True when the event during which the search field sent its action is the user being done with the
    /// field: Return or Enter, Escape, or a click (its clear button). The field also sends its action by
    /// itself a moment after its text changed, which is nobody leaving it: with the words deleted by keys,
    /// the keyboard has to stay where it is for the next words.
    nonisolated static func leavesSearchField(_ event: (type: NSEvent.EventType, keyCode: UInt16)?) -> Bool {
        guard let event else { return false }
        switch event.type {
        case .leftMouseDown, .leftMouseUp: return true
        case .keyDown: return [36, 76, 53].contains(event.keyCode)
        default: return false
        }
    }

    public func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchItem?.searchField, !isSettingSearchContent else { return }
        if let editor = field.currentEditor() as? NSTextView {
            // A picture or a file that was pasted or dropped into the field is no token: it goes.
            if let storage = editor.textStorage, SearchFieldContent.hasStrayAttachments(storage) {
                isSettingSearchContent = true
                let whole = NSRange(location: 0, length: storage.length)
                let kept = NSMutableAttributedString(attributedString: storage)
                SearchFieldContent.removeStrayAttachments(from: kept)
                if editor.shouldChangeText(in: whole, replacementString: kept.string) {
                    storage.replaceCharacters(in: whole, with: kept)
                    editor.didChangeText()
                }
                isSettingSearchContent = false
            }
            // Words that were pasted with a look of their own are written as the field writes.
            let plain = SearchFieldContent.plain(field.font ?? .systemFont(ofSize: NSFont.systemFontSize))
            if let storage = editor.textStorage, storage.length > 0 {
                storage.addAttributes(plain, range: NSRange(location: 0, length: storage.length))
            }
            editor.typingAttributes = plain
        }
        let content = searchContent(of: field)
        owner?.searchFieldTextChanged(content.words, tokens: content.tokens)
        showSuggestions(for: field)
    }

    // MARK: Search suggestions

    /// The list under the search field: what Finder offers for the words typed (the words as a name, kinds,
    /// tags). Down and Up move through it, Return takes the highlighted one, Escape closes it; with nothing
    /// highlighted Return searches for the words as always.
    private(set) lazy var suggestionPanel: SearchSuggestionPanel = {
        let panel = SearchSuggestionPanel()
        panel.onPick = { [weak self] index in self?.takeSuggestion(index) }
        return panel
    }()

    func showSuggestions(for field: NSSearchField) {
        let found = owner?.searchSuggestions(for: searchContent(of: field).words) ?? []
        guard !found.isEmpty, let window = field.window else {
            suggestionPanel.hide()
            return
        }
        suggestionPanel.show(found, under: window.convertToScreen(field.convert(field.bounds, to: nil)), of: window)
    }

    /// A suggestion was chosen: it becomes a token in the field, after the tokens there are, in place of
    /// the words typed, and filters the search from now on (Finder's tokens).
    func takeSuggestion(_ index: Int) {
        guard suggestionPanel.suggestions.indices.contains(index), let field = searchItem?.searchField else { return }
        let suggestion = suggestionPanel.suggestions[index]
        suggestionPanel.hide()
        let tokens = searchContent(of: field).tokens + [suggestion.token]
        setSearchContent(words: "", tokens: tokens, in: field)
        owner?.searchFieldTextChanged("", tokens: tokens)
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchItem?.searchField else { return }
        suggestionPanel.hide()
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === searchItem?.searchField else { return false }
        return searchFieldCommand(commandSelector)
    }

    /// What VoiceOver was last told about the list (it never has the keyboard, so VoiceOver is told the
    /// highlighted suggestion with its heading).
    private(set) var lastSuggestionAnnouncement: String?

    private func announceHighlightedSuggestion() {
        guard let index = suggestionPanel.highlighted, suggestionPanel.suggestions.indices.contains(index),
              let field = searchItem?.searchField else { return }
        let suggestion = suggestionPanel.suggestions[index]
        let words = suggestion.heading + ": " + suggestion.title
        lastSuggestionAnnouncement = words
        NSAccessibility.post(element: field, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// A key command in the search field while the list is up. Returns whether the list took it.
    func searchFieldCommand(_ command: Selector) -> Bool {
        guard !suggestionPanel.suggestions.isEmpty else { return false }
        switch command {
        case #selector(NSResponder.moveDown(_:)):
            suggestionPanel.moveHighlight(by: 1)
            announceHighlightedSuggestion()
            return true
        case #selector(NSResponder.moveUp(_:)):
            // Up from the first suggestion goes back to the words typed.
            if suggestionPanel.highlighted == 0 { suggestionPanel.highlighted = nil } else if suggestionPanel.highlighted != nil { suggestionPanel.moveHighlight(by: -1) }
            announceHighlightedSuggestion()
            return true
        case #selector(NSResponder.insertNewline(_:)):
            guard let index = suggestionPanel.highlighted else { return false }
            takeSuggestion(index)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            suggestionPanel.hide()
            return true
        default:
            return false
        }
    }
}
