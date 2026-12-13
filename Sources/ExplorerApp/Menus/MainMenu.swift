import AppKit
import ExplorerCore

/// The menu bar: Finder's menus, in Finder's order and with Finder's shortcuts, for the commands that exist.
///
/// Items carry no target: the window in front (a `BrowserWindowController`) or the app delegate answers
/// through the responder chain, and switches them on, off and ticked in `validateUserInterfaceItem`. Commands
/// that are not built yet are simply not in the menus. Standard selectors are used wherever AppKit has one,
/// so AppKit titles and validates those itself ("Show Sidebar" / "Hide Sidebar", "Show Toolbar" / "Hide
/// Toolbar", "Enter Full Screen").
enum MainMenu {
    static func make() -> NSMenu {
        let bar = NSMenu()
        add(appMenu(), titled: "Explorer", to: bar)
        add(fileMenu(), titled: "File", to: bar)
        add(editMenu(), titled: "Edit", to: bar)
        add(viewMenu(), titled: "View", to: bar)
        add(goMenu(), titled: "Go", to: bar)
        let window = windowMenu()
        add(window, titled: "Window", to: bar)
        NSApplication.shared.windowsMenu = window
        let help = NSMenu(title: "Help")
        add(help, titled: "Help", to: bar)
        NSApplication.shared.helpMenu = help
        return bar
    }

    // MARK: The menus

    private static func appMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(item("About Explorer", #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
        // Not in Finder, which macOS updates. Hidden until the app has something to look for
        // (`AppServices.updates`).
        let updates = item("Check for Updates…", #selector(AppDelegate.checkForUpdates(_:)))
        updates.isHidden = true
        menu.addItem(updates)
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(AppDelegate.showSettings(_:)), ","))
        menu.addItem(.separator())
        // As in the Finder menu; with Option, without the question.
        menu.addItem(item("Empty Trash…", #selector(BrowserWindowController.emptyTrash(_:)), "\u{8}", [.command, .shift]))
        menu.addItem(alternate(item("Empty Trash", #selector(BrowserWindowController.emptyTrashWithoutAsking(_:)), "\u{8}",
                                    [.command, .shift, .option])))
        menu.addItem(.separator())
        let services = NSMenu(title: "Services")
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        servicesItem.submenu = services
        menu.addItem(servicesItem)
        NSApplication.shared.servicesMenu = services
        // The selected files are offered to services that take files (Finder's "Services" for a selection).
        NSApplication.shared.registerServicesMenuSendTypes([.fileURL], returnTypes: [])
        menu.addItem(.separator())
        menu.addItem(item("Hide Explorer", #selector(NSApplication.hide(_:)), "h"))
        menu.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        menu.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Quit Explorer", #selector(NSApplication.terminate(_:)), "q"))
        return menu
    }

    private static func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "File")
        menu.addItem(item("New Explorer Window", #selector(AppDelegate.newWindow(_:)), "n"))
        menu.addItem(item("New Folder", #selector(BrowserWindowController.newFolder(_:)), "n", [.command, .shift]))
        menu.addItem(item("New Folder with Selection", #selector(BrowserWindowController.newFolderWithSelection(_:)), "n", [.command, .control]))
        // No key, as in Finder's live menu.
        menu.addItem(item("New Smart Folder", #selector(BrowserWindowController.newSmartFolder(_:))))
        // Finder offers this in a smart folder's action menu; here it is in the File menu, on while a smart
        // folder is shown.
        menu.addItem(item("Show Search Criteria", #selector(BrowserWindowController.showSearchCriteria(_:))))
        menu.addItem(item("New Tab", #selector(BrowserWindowController.newTab(_:)), "t"))
        menu.addItem(.separator())
        menu.addItem(item("Open", #selector(BrowserWindowController.openSelection(_:)), "o"))
        menu.addItem(alternate(item("Open and Close Window", #selector(BrowserWindowController.openSelectionAndCloseWindow(_:)), "o",
                                    [.command, .option])))
        // Command-Down opens too, as in Finder (a second key for the same command, so hidden).
        menu.addItem(hidden(item("Open", #selector(BrowserWindowController.openSelection(_:)), downArrow)))
        menu.addItem(item("Open in New Tab", #selector(BrowserWindowController.openSelectionInNewTab(_:)), "o", [.command, .control]))
        menu.addItem(item("Open in New Window", #selector(BrowserWindowController.openSelectionInNewWindow(_:))))
        let openWith = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
        openWith.submenu = OpenWithMenu.make(for: nil)
        menu.addItem(openWith)
        // Option: Always Open With, the same apps, each also made the file's own app from then on.
        let alwaysOpenWith = NSMenuItem(title: "Always Open With", action: nil, keyEquivalent: "")
        alwaysOpenWith.keyEquivalentModifierMask = [.option]
        alwaysOpenWith.submenu = OpenWithMenu.make(for: nil, always: true)
        menu.addItem(alternate(alwaysOpenWith))
        menu.addItem(item("Show Package Contents", #selector(BrowserWindowController.showPackageContents(_:))))
        menu.addItem(item("Close Window", #selector(NSWindow.performClose(_:)), "w"))
        menu.addItem(alternate(item("Close All", #selector(AppDelegate.closeAllWindows(_:)), "w", [.command, .option])))
        menu.addItem(.separator())
        menu.addItem(item("Get Info", #selector(BrowserWindowController.getInfo(_:)), "i"))
        // Finder's two alternates of Get Info: the inspector with Option, the summary with Control.
        menu.addItem(alternate(item("Show Inspector", #selector(BrowserWindowController.toggleInspector(_:)), "i", [.command, .option])))
        menu.addItem(alternate(item("Get Summary Info", #selector(BrowserWindowController.getSummaryInfo(_:)), "i", [.command, .control])))
        menu.addItem(item("Rename", #selector(BrowserWindowController.renameSelection(_:))))
        menu.addItem(item("Compress", #selector(BrowserWindowController.compressSelection(_:))))
        menu.addItem(item("Duplicate", #selector(BrowserWindowController.duplicateSelection(_:)), "d"))
        menu.addItem(alternate(item("Duplicate Exactly", #selector(BrowserWindowController.duplicateExactly(_:)), "d",
                                    [.command, .option, .shift])))
        menu.addItem(item("Make Alias", #selector(BrowserWindowController.makeAlias(_:)), "a", [.command, .control]))
        menu.addItem(item("Quick Look", #selector(BrowserWindowController.quickLookSelection(_:)), "y"))
        menu.addItem(alternate(item("Slideshow", #selector(BrowserWindowController.slideshowSelection(_:)), "y", [.command, .option])))
        menu.addItem(item("Print", #selector(BrowserWindowController.printSelection(_:)), "p"))
        menu.addItem(.separator())
        menu.addItem(item("Show in Enclosing Folder", #selector(BrowserWindowController.showInEnclosingFolder(_:)), "r"))
        menu.addItem(item("Add to Sidebar", #selector(BrowserWindowController.addToSidebar(_:)), "t", [.command, .control]))
        menu.addItem(.separator())
        // Finder's row of colour dots for the favourite tags, made anew for the window in front each time
        // the menu opens (`FileMenuTags`); hidden while no window has a selection.
        let tagRow = NSMenuItem(title: "Tags", action: nil, keyEquivalent: "")
        tagRow.identifier = FileMenuTags.rowIdentifier
        tagRow.isHidden = true
        menu.addItem(tagRow)
        menu.delegate = FileMenuTags.shared
        menu.addItem(item("Tags…", #selector(BrowserWindowController.editTags(_:))))
        // Control-1 to Control-7: Finder's favourite tags, on or off; Control-0 takes every tag off.
        for number in 1...7 {
            let entry = hidden(item("Tag \(number)", #selector(BrowserWindowController.toggleFavoriteTag(_:)), "\(number)", [.control]))
            entry.tag = number
            menu.addItem(entry)
        }
        menu.addItem(hidden(item("Remove All Tags", #selector(BrowserWindowController.removeAllTags(_:)), "0", [.control])))
        menu.addItem(.separator())
        // Not in Finder: the selected item goes to the Open dialog another app is waiting in.
        menu.addItem(item("Send to Open or Save Dialog", #selector(BrowserWindowController.sendSelectionToOpenDialog(_:)), "\r"))
        menu.addItem(.separator())
        // In the Trash this item is Put Back, with the same key, as in Finder: the window retitles it and
        // does that.
        menu.addItem(item("Move to Trash", #selector(BrowserWindowController.moveToTrash(_:)), "\u{8}"))
        menu.addItem(alternate(item("Delete Immediately…", #selector(BrowserWindowController.deleteImmediately(_:)), "\u{8}",
                                    [.command, .option])))
        // Not in Finder: the Delete key alone (forward delete; fn-Delete on a Mac keyboard) moves to the
        // Trash too, as in Windows. A second key for the command, so hidden.
        menu.addItem(hidden(item("Move to Trash", #selector(BrowserWindowController.moveToTrashWithDeleteKey(_:)),
                                 String(UnicodeScalar(NSDeleteFunctionKey)!), [])))
        // Titled with the volume ("Eject “Backup”") by the window, as in Finder.
        menu.addItem(item("Eject", #selector(BrowserWindowController.ejectVolume(_:)), "e"))
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(item("Undo", Selector(("undo:")), "z"))
        menu.addItem(item("Redo", Selector(("redo:")), "z", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        // In a text field this is the text's own Copy; in a file view it copies the selected files.
        menu.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        menu.addItem(alternate(item("Copy as Pathname", #selector(BrowserWindowController.copyPathname(_:)), "c", [.command, .option])))
        menu.addItem(alternate(item("Copy as Link", #selector(BrowserWindowController.copyLink(_:)), "c", [.command, .option, .control])))
        // Not in Finder: Option-C (and Control-C) copies the selected file's full path. Second keys for one
        // command, so hidden.
        menu.addItem(hidden(item("Copy Path", #selector(BrowserWindowController.copyFullPath(_:)), "c", [.control])))
        menu.addItem(hidden(item("Copy Path", #selector(BrowserWindowController.copyFullPath(_:)), "c", [.option])))
        menu.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
        menu.addItem(alternate(item("Move Item Here", #selector(BrowserWindowController.moveItemsHere(_:)), "v", [.command, .option])))
        menu.addItem(alternate(item("Paste Exactly", #selector(BrowserWindowController.pasteExactly(_:)), "v",
                                    [.command, .option, .shift])))
        menu.addItem(item("Select All", #selector(NSResponder.selectAll(_:)), "a"))
        menu.addItem(alternate(item("Deselect All", #selector(BrowserWindowController.deselectAll(_:)), "a", [.command, .option])))
        menu.addItem(.separator())
        // Titled Show Clipboard or Hide Clipboard by the app, as in Finder.
        menu.addItem(item("Show Clipboard", #selector(AppDelegate.toggleClipboard(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Search", #selector(BrowserWindowController.focusSearchField(_:)), "f"))
        menu.addItem(item("Search by Name…", #selector(BrowserWindowController.searchByName(_:)), "f", [.command, .control, .shift]))
        return menu
    }

    private static func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        menu.addItem(item("as Icons", #selector(BrowserWindowController.viewAsIcons(_:)), "1"))
        menu.addItem(item("as List", #selector(BrowserWindowController.viewAsList(_:)), "2"))
        menu.addItem(item("as Columns", #selector(BrowserWindowController.viewAsColumns(_:)), "3"))
        menu.addItem(item("as Gallery", #selector(BrowserWindowController.viewAsGallery(_:)), "4"))
        menu.addItem(.separator())
        let sort = NSMenu(title: "Sort By")
        // Finder's two entries for icons put by hand (icon view only), then the keys.
        for (title, mode, shortcut) in [("None", IconPlacementMode.free, "0"), ("Snap to Grid", .grid, "")] {
            let entry = item(title, #selector(BrowserWindowController.arrangeIcons(_:)), shortcut, [.command, .control, .option])
            entry.representedObject = mode.rawValue
            sort.addItem(entry)
        }
        sort.addItem(.separator())
        // Explorer's own, in the menu only while a search by meaning is shown: its best match first.
        let relevance = item(BrowserToolbarController.title(of: .relevance), #selector(BrowserWindowController.sortBy(_:)))
        relevance.representedObject = SortKey.relevance.rawValue
        relevance.isHidden = true
        sort.addItem(relevance)
        for (title, key, shortcut) in sortKeys {
            let entry = item(title, #selector(BrowserWindowController.sortBy(_:)), shortcut, [.command, .control, .option])
            entry.representedObject = key.rawValue
            sort.addItem(entry)
        }
        let sortItem = NSMenuItem(title: "Sort By", action: nil, keyEquivalent: "")
        sortItem.submenu = sort
        // Finder's Clean Up (Clean Up Selection while items are selected) and Clean Up By, for icons put by
        // hand: on Option-Command with the digits Sort By has for the same keys.
        let cleanUp = item("Clean Up", #selector(BrowserWindowController.cleanUp(_:)))
        let cleanUpByItem = NSMenuItem(title: "Clean Up By", action: nil, keyEquivalent: "")
        cleanUpByItem.submenu = cleanUpByMenu(target: nil, shortcuts: true)
        // Finder's Use Groups, and the keys to group by under it (the same digits as Sort By, without
        // Option).
        menu.addItem(item("Use Groups", #selector(BrowserWindowController.toggleGroups(_:)), "0", [.command, .control]))
        let groupItem = NSMenuItem(title: "Group By", action: nil, keyEquivalent: "")
        groupItem.submenu = groupMenu(target: nil, shortcuts: true)
        menu.addItem(groupItem)
        menu.addItem(sortItem)
        menu.addItem(cleanUp)
        menu.addItem(cleanUpByItem)
        menu.addItem(.separator())
        menu.addItem(item("Show Tab Bar", #selector(NSWindow.toggleTabBar(_:)), "t", [.command, .shift]))
        menu.addItem(item("Show All Tabs", #selector(NSWindow.toggleTabOverview(_:)), "\\", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("Show Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]))
        menu.addItem(item("Show Preview", #selector(BrowserWindowController.togglePreviewPane(_:)), "p", [.command, .shift]))
        menu.addItem(item("Show Preview Options", #selector(BrowserWindowController.togglePreviewOptions(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Hide Toolbar", #selector(NSWindow.toggleToolbarShown(_:)), "t", [.command, .option]))
        menu.addItem(item("Show Path Bar", #selector(BrowserWindowController.togglePathBar(_:)), "p", [.command, .option]))
        menu.addItem(item("Show Status Bar", #selector(BrowserWindowController.toggleStatusBar(_:)), "/"))
        menu.addItem(.separator())
        menu.addItem(item("Customize Toolbar…", #selector(NSWindow.runToolbarCustomizationPalette(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Show View Options", #selector(BrowserWindowController.toggleViewOptions(_:)), "j"))
        menu.addItem(.separator())
        // Finder has these two keys without showing the items; they act on icon view.
        menu.addItem(hidden(item("Increase Icon Size", #selector(IconViewController.increaseIconSize(_:)), "+")))
        menu.addItem(hidden(item("Decrease Icon Size", #selector(IconViewController.decreaseIconSize(_:)), "-")))
        // Explorer's own switch; Finder has the key but no menu item.
        menu.addItem(item("Show Hidden Files", #selector(BrowserWindowController.toggleHiddenFiles(_:)), ".", [.command, .shift]))
        // "Enter Full Screen" is added here by AppKit itself, with the system's own shortcut.
        return menu
    }

    private static func goMenu() -> NSMenu {
        let menu = NSMenu(title: "Go")
        menu.addItem(item("Back", #selector(BrowserWindowController.goBack(_:)), "["))
        menu.addItem(item("Forward", #selector(BrowserWindowController.goForward(_:)), "]"))
        menu.addItem(item("Enclosing Folder", #selector(BrowserWindowController.goToEnclosingFolder(_:)), upArrow))
        menu.addItem(alternate(item("Enclosing Folder in New Window", #selector(BrowserWindowController.goToEnclosingFolderInNewWindow(_:)),
                                    upArrow, [.command, .control])))
        // Finder has this key without a title of its own in the menu: the folder opens in a new window and
        // this one closes.
        menu.addItem(hidden(item("Enclosing Folder and Close Window", #selector(BrowserWindowController.goToEnclosingFolderClosingWindow(_:)),
                                 upArrow, [.command, .option])))
        menu.addItem(.separator())
        menu.addItem(item("Recents", #selector(BrowserWindowController.goToRecents(_:)), "f", [.command, .shift]))
        menu.addItem(item("Documents", #selector(BrowserWindowController.goToDocuments(_:)), "o", [.command, .shift]))
        menu.addItem(item("Desktop", #selector(BrowserWindowController.goToDesktop(_:)), "d", [.command, .shift]))
        menu.addItem(item("Downloads", #selector(BrowserWindowController.goToDownloads(_:)), "l", [.command, .option]))
        menu.addItem(item("Home", #selector(BrowserWindowController.goHome(_:)), "h", [.command, .shift]))
        // Finder shows Library only while Option is held, and gives it no shortcut; here it is always there.
        menu.addItem(item("Library", #selector(BrowserWindowController.goToLibrary(_:))))
        menu.addItem(item("Computer", #selector(BrowserWindowController.goToComputer(_:)), "c", [.command, .shift]))
        menu.addItem(item("AirDrop", #selector(BrowserWindowController.goToAirDrop(_:)), "r", [.command, .shift]))
        menu.addItem(item("Network", #selector(BrowserWindowController.goToNetwork(_:)), "k", [.command, .shift]))
        menu.addItem(item("iCloud Drive", #selector(BrowserWindowController.goToICloudDrive(_:)), "i", [.command, .shift]))
        menu.addItem(item("Shared", #selector(BrowserWindowController.goToShared(_:)), "s", [.command, .shift]))
        menu.addItem(item("Applications", #selector(BrowserWindowController.goToApplications(_:)), "a", [.command, .shift]))
        menu.addItem(item("Utilities", #selector(BrowserWindowController.goToUtilities(_:)), "u", [.command, .shift]))
        menu.addItem(.separator())
        // Filled each time it opens (`RecentFoldersMenu`, attached by the app delegate).
        let recent = NSMenuItem(title: "Recent Folders", action: nil, keyEquivalent: "")
        let recentMenu = NSMenu(title: "Recent Folders")
        recentMenu.identifier = RecentFoldersMenu.menuIdentifier
        recentMenu.addItem(NSMenuItem(title: "Clear Menu", action: nil, keyEquivalent: ""))
        recent.submenu = recentMenu
        menu.addItem(recent)
        menu.addItem(.separator())
        menu.addItem(item("Go to Folder…", #selector(BrowserWindowController.focusAddressBar(_:)), "g", [.command, .shift]))
        // The same command on Command-L and on Control-D. "d" is the letter, so the key follows the
        // keyboard layout in use.
        menu.addItem(hidden(item("Go to Folder…", #selector(BrowserWindowController.focusAddressBar(_:)), "l")))
        menu.addItem(hidden(item("Go to Folder…", #selector(BrowserWindowController.focusAddressBar(_:)), "d", [.control])))
        menu.addItem(item("Connect to Server…", #selector(BrowserWindowController.connectToServer(_:)), "k"))
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        menu.addItem(alternate(item("Minimize All", #selector(NSApplication.miniaturizeAll(_:)), "m", [.command, .option])))
        menu.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        menu.addItem(.separator())
        // AppKit adds the tab commands (Show Previous Tab, Show Next Tab, Move Tab to New Window, Merge
        // All Windows) and the list of windows to this menu itself.
        menu.addItem(item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Show Progress Window", #selector(BrowserWindowController.showProgressWindow(_:))))
        return menu
    }

    // MARK: Pieces

    /// Finder's Sort By list, with its Control-Option-Command shortcuts.
    /// Finder's Clean Up By list: Name, Kind, Date Modified, Date Created, Size, Tags.
    static let cleanUpKeys: [SortKey] = [.name, .kind, .dateModified, .dateCreated, .size, .tags]

    static func cleanUpByMenu(target: AnyObject?, shortcuts: Bool) -> NSMenu {
        let menu = NSMenu(title: "Clean Up By")
        for key in cleanUpKeys {
            let entry = sortKeys.first { $0.key == key }
            let made = item(entry?.title ?? key.rawValue, #selector(BrowserWindowController.cleanUpBy(_:)), shortcuts ? (entry?.shortcut ?? "") : "",
                            [.command, .option])
            made.representedObject = key.rawValue
            made.target = target
            menu.addItem(made)
        }
        return menu
    }

    /// Finder's Group By list: None, then the keys. With `shortcuts`, Control-Command and the digit Sort By
    /// has for the same key.
    static func groupMenu(target: AnyObject?, shortcuts: Bool) -> NSMenu {
        let menu = NSMenu(title: "Group By")
        for key in GroupKey.allCases {
            let digit = shortcuts ? (sortKeys.first { $0.key.rawValue == key.rawValue }?.shortcut ?? "") : ""
            let entry = item(key.title, #selector(BrowserWindowController.groupBy(_:)), digit, [.command, .control])
            entry.representedObject = key.rawValue
            entry.target = target
            menu.addItem(entry)
            if key == .none { menu.addItem(.separator()) }
        }
        return menu
    }

    static let sortKeys: [(title: String, key: SortKey, shortcut: String)] = [
        ("Name", .name, "1"), ("Kind", .kind, "2"), ("Date Last Opened", .dateLastOpened, "3"),
        ("Date Added", .dateAdded, "4"), ("Date Modified", .dateModified, "5"), ("Date Created", .dateCreated, ""),
        ("Size", .size, "6"), ("Tags", .tags, "7"),
    ]

    private static let upArrow = String(UnicodeScalar(NSUpArrowFunctionKey)!)
    private static let downArrow = String(UnicodeScalar(NSDownArrowFunctionKey)!)

    static func item(_ title: String, _ action: Selector, _ key: String = "",
                     _ modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
        return item
    }

    /// A second key for a command that already has an item: not shown, but its key works.
    private static func hidden(_ item: NSMenuItem) -> NSMenuItem {
        item.isHidden = true
        item.allowsKeyEquivalentWhenHidden = true
        return item
    }

    /// Shown in place of the item above it while its modifier keys are held (Finder's Option items).
    private static func alternate(_ item: NSMenuItem) -> NSMenuItem {
        item.isAlternate = true
        return item
    }

    private static func add(_ menu: NSMenu, titled title: String, to bar: NSMenu) {
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = menu
        bar.addItem(holder)
    }
}
