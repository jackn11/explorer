import AppKit
import ExplorerCore
import UniformTypeIdentifiers

/// The menus for a right-click in a file view and for the toolbar's Action button: Finder's items, in
/// Finder's order, for the commands that exist. Every item's target is the window, which also decides
/// whether it is enabled.
enum ContextMenus {
    /// A context menu as a view hands it to AppKit: Explorer's own items and nothing appended. While files are
    /// selected AppKit adds the Services that take files to any context menu it shows, and for files those are
    /// Finder's own ("Show in Finder", "Show Info in Finder", "Open"): they send the item back to Finder, beside
    /// Explorer's Open, Show in Enclosing Folder and Get Info. AppKit keeps what it appends out of the menu's own
    /// list of items, so some of them cannot be left out while others stay (tried on macOS 26: no call an app
    /// gets sees them before the menu is on screen); the switch takes them all. Every service is still in
    /// Explorer > Services, which is given the selected files. Every view's `menu(for:)` returns through here
    /// (scripts/check-sources.sh sees to it).
    static func shown(_ menu: NSMenu?) -> NSMenu? {
        menu?.allowsContextMenuPlugIns = false
        return menu
    }

    /// The menu for a right-click on `items`; with none, the menu of the view's background: of `folder` when
    /// one is given (a column of column view that is not the place shown), else of the place shown. In the
    /// folder dialog nothing is opened in another tab or window, and no file is opened at all: a folder's
    /// Open goes into it, in the dialog.
    static func menu(for items: [FileItem], in window: BrowserWindowController, backgroundOf folder: URL? = nil) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = []) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = window
            menu.addItem(item)
            return item
        }
        guard !items.isEmpty else {
            // The commands for the place say which folder they are for (`commandFolder`).
            add("New Folder", #selector(BrowserWindowController.newFolder(_:))).representedObject = folder
            let paste = NSMenuItem(title: "Paste Item", action: #selector(BrowserWindowController.paste(_:)), keyEquivalent: "")
            paste.target = window
            paste.representedObject = folder
            if window.validateUserInterfaceItem(paste) { menu.addItem(paste) }
            menu.addItem(.separator())
            add("Get Info", #selector(BrowserWindowController.getInfo(_:))).representedObject = folder
            menu.addItem(.separator())
            let sort = NSMenu(title: "Sort By")
            for key in window.sortKeysOffered {
                let title = BrowserToolbarController.title(of: key)
                let entry = NSMenuItem(title: title, action: #selector(BrowserWindowController.sortBy(_:)), keyEquivalent: "")
                entry.representedObject = key.rawValue
                entry.target = window
                sort.addItem(entry)
            }
            let sortItem = NSMenuItem(title: "Sort By", action: nil, keyEquivalent: "")
            sortItem.submenu = sort
            // Finder's: Use Groups, then Group By while there are groups, and Sort By.
            _ = add("Use Groups", #selector(BrowserWindowController.toggleGroups(_:)))
            if window.state.group != .none {
                let groupItem = NSMenuItem(title: "Group By", action: nil, keyEquivalent: "")
                groupItem.submenu = MainMenu.groupMenu(target: window, shortcuts: false)
                menu.addItem(groupItem)
            }
            // Icons put by hand: Finder's Clean Up and Clean Up By.
            if window.content.iconPlacement?.isByHand == true {
                _ = add("Clean Up", #selector(BrowserWindowController.cleanUp(_:)))
                let cleanUpBy = NSMenuItem(title: "Clean Up By", action: nil, keyEquivalent: "")
                cleanUpBy.submenu = MainMenu.cleanUpByMenu(target: window, shortcuts: false)
                menu.addItem(cleanUpBy)
            }
            menu.addItem(sortItem)
            return menu
        }
        // Several items of one folder can be gathered into a new one: Finder's first item for them.
        if items.count > 1, BrowserWindowController.commonFolder(of: items.map(\.url)) != nil {
            _ = add("New Folder with Selection (\(items.count) Items)", #selector(BrowserWindowController.newFolderWithSelection(_:)))
            menu.addItem(.separator())
        }
        let onlyFolders = items.allSatisfy(\.isFolder)
        if window.isFolderDialog {
            if onlyFolders { _ = add("Open", #selector(BrowserWindowController.openSelection(_:))) }
        } else if onlyFolders {
            _ = add("Open in New Tab", #selector(BrowserWindowController.openSelectionInNewTab(_:)))
            let inWindow = add("Open in New Window", #selector(BrowserWindowController.openSelectionInNewWindow(_:)), modifiers: [.option])
            inWindow.isAlternate = true
        } else {
            _ = add("Open", #selector(BrowserWindowController.openSelection(_:)))
            let openWith = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
            openWith.submenu = OpenWithMenu.make(for: window)
            menu.addItem(openWith)
            let alwaysOpenWith = NSMenuItem(title: "Always Open With", action: nil, keyEquivalent: "")
            alwaysOpenWith.keyEquivalentModifierMask = [.option]
            alwaysOpenWith.isAlternate = true
            alwaysOpenWith.submenu = OpenWithMenu.make(for: window, always: true)
            menu.addItem(alwaysOpenWith)
        }
        if items.count == 1, items[0].isDirectory, items[0].isPackage {
            _ = add("Show Package Contents", #selector(BrowserWindowController.showPackageContents(_:)))
        }

        menu.addItem(.separator())
        if Paths.isInTrash(window.location.folderURL?.path ?? "") {
            _ = add("Put Back", #selector(BrowserWindowController.putBack(_:)))
        } else {
            add("Move to Trash", #selector(BrowserWindowController.moveToTrash(_:))).showSymbol("trash")
            let deleteNow = add("Delete Immediately…", #selector(BrowserWindowController.deleteImmediately(_:)), modifiers: [.option])
            deleteNow.isAlternate = true
            // (The same symbol, so that the title stays where it is when Option is pressed.)
            deleteNow.showSymbol("trash")
        }
        // Items in iCloud: Finder's next items (N153.3, N153.4), each only where it does something.
        if items.contains(where: BrowserWindowController.canDownload) {
            _ = add("Download Now", #selector(BrowserWindowController.downloadNow(_:)))
        }
        if items.contains(where: BrowserWindowController.canRemoveDownload) {
            let count = items.filter(BrowserWindowController.canRemoveDownload).count
            _ = add(count > 1 ? "Remove Downloads" : "Remove Download", #selector(BrowserWindowController.removeDownload(_:)))
        }
        menu.addItem(.separator())
        _ = add("Get Info", #selector(BrowserWindowController.getInfo(_:)))
        if items.count == 1 {
            _ = add("Rename", #selector(BrowserWindowController.renameSelection(_:)))
        } else if BrowserWindowController.commonFolder(of: items.map(\.url)) != nil {
            _ = add("Rename \(items.count) Items…", #selector(BrowserWindowController.renameSelection(_:)))
        }
        // (Finder's order: Compress before Duplicate.)
        if BrowserWindowController.commonFolder(of: items.map(\.url)) != nil {
            _ = add(BrowserWindowController.compressTitle(items), #selector(BrowserWindowController.compressSelection(_:)))
        }
        _ = add("Duplicate", #selector(BrowserWindowController.duplicateSelection(_:)))
        _ = add("Make Alias", #selector(BrowserWindowController.makeAlias(_:)))
        _ = add("Quick Look", #selector(BrowserWindowController.quickLookSelection(_:)))
        _ = add("Copy", #selector(BrowserWindowController.copy(_:)))
        let pathname = add("Copy as Pathname", #selector(BrowserWindowController.copyPathname(_:)), modifiers: [.option])
        pathname.isAlternate = true
        menu.addItem(.separator())
        // (The system's own item, with its symbol.)
        menu.addItem(NSSharingServicePicker(items: items.map { $0.url as NSURL }).standardShareMenuItem)
        // An item shared through iCloud: Finder's N166.1 and N166.2, the system's own window for it.
        if items.count == 1, let item = items.first, item.cloud?.isShared == true {
            add(item.isDirectory ? "Manage Shared Folder…" : "Manage Shared File…", #selector(BrowserWindowController.manageSharedItem(_:)))
                .showSymbol("person.2")
        }
        menu.addItem(.separator())
        if let tags = TagMenus.paletteItem(in: window) { menu.addItem(tags) }
        add("Tags…", #selector(BrowserWindowController.editTags(_:))).showSymbol("tag")
        // Finder's Quick Actions (N270), with the actions the selection offers, and Customize….
        let actions = window.quickActions
        if !actions.isEmpty {
            let submenu = NSMenu(title: "Quick Actions")
            for action in actions {
                let selector: Selector
                switch action {
                case .rotateLeft: selector = #selector(BrowserWindowController.quickRotateLeft(_:))
                case .markup: selector = #selector(BrowserWindowController.quickMarkup(_:))
                case .createPDF: selector = #selector(BrowserWindowController.quickCreatePDF(_:))
                case .convertImage: selector = #selector(BrowserWindowController.quickConvertImage(_:))
                case .removeBackground: selector = #selector(BrowserWindowController.quickRemoveBackground(_:))
                case .trim: selector = #selector(BrowserWindowController.quickTrim(_:))
                case .addPassword: selector = #selector(BrowserWindowController.quickAddPassword(_:))
                }
                let entry = NSMenuItem(title: action.title, action: selector, keyEquivalent: "")
                entry.showSymbol(action.symbol)
                entry.target = window
                submenu.addItem(entry)
                if action == .rotateLeft {
                    // With Option held it turns to the right, as in Finder.
                    let right = NSMenuItem(title: "Rotate Right", action: #selector(BrowserWindowController.quickRotateRight(_:)), keyEquivalent: "")
                    right.showSymbol("rotate.right")
                    right.target = window
                    right.keyEquivalentModifierMask = [.option]
                    right.isAlternate = true
                    submenu.addItem(right)
                }
            }
            submenu.addItem(.separator())
            let customize = NSMenuItem(title: "Customize…", action: #selector(BrowserWindowController.customizeQuickActions(_:)), keyEquivalent: "")
            customize.target = window
            submenu.addItem(customize)
            menu.addItem(.separator())
            let holder = NSMenuItem(title: "Quick Actions", action: nil, keyEquivalent: "")
            holder.showSymbol("gearshape")
            holder.submenu = submenu
            menu.addItem(holder)
        }
        // Only offered where it leads somewhere (a search result, an item of Recents): the window says.
        let enclosing = NSMenuItem(title: window.shownOriginalCandidate != nil ? "Show Original" : "Show in Enclosing Folder",
                                   action: #selector(BrowserWindowController.showInEnclosingFolder(_:)), keyEquivalent: "")
        enclosing.target = window
        if window.validateUserInterfaceItem(enclosing) {
            menu.addItem(.separator())
            menu.addItem(enclosing)
        }
        return menu
    }
}

/// The Open With submenu, item for item as Finder's: the app that opens the selected files by default, a
/// line, the other apps that can open all of them, a line, then App Store… (for one file) and Other….
/// Filled each time the menu is about to open.
final class OpenWithMenu: NSObject, NSMenuDelegate {
    /// The window whose selection is opened. Nil for the menu bar's copy, which asks the window in front.
    private weak var window: BrowserWindowController?
    /// Always Open With: the app chosen also becomes the file's own from then on.
    private var always = false

    /// A submenu for one window (a context menu), or with `nil` for the menu bar.
    static func make(for window: BrowserWindowController?, always: Bool = false) -> NSMenu {
        let menu = NSMenu(title: always ? "Always Open With" : "Open With")
        let filler = OpenWithMenu()
        filler.window = window
        filler.always = always
        menu.delegate = filler
        // The menu keeps its filler alive.
        objc_setAssociatedObject(menu, &fillerKey, filler, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        // One item, so the submenu's arrow shows before it has ever been opened.
        menu.addItem(NSMenuItem(title: "", action: nil, keyEquivalent: ""))
        return menu
    }

    private nonisolated(unsafe) static var fillerKey: UInt8 = 0

    func menuNeedsUpdate(_ menu: NSMenu) {
        let controller = window ?? (NSApp.mainWindow?.windowController as? BrowserWindowController)
        let files = controller?.content.selectedItems.filter { !$0.isFolder }.map(\.url) ?? []
        let store = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.AppStore")
        menu.items = Self.items(for: Self.applications(for: files), fileCount: files.count, appStore: store, always: always, target: controller)
    }

    /// The submenu's items for `apps`, the apps that open `fileCount` files.
    static func items(for apps: [App], fileCount: Int, appStore: URL?, always: Bool, target: BrowserWindowController?) -> [NSMenuItem] {
        func item(_ title: String, _ action: Selector, _ app: URL?) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = app
            return item
        }
        let openWith = #selector(BrowserWindowController.openSelectionWith(_:))
        var items: [NSMenuItem] = []
        if apps.isEmpty { items.append(NSMenuItem(title: "<None>", action: nil, keyEquivalent: "")) }
        for (index, app) in apps.enumerated() {
            let entry = item(app.name, always ? #selector(BrowserWindowController.alwaysOpenSelectionWith(_:)) : openWith, app.url)
            entry.attributedTitle = title(of: app)
            // (The system's own picture of the app, not a drawn copy: it has the menu's every size and look.)
            let icon = NSWorkspace.shared.icon(forFile: app.url.path)
            icon.size = NSSize(width: 16, height: 16)
            entry.showPicture(icon)
            items.append(entry)
            if index == 0, app.isDefault, apps.count > 1 { items.append(.separator()) }
        }
        guard fileCount > 0 else { return items }
        items.append(.separator())
        // The App Store, given the file, looks for apps that open its kind. It never becomes a file's own app.
        if fileCount == 1, let appStore { items.append(item("App Store…", openWith, appStore)) }
        // Any app, chosen in an Open panel.
        items.append(item("Other…", always ? #selector(BrowserWindowController.alwaysOpenSelectionWithOther(_:))
                                           : #selector(BrowserWindowController.openSelectionWithOther(_:)), nil))
        return items
    }

    /// An app as the submenu writes it: its name, then in grey "(default)" for the app that opens the files
    /// by default, and its version when another app of the same name is listed.
    static func title(of app: App) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = NSApplication.shared.userInterfaceLayoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
        let title = NSMutableAttributedString(string: app.name, attributes: [.foregroundColor: NSColor.labelColor, .paragraphStyle: style])
        let ending = (app.isDefault ? " (default)" : "") + (app.version.map { " (\($0))" } ?? "")
        if !ending.isEmpty {
            title.append(NSAttributedString(string: ending, attributes: [.foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style]))
        }
        return title
    }

    struct App: Equatable {
        let url: URL
        let name: String
        let isDefault: Bool
        /// Set only when another app in the list has the same name: what tells the two apart.
        var version: String?
    }

    /// The apps Launch Services lists for a file, the default one first, the rest by name.
    static func applications(for file: URL) -> [App] { applications(for: [file]) }

    /// The apps that can open every one of `files`, the default one first, the rest by name. For several
    /// files the default is the first app in the system's order for the first file that opens them all.
    static func applications(for files: [URL]) -> [App] {
        guard let first = files.first else { return [] }
        let workspace = NSWorkspace.shared
        // A file of a kind nobody has declared is listed with the apps that open any file.
        func openers(of file: URL) -> [URL] {
            let own = workspace.urlsForApplications(toOpen: file)
            return own.isEmpty ? workspace.urlsForApplications(toOpen: .data) : own
        }
        var urls = openers(of: first)
        for file in files.dropFirst() where !urls.isEmpty {
            let these = Set(openers(of: file))
            urls.removeAll { !these.contains($0) }
        }
        var preferred = urls.first
        if files.count == 1, let own = workspace.urlForApplication(toOpen: first) {
            preferred = own
            if !urls.contains(own) { urls.insert(own, at: 0) }
        }
        let names = urls.map(name(of:))
        // An app's version is read only when another app has its name.
        return listed(zip(urls, names).map { url, name in
            Found(url: url, name: name, version: names.count(where: { $0 == name }) > 1 ? version(of: url) : nil)
        }, preferred: preferred)
    }

    /// An app found for a file, before it is put in its place in the list. Its version is known when another
    /// app found has the same name.
    struct Found {
        let url: URL
        let name: String
        let version: String?
    }

    /// The apps in the submenu's order: `preferred`, then the rest by name, and of two with one name the
    /// newer first. Copies of one app with the same name and version are one entry.
    static func listed(_ found: [Found], preferred: URL?) -> [App] {
        func order(_ a: Found, _ b: Found) -> ComparisonResult {
            let byName = a.name.compare(b.name, options: [.caseInsensitive, .numeric], range: nil, locale: .current)
            if byName != .orderedSame || a.version == b.version { return byName }
            return (b.version ?? "").compare(a.version ?? "", options: .numeric)
        }
        let lead = found.first { $0.url == preferred }
        var kept = lead.map { [$0] } ?? []
        for app in found where !kept.contains(where: { order($0, app) == .orderedSame }) { kept.append(app) }
        let rest = kept.dropFirst(lead == nil ? 0 : 1).sorted { order($0, $1) == .orderedAscending }
        let all = (lead.map { [$0] } ?? []) + rest
        let names = Dictionary(grouping: all, by: \.name).mapValues(\.count)
        return all.map { App(url: $0.url, name: $0.name, isDefault: $0.url == lead?.url, version: names[$0.name, default: 1] > 1 ? $0.version : nil) }
    }

    /// The name an app goes by, in the user's language, without ".app" when the Mac shows file extensions.
    private static func name(of app: URL) -> String {
        let shown = FileManager.default.displayName(atPath: app.path)
        return shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
    }

    private static func version(of app: URL) -> String? {
        Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }
}

extension NSMenuItem {
    /// Puts a picture of a file, a folder or an app beside the title. Since macOS 27 the system leaves such
    /// pictures out of every app's menus but Apple's own, unless the item says that it wants its picture
    /// shown; Finder's menus have them.
    func showPicture(_ picture: NSImage?) {
        image = picture
        if #available(macOS 27.0, *) { preferredImageVisibility = picture == nil ? .automatic : .visible }
    }

    /// Puts one of the system's symbols beside the title, for the few commands Finder's right-click menus
    /// show one for; macOS 27 leaves every other command's out.
    func showSymbol(_ name: String) {
        showPicture(NSImage(systemSymbolName: name, accessibilityDescription: nil))
    }
}
