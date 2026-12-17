import AppKit
import ExplorerCore
import ExplorerSearch
import ExplorerSystem
import Quartz

/// One browser window, which is also one tab: the toolbar with the address bar, the sidebar, the file
/// view, the preview pane and the path and status bars, around one `BrowserState`.
///
/// The parts (file view, sidebar, preview, Quick Look) come from `services.components` and are reached only
/// through the protocols in `BrowserContracts.swift`. The commands a menu calls are in
/// `BrowserWindowController+Actions.swift`, what opening an item means in `…+Opening.swift`.
public final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSUserInterfaceValidations,
    AddressBarDelegate, BrowserContentDelegate, SidebarComponentDelegate, QuickLookSource {
    /// Windows with this identifier can be tabs of one another.
    public static let tabbingIdentifier = "ExplorerBrowser"
    /// Scrolling with the wheel's button (set once the window exists).
    private(set) var wheelScroller: WheelButtonScroller?
    /// The sidebar can be dragged between these widths; the preview pane between Finder's 200 and 600.
    static let sidebarWidths: ClosedRange<CGFloat> = 150...400
    static let minimumWidth: CGFloat = 580
    static let minimumHeight: CGFloat = 252
    /// The size every new window opens at: 814 by 471 points. A window that comes back from the session keeps
    /// the size it was saved with.
    static let defaultWindowSize = NSSize(width: 814, height: 471)
    static let previewWidths: ClosedRange<CGFloat> = 200...600

    /// What a controller is: a browser window (and tab), or the window of the folder dialog
    /// (`FolderDialog`), which has the sidebar and the file view but no toolbar, bars or tabs.
    public enum Form: Sendable {
        case window
        case folderDialog
    }

    public let services: AppServices
    public let places: SystemPlaces
    /// What this controller is.
    public let form: Form
    /// True in the folder dialog's window.
    public var isFolderDialog: Bool { form == .folderDialog }
    /// The dialog whose window this is, in the folder dialog.
    weak var folderDialog: FolderDialog?
    /// What this tab shows and how.
    public let state: BrowserState
    public let addressBar: AddressBarController
    /// The file view shown now (another one takes its place when the view style changes).
    public private(set) var content: any BrowserContentView
    public let sidebar: any SidebarComponent
    public let preview: any PreviewComponent
    /// Drives the system's Quick Look panel for this window. Made once the window exists, because the
    /// window is what it asks for the items.
    public private(set) lazy var quickLook: any QuickLookComponent = services.components.makeQuickLook(for: self, services: services)
    public let toolbarController: BrowserToolbarController
    public let pathBar: PathBarController
    /// The strip along the foot of the window that holds the address bar while Explorer's setting puts the
    /// path there (`applyAddressPlacement`).
    public let addressAccessory = AddressBarAccessoryController()
    /// True while the address bar stands along the foot of the window.
    public private(set) var pathIsAtBottom = false
    /// Finder's path bar inside that strip: the folders on the way, each to be clicked, shown in place of
    /// the path as text for as long as the folders key is held (`foldersKeyChanged`).
    public let folderBar: PathBarController
    /// The switch to the folders waiting for the key to have been held a moment; tests wait for it.
    private(set) var foldersSwitch: Task<Void, Never>?
    /// How long the key is held before the strip shows the folders: long enough that a shortcut pressed
    /// with it (Option-C, Control-D) does not flick the strip to the folders and back.
    var foldersDelay: Duration = .milliseconds(200)
    /// While the folders show, the keys held are asked of the system this often (`watchFoldersKey`).
    var foldersWatchInterval: TimeInterval = 0.2
    private var foldersWatch: Timer?
    /// True from the key having been held long enough until it is let go: the strip shows the folders for
    /// as long, whenever there are folders to show.
    private(set) var wantsFolders = false
    public let statusBar: StatusBarController

    /// The menu for a right-click on these items (none: the background of the file view, of the folder given
    /// when it is not the place shown: a column of column view). Set by the menu builder; nil shows no menu.
    public var contextMenuProvider: (([FileItem], URL?) -> NSMenu?)?
    /// Builds the toolbar's Action menu each time it opens.
    public var actionMenuProvider: (() -> NSMenu?)?
    /// Hears every change of the search field's text as it is typed (for results while typing).
    public var onSearchTextChange: ((String) -> Void)?
    /// Finder's "When performing a search" setting, read each time a search starts.
    public var initialSearchScope: () -> SearchScope = { .thisMac }
    /// The choice of places for a search (the scope bar's "Other…") under way, if any; tests wait for it.
    private(set) var searchPlacesChoice: Task<Void, Never>?
    /// A smart folder being turned into a search that can be changed (Show Search Criteria); tests wait for it.
    var searchCriteriaLoad: Task<Void, Never>?
    /// Hears every place the user asked for (for the Go menu's Recent Folders).
    public var onExplicitNavigation: ((Location) -> Void)?
    /// The rule of the folder shown that put the window in its view ("Always open in … view"), and the view
    /// the window had before (`applyFolderViewRule`).
    var folderViewInForce: FolderViewInForce?
    /// While the window shows a place in the place's own view (Recents): the view the window had before,
    /// which it has again at the place shown next (`applyFolderViewRule`).
    var viewBeforeViewOfItsOwn: ViewStyle?
    /// True while a place's remembered order and grouping are being put on: those are not choices to
    /// remember (`applyViewMemory`).
    var appliesViewMemory = false
    /// The place whose order and grouping were put on last: a folder that is renamed or moved takes its
    /// record along.
    var viewMemoryPlace: Location?
    /// The Convert Image under way; tests wait for it.
    var convertTask: Task<Void, Never>?
    /// True while Option is held in a window that keeps its path bar hidden: the bar shows for that long,
    /// as in Finder (`modifiersChanged`).
    var peeksAtPathBar = false {
        didSet {
            // (At once, without the slide of the menu's switch: Finder's bar is there while the key is.)
            if peeksAtPathBar != oldValue, !isClosed { showPathBarAsWanted(animated: false) }
        }
    }

    /// Makes new tabs and windows for this one. Without it a folder meant for another tab is shown here.
    weak var manager: WindowManager?
    /// The change to files this window asked for last (a rename, a new folder); tests wait for it.
    var fileChange: Task<Void, Never>?
    /// The change to names this window asked for last (a rename, a new folder). The folder dialog waits for
    /// it before it answers, and for no other change to files: a copy can take minutes.
    var nameChange: Task<Void, Never>?
    /// Typing in this window's text fields is undone by this list, never by the list of file changes.
    private let textUndoManager = UndoManager()
    /// Called once when the window has closed.
    var onClose: ((BrowserWindowController) -> Void)?

    let split = BrowserSplitViewController()
    let container = ContentContainerViewController()
    let sidebarItem: NSSplitViewItem
    let contentItem: NSSplitViewItem
    let previewItem: NSSplitViewItem
    /// The bar under the toolbar that says where a search looks; in the window only while a search is shown.
    let scopeBar = SearchScopeBarController()
    private var scopeBarIsInstalled = false
    /// The folder the search being shown started in, when it started in one.
    var searchOrigin: URL?
    /// The search that starts when typing in the search field pauses.
    private var pendingSearch: Task<Void, Never>?
    /// True while words typed in the search field wait for the typing to pause: the field is the user's.
    var isTypingSearch: Bool { pendingSearch != nil }
    /// The tokens in the search field: suggestions that were chosen there (Finder's tokens). They filter the
    /// search together with the criteria rows, and the place being shown carries them.
    private(set) var searchTokens: [SearchToken] = []
    /// The criteria rows' change waiting for typing in a row to pause.
    private var pendingCriteria: Task<Void, Never>?
    /// While a search by meaning is shown: what its index holds, as last heard; who hears it; the search
    /// whose matches were listed last, and whether even the best of them was far from what was asked.
    private(set) var semanticStatus: SemanticIndexStatus?
    private(set) var semanticListening: Task<Void, Never>?
    private var semanticPlace: Location?
    private(set) var bestMatchIsFar = false
    /// How long typing must pause before a search starts (results appear as you type, without a query
    /// for every key).
    var searchDelay: Duration = .milliseconds(300)
    /// Raised whenever the place changes, so that a name read for an older place is dropped.
    private var titleGeneration = 0
    /// False while the window is being put together: the panes' first widths are not the user's choice.
    private var tracksPaneWidths = false
    private var isClosed = false

    /// Where the window goes back to when a drag that sprang a place open in it ends without a drop here.
    let springBack = SpringBack()

    /// The place shown.
    public var location: Location { state.location }
    public var history: NavigationHistory { state.history }
    public var viewStyle: ViewStyle { state.viewStyle }

    // MARK: Putting the window together

    /// - Parameters:
    ///   - state: what the tab starts out showing. A new tab makes one from the settings
    ///     (`init(services:location:)`); a restored session passes the saved one.
    ///   - places: the user's standard folders and the few disk reads the window needs.
    ///   - dialogBars: for the folder dialog's window, the row above the file view and the row below it
    ///     (`FolderDialog`); nil for a browser window.
    public init(services: AppServices, state: BrowserState, places: SystemPlaces = .system(),
                dialogBars: (top: NSView, foot: NSView)? = nil) {
        self.services = services
        self.places = places
        self.state = state
        form = dialogBars == nil ? .window : .folderDialog
        // A view that is not built yet (Finder's own choice may be icons or gallery) is shown as a list.
        if !Self.isAvailable(state.viewStyle) { state.setViewStyle(.list) }
        let settings = services.settings.current
        addressBar = AddressBarController(feedback: services.feedback)
        content = Self.makeContent(for: state.location, style: state.viewStyle, services: services)
        sidebar = services.components.makeSidebar(services: services)
        preview = services.components.makePreview(services: services)
        // (The dialog has no toolbar: its controller is made, but never put in the window.)
        toolbarController = BrowserToolbarController(savesConfiguration: dialogBars == nil && services.savesInterfaceState,
                                                     hasSemanticSearch: services.semanticSearch != nil,
                                                     pathAtBottom: dialogBars != nil || settings.showsPathAtBottom)
        pathBar = PathBarController(places: places, icons: services.icons)
        folderBar = PathBarController(places: places, icons: services.icons)
        statusBar = StatusBarController(places: places)
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar.viewController)
        if let dialogBars {
            contentItem = NSSplitViewItem(viewController: DialogContentViewController(content: container, top: dialogBars.top, foot: dialogBars.foot))
        } else {
            contentItem = NSSplitViewItem(viewController: container)
        }
        previewItem = NSSplitViewItem(inspectorWithViewController: preview.viewController)

        let window = ExplorerWindow(contentRect: NSRect(origin: .zero, size: dialogBars == nil ? Self.defaultWindowSize : FolderDialog.defaultSize),
                                    styleMask: dialogBars == nil ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
                                        : [.titled, .closable, .resizable, .fullSizeContentView],
                                    backing: .buffered, defer: true)
        super.init(window: window)
        window.keyCommand = { [weak self] event in self?.windowKey(event) ?? false }
        // The wheel's button scrolls what is under the pointer, up and down and sideways.
        let wheelScroller = WheelButtonScroller(window: window)
        self.wheelScroller = wheelScroller
        window.pointerCommand = { [weak self, weak wheelScroller] event in
            (self?.foldersClick(event) ?? false) || (wheelScroller?.handle(event) ?? false)
        }

        // The title is set (Mission Control, the Window menu and tabs show it) but not drawn: the address
        // bar stands where Finder shows the folder's name.
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        // Explorer keeps its own record of windows and tabs (Session/): AppKit's can be discarded at quit.
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        if dialogBars == nil {
            window.tabbingMode = .automatic
            window.tabbingIdentifier = Self.tabbingIdentifier
            // Wide enough for Back and Forward, the address bar at its least, the » button and Search beside a
            // sidebar of the usual width (574 points, measured in pictures of the window at every width).
            // As low as Finder lets a window be made (252 points, read from a Finder window in column view).
            window.minSize = NSSize(width: Self.minimumWidth, height: Self.minimumHeight)
        } else {
            // A dialog: never a tab, not in the Window menu, no title bar drawn and no window buttons (as a
            // sheet it has no title bar at all). It can still be closed (Close Window), which cancels it.
            window.tabbingMode = .disallowed
            window.isExcludedFromWindowsMenu = true
            window.titlebarAppearsTransparent = true
            for kind: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(kind)?.isHidden = true
            }
            window.minSize = FolderDialog.minimumSize
        }
        window.delegate = self

        sidebarItem.minimumThickness = Self.sidebarWidths.lowerBound
        sidebarItem.maximumThickness = Self.sidebarWidths.upperBound
        sidebarItem.canCollapse = true
        // (The dialog always starts with its sidebar.)
        sidebarItem.isCollapsed = dialogBars == nil && !settings.showsSidebar
        contentItem.minimumThickness = 200
        // The file view runs on under the sidebar, which floats over it, and is told where the sidebar
        // covers it (its safe area): Finder's columns slide under the sidebar's glass when they scroll
        // (seen pixel by pixel, 2026-11-26). Each view keeps to the uncovered part but the column strip.
        // In the dialog the rows above and below the files start where the sidebar ends, and so do the files.
        contentItem.automaticallyAdjustsSafeAreaInsets = dialogBars == nil
        // An inspector is 270 points and fixed by default; Finder's preview pane can be dragged.
        previewItem.minimumThickness = Self.previewWidths.lowerBound
        previewItem.maximumThickness = Self.previewWidths.upperBound
        previewItem.canCollapse = true
        previewItem.isCollapsed = dialogBars != nil || !Self.showsPreviewPane(in: state.viewStyle, settings: settings)
        preview.setGalleryForm(state.viewStyle == .gallery)
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(contentItem)
        split.addSplitViewItem(previewItem)
        // (A window takes the size of the view of the controller it is given: the dialog keeps its own.)
        split.view.frame = NSRect(origin: .zero, size: dialogBars == nil ? NSSize(width: 980, height: 620) : FolderDialog.defaultSize)
        window.contentViewController = split

        // Finder's arrangement: the path bar above the status bar, both under the file view only. The
        // strip for the address bar stands in the path bar's place (only one of the two is ever shown).
        // The dialog has none of them: its own rows say where it is.
        if dialogBars == nil {
            contentItem.addBottomAlignedAccessoryViewController(pathBar)
            contentItem.addBottomAlignedAccessoryViewController(addressAccessory)
            contentItem.addBottomAlignedAccessoryViewController(statusBar)
        }
        pathBar.isHidden = dialogBars != nil || !settings.showsPathBar || settings.showsPathAtBottom
        addressAccessory.isHidden = dialogBars != nil || !settings.showsPathAtBottom
        statusBar.isHidden = dialogBars != nil || !settings.showsStatusBar

        adopt(content)
        content.sort = state.sort
        content.showsHidden = state.showsHidden
        content.group = state.group
        container.show(content.viewController)

        if dialogBars == nil {
            toolbarController.owner = self
            window.toolbar = toolbarController.toolbar
            if services.savesInterfaceState {
                window.center()
                window.setFrameAutosaveName("ExplorerBrowserWindow")
            }
            // The path stands in the toolbar, or along the foot of the window, as Explorer's setting says.
            applyAddressPlacement()
        }
        addressBar.delegate = self
        // Places typed by name, and the folders opened last for an empty field.
        addressBar.placeFolder = { [weak self] place in self?.folder(of: place) }
        addressBar.recentFolders = { [weak self] in self?.manager?.recentFolders() ?? [] }
        sidebar.delegate = self
        springBack.windowFrame = { [weak self] in self?.window?.frame }
        springBack.goBack = { [weak self] location in self?.open(location) }
        pathBar.onChoose = { [weak self] url in self?.open(.folder(url)) }
        pathBar.onDrop = { [weak self] urls, folder, action in self?.carryOutDrop(urls, into: folder, action: action) }
        pathBar.onMenu = { [weak self] url, isFolder in self?.pathBarMenu(for: url, isFolder: isFolder) }
        // The same bar inside the address strip, for as long as its key is held.
        addressAccessory.install(folders: folderBar)
        folderBar.onChoose = { [weak self] url in self?.open(.folder(url)) }
        folderBar.onDrop = { [weak self] urls, folder, action in self?.carryOutDrop(urls, into: folder, action: action) }
        folderBar.onMenu = { [weak self] url, isFolder in self?.pathBarMenu(for: url, isFolder: isFolder) }
        folderBar.pathControl.controlClickIsAClick = true
        // The status bar's slider sizes the icons of icon view, as Finder's does: the place's own size from
        // then on, as one set in View Options is.
        statusBar.onIconSize = { [weak self] size in
            self?.changeViewOption("iconViewIconSize") { $0.iconViewIconSize = size }
        }
        showIconSizeInStatusBar()
        window.modifiersChanged = { [weak self] flags in self?.modifiersChanged(flags) }
        scopeBar.onChoose = { [weak self] area in self?.searchIn(area) }
        scopeBar.onChooseOther = { [weak self] in self?.chooseSearchPlaces() }
        scopeBar.onCriteriaChange = { [weak self] criterion in self?.searchCriteriaChanged(criterion) }
        scopeBar.onSave = { [weak self] in self?.saveSearch() }
        scopeBar.onChooseKind = { [weak self] kind in self?.searchWith(kind) }
        scopeBar.onChooseFolders = { [weak self] in
            guard let self else { return }
            SemanticFoldersWindowController.show(services: self.services)
        }
        // The attributes taken from "Other…" stay in the rows' pop-up, for every window and the next launch.
        scopeBar.criteria.menuAttributes = services.settings.current.searchMenuAttributes
        scopeBar.criteria.onMenuChange = { [weak self] menu in self?.services.settings.update { $0.searchMenuAttributes = menu } }
        scopeBar.criteria.onOther = { [weak self] row in self?.chooseSearchAttribute(forRow: row) }
        split.onSidebarToggled = { [weak self] shown in
            self?.services.settings.update { $0.showsSidebar = shown }
        }
        split.onInspectorToggled = { [weak self] shown in self?.previewPaneToggled(shown: shown) }
        state.observe { [weak self] change in self?.stateChanged(change) }
        services.settings.observe(self) { [weak self] settings in self?.settingsChanged(settings) }
        NotificationCenter.default.addObserver(self, selector: #selector(splitViewResized(_:)),
                                               name: NSSplitView.didResizeSubviewsNotification, object: split.splitView)

        _ = quickLook
        content.show(state.location, selecting: state.selection)
        placeChanged()
        applyPaneWidths()
        tracksPaneWidths = true
        // A window opened on a folder that always opens in a view of its own shows it in that view, and
        // one opened on Recents in Recents' own. (The dialog stays in the view it is in.)
        if dialogBars == nil { applyFolderViewRule(atStart: true) }
        // And in the order and the grouping remembered for the place.
        applyViewMemoryAtStart()
        viewMemoryPlace = state.location
    }

    /// A tab that starts at a place, shown the way the settings say new windows are.
    public convenience init(services: AppServices, location: Location, places: SystemPlaces = .system()) {
        let settings = services.settings.current
        let state = BrowserState(location: location, viewStyle: settings.viewStyle,
                                 sort: SortRule(key: .name, foldersFirst: settings.keepsFoldersOnTop),
                                 showsHidden: settings.showsHiddenFiles)
        self.init(services: services, state: state, places: places)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Showing places

    /// Shows a place the user asked for (a double-click, the address bar, the sidebar, a Go command): one
    /// step is added to the history. Asking for the place already shown only selects `urls`.
    public func open(_ location: Location, selecting urls: [URL] = []) {
        if !state.go(to: location, selecting: urls, as: .explicit), !urls.isEmpty {
            content.select(urls)
        }
    }

    private func stateChanged(_ change: BrowserState.Change) {
        switch change {
        case .location(let move, let selecting):
            // A folder that always opens in a view of its own (View Options) is shown in it.
            if move == .explicit || move == .history, !isFolderDialog { applyFolderViewRule() }
            // Every place has an order and a grouping of its own, remembered as Finder remembers them:
            // going to a place puts its own on.
            if move == .explicit || move == .history { applyViewMemory() }
            // The same words found the other way (Spotlight's, or by meaning) are another kind of place,
            // with an order of its own: a search by meaning lists the best match first.
            let otherKind = move == .relocated && viewMemoryPlace?.searchKind != state.location.searchKind
            viewMemoryPlaceChanged(relocated: move == .relocated)
            if otherKind { applyViewMemory() }
            if content.sort != state.sort { content.sort = state.sort }
            // AirDrop and Network have pages of their own: going there or leaving swaps the view.
            if Self.page(of: content) != Self.page(for: state.location) {
                replaceContentView(selecting: selecting)
                placeChanged()
                if move == .explicit { onExplicitNavigation?(state.location) }
                break
            }
            switch move {
            case .explicit, .history:
                content.show(state.location, selecting: selecting)
            case .browsed, .relocated:
                // The file view went there by itself; only a change the window made (other search words)
                // still has to be shown.
                if content.location != state.location { content.show(state.location, selecting: selecting) }
            }
            placeChanged()
            if move == .explicit { onExplicitNavigation?(state.location) }
        case .viewStyle:
            // A place's order and grouping are per kind of view: the new view's are put on first.
            applyViewMemory()
            replaceContentView()
            showIconSizeInStatusBar()
            if !isFolderDialog {
                keepFolderViewRuleInStep()
                keepViewOfItsOwnInStep()
            }
            ViewOptionsController.shared?.refresh(for: self)
            fitPreviewPaneToViewStyle()
            sidebar.showCurrent(sidebarPlace)
        case .sort:
            content.sort = state.sort
            rememberView()
            ViewOptionsController.shared?.refresh(for: self)
        case .group:
            content.group = state.group
            rememberView()
            manager?.sessionChanged()
            ViewOptionsController.shared?.refresh(for: self)
        case .hiddenFiles:
            content.showsHidden = state.showsHidden
        case .selection:
            break
        }
        toolbarController.update()
        manager?.sessionChanged()
        folderDialog?.refresh()
    }

    /// Brings everything that names the place in line with it: the address bar, the title, the tab, the
    /// sidebar's current row, the bars and the toolbar.
    private func placeChanged() {
        let location = state.location
        let name = PlaceTitle.name(of: location)
        // (Another place may have an icon size of its own.)
        showIconSizeInStatusBar()
        if let url = location.folderURL {
            addressBar.content = .path(url.path)
            window?.representedURL = url
            window?.tab.toolTip = Paths.display(url.path)
        } else {
            placeNameShown = name
            addressBar.content = .place(name)
            window?.representedURL = nil
            window?.tab.toolTip = name
        }
        // The name the folder is shown under, where that is known without reading the disk: the one read for
        // it before, or its row's in the sidebar. Else the last part of its path, until the name is read
        // (`loadDisplayedName`). For iCloud Drive that part is "com~apple~CloudDocs", which stood in the title
        // for a moment each time before "iCloud Drive" took its place.
        window?.title = location.folderURL.flatMap { Self.shownNames[$0.standardizedFileURL.path] ?? services.places.rowName(of: $0) } ?? name
        sidebar.showCurrent(sidebarPlace)
        showScopeBarIfSearching()
        selectionShown()
        toolbarController.update()
        loadDisplayedName(of: location)
        ViewOptionsController.shared?.refresh(for: self)
    }

    /// The names folders are shown under, as read so far, by path: a folder gone to again is titled with its
    /// name at once. (For every window; a name that has changed since is put right by the read that follows.)
    private static var shownNames: [String: String] = [:]

    private static func remember(_ name: String, for folder: URL) {
        if shownNames.count >= 2_000 { shownNames.removeAll() }
        shownNames[folder.standardizedFileURL.path] = name
    }

    /// The title is the folder's last path component at once, and the name Finder shows for it (localized,
    /// the volume's name for its top folder) as soon as that has been read off the main thread. The
    /// Computer window is titled with the Mac's name.
    private func loadDisplayedName(of location: Location) {
        titleGeneration += 1
        let asked = titleGeneration
        Task { [weak self, places] in
            let name: String?
            switch location {
            case .folder(let url): name = await places.displayName(url)
            case .computer: name = await places.computerName()
            default: name = nil
            }
            guard let self, let name, asked == self.titleGeneration, !self.isClosed else { return }
            self.window?.title = name
            if case .folder(let url) = location { Self.remember(name, for: url) }
            if case .computer = location {
                self.placeNameShown = name
                self.showPlaceInAddressBar()
                self.window?.tab.toolTip = name
            }
        }
    }

    /// The name the address bar shows for the place when it is no folder ("Recents", what was searched
    /// for, the Mac's name for Computer once it has been read).
    private var placeNameShown = ""

    /// What the address bar shows in a place that is no folder: the one item selected there, by its whole
    /// path, and the place's name when nothing or more than one item is selected. The items of such a place
    /// (Recents, Shared, a tag, a search) come from folders all over the disk, and the path is what says
    /// where one is. A folder's window shows the folder's own path whatever is selected in it.
    private func showPlaceInAddressBar() {
        guard state.location.folderURL == nil else { return }
        let items = content.selectedItems
        if items.count == 1, items[0].url.isFileURL {
            addressBar.content = .item(items[0].url.path, isFolder: items[0].isFolder)
        } else {
            addressBar.content = .place(placeNameShown)
        }
    }

    /// Brings the bars, the preview and Quick Look in line with the selection.
    private func selectionShown() {
        let items = content.selectedItems
        showPlaceInAddressBar()
        // The path bar shows the selected item when exactly one is selected, else the folder.
        if items.count == 1 {
            pathBar.show(items[0].url, lastIsFolder: items[0].isFolder)
        } else {
            pathBar.show(state.location.folderURL)
        }
        if wantsFolders { showFolders(true) }
        statusBar.show(content.summary, in: state.location)
        if !previewItem.isCollapsed { preview.show(items) }
        folderDialog?.refresh()
    }

    /// The place whose row the sidebar highlights: the place shown, and in column view the place the
    /// columns start from (the nearest enclosing favourite or disk), as Finder does: browsing down from the
    /// disk in columns keeps the disk highlighted (seen side by side, 2026-11-25).
    private var sidebarPlace: Location {
        // A search by meaning, whatever its words and wherever it looks, is the sidebar's Semantic Search.
        if state.location.searchKind == .semantic { return .semanticSearchStart }
        guard state.viewStyle == .column, let url = state.location.folderURL else { return state.location }
        return .folder(services.places.root(for: url))
    }

    // MARK: The file view

    /// The view for a place: AirDrop has a page of its own, everything else is listed in the kind of view
    /// chosen.
    private static func makeContent(for location: Location, style: ViewStyle, services: AppServices) -> any BrowserContentView {
        switch page(for: location) {
        case .airDrop: return AirDropViewController(services: services)
        case .network: return NetworkViewController(services: services)
        case .filing: return FilingViewController(services: services)
        case .files: return services.components.makeContentView(style, services: services)
        }
    }

    /// What kind of view a place is shown in: a file view, or a page of its own.
    private enum Page {
        case files, airDrop, network, filing
    }

    private static func page(for location: Location) -> Page {
        switch location {
        case .airDrop: return .airDrop
        case .network: return .network
        case .filing: return .filing
        default: return .files
        }
    }

    /// True when the window shows files (not the AirDrop or the Network page): what can be grouped.
    var showsFiles: Bool { Self.page(of: content) == .files }

    private static func page(of content: any BrowserContentView) -> Page {
        if content is AirDropViewController { return .airDrop }
        if content is NetworkViewController { return .network }
        if content is FilingViewController { return .filing }
        return .files
    }

    /// The window's own part in a view: it hears what the view reports, and connects to the computer the
    /// Network page is asked to open, as Connect to Server does.
    private func adopt(_ view: any BrowserContentView) {
        view.delegate = self
        (view as? NetworkViewController)?.onConnect = { [weak self] address in self?.connect(to: address) }
        // In the folder dialog only folders can be chosen: files are shown dimmed and cannot be selected.
        if isFolderDialog { view.canSelectItem = FolderDialog.canChoose }
    }

    /// Puts another kind of file view in place of the current one: the same place, the same selection,
    /// the same sort and hidden-files state.
    private func replaceContentView(selecting wanted: [URL]? = nil) {
        let old = content
        let selection = wanted ?? old.selectedItems.map(\.url)
        let hadKeyboard = (window?.firstResponder as? NSView)?.isDescendant(of: old.viewController.view) ?? false
        old.delegate = nil
        old.close()
        let new = Self.makeContent(for: state.location, style: state.viewStyle, services: services)
        adopt(new)
        new.sort = state.sort
        new.showsHidden = state.showsHidden
        new.group = state.group
        content = new
        container.show(new.viewController)
        new.show(state.location, selecting: selection)
        if hadKeyboard { new.focus() }
        selectionShown()
        quickLook.selectionDidChange()
    }

    // MARK: Panes and bars

    /// Gives the sidebar and the preview pane the widths the settings hold (Finder's at first, then the
    /// ones last dragged to).
    private func applyPaneWidths() {
        let settings = services.settings.current
        split.view.layoutSubtreeIfNeeded()
        if !sidebarItem.isCollapsed { setSidebarWidth(settings.sidebarWidth) }
        if !previewItem.isCollapsed { setPreviewWidth(previewPaneWidth(settings)) }
    }

    private func setSidebarWidth(_ width: CGFloat) {
        let clamped = min(max(width, Self.sidebarWidths.lowerBound), Self.sidebarWidths.upperBound)
        split.splitView.setPosition(clamped, ofDividerAt: 0)
    }

    private func setPreviewWidth(_ width: CGFloat) {
        let splitView = split.splitView
        let clamped = min(max(width, Self.previewWidths.lowerBound), Self.previewWidths.upperBound)
        splitView.setPosition(splitView.bounds.width - clamped - splitView.dividerThickness, ofDividerAt: 1)
    }

    @objc private func splitViewResized(_ notification: Notification) {
        // A wider or narrower sidebar moves the address bar: the search field's room changes with it. (The
        // toolbar moves its items after this is said, so they are fitted again once it has.)
        fitSearchField()
        DispatchQueue.main.async { [weak self] in self?.fitSearchField() }
        // Only widths the user dragged to are kept: a pane also changes width while it slides in or out
        // and when the window gets too narrow for it.
        guard NSApp.currentEvent?.type == .leftMouseDragged else { return }
        recordPaneWidths()
    }

    /// Remembers the panes' widths as the ones new windows start with.
    func recordPaneWidths() {
        guard tracksPaneWidths, !isClosed else { return }
        let sidebarWidth = sidebar.viewController.view.frame.width.rounded()
        let previewWidth = preview.viewController.view.frame.width.rounded()
        let sidebarShown = !sidebarItem.isCollapsed
        let previewShown = !previewItem.isCollapsed
        let isGallery = state.viewStyle == .gallery
        services.settings.update { settings in
            if sidebarShown, Self.sidebarWidths.contains(sidebarWidth) { settings.sidebarWidth = sidebarWidth }
            if previewShown, Self.previewWidths.contains(previewWidth) {
                if isGallery { settings.galleryPreviewWidth = previewWidth } else { settings.previewPaneWidth = previewWidth }
            }
        }
    }

    /// Whether changes of the window's layout slide into place: only in a window that is on a screen.
    private var animates: Bool { window?.isVisible == true && window?.screen != nil }

    func setPreviewPaneShown(_ shown: Bool) {
        guard previewItem.isCollapsed == shown else { return }
        if animates { previewItem.animator().isCollapsed = !shown } else { previewItem.isCollapsed = !shown }
        previewPaneToggled(shown: shown)
    }

    private func previewPaneToggled(shown: Bool) {
        // Gallery view keeps its own switch, as Finder does ("Show preview column" in its View Options).
        if state.viewStyle == .gallery {
            services.settings.update { $0.galleryShowsPreview = shown }
        } else {
            services.settings.update { $0.showsPreviewPane = shown }
        }
        if shown {
            split.view.layoutSubtreeIfNeeded()
            setPreviewWidth(previewPaneWidth(services.settings.current))
            preview.show(content.selectedItems)
        } else {
            // Nothing is previewed while the pane is closed.
            preview.show([])
        }
    }

    /// Whether the preview pane is open in a view: gallery view has a switch of its own, on unless turned
    /// off (Finder's gallery shows its preview column from the start).
    static func showsPreviewPane(in style: ViewStyle, settings: BrowserSettings) -> Bool {
        style == .gallery ? settings.galleryShowsPreview : settings.showsPreviewPane
    }

    /// The pane's width in the view shown: Finder keeps gallery view's apart (`PreviewPaneGalleryWidth`).
    private func previewPaneWidth(_ settings: BrowserSettings) -> CGFloat {
        state.viewStyle == .gallery ? settings.galleryPreviewWidth : settings.previewPaneWidth
    }

    /// Another kind of view: the pane opens or closes as that view's switch says, at that view's width, in
    /// that view's form.
    private func fitPreviewPaneToViewStyle() {
        // (The dialog has no preview pane.)
        guard !isFolderDialog else { return }
        let settings = services.settings.current
        let shown = Self.showsPreviewPane(in: state.viewStyle, settings: settings)
        preview.setGalleryForm(state.viewStyle == .gallery)
        if previewItem.isCollapsed == shown {
            // (No slide: the view itself changes at the same moment.)
            previewItem.isCollapsed = !shown
        }
        if shown {
            split.view.layoutSubtreeIfNeeded()
            setPreviewWidth(previewPaneWidth(settings))
            preview.show(content.selectedItems)
        } else {
            preview.show([])
        }
    }

    /// The status bar has its icon-size slider while the window shows icons: at the size in force for the
    /// place shown.
    private func showIconSizeInStatusBar() {
        statusBar.showIconSize(state.viewStyle == .icon && showsFiles ? settingsInForce.iconViewIconSize : nil)
    }

    /// Shows or hides the path bar as the setting says; a window that keeps it hidden shows it for as long
    /// as Option is held (`peeksAtPathBar`).
    private func showPathBarAsWanted(animated: Bool) {
        // (With the path itself along the foot of the window, Finder's path bar is not shown as well.)
        let shows = !pathIsAtBottom && (services.settings.current.showsPathBar || peeksAtPathBar)
        guard pathBar.isHidden == shows else { return }
        if animated { pathBar.animator().isHidden = !shows } else { pathBar.isHidden = !shows }
        if shows { pathBar.refresh() }
    }

    /// The path bar and the status bar are app-wide switches, as in Finder: every window follows the
    /// setting. Folders-on-top follows Finder's setting the same way.
    private func settingsChanged(_ settings: BrowserSettings) {
        guard !isClosed else { return }
        if !isFolderDialog {
            if settings.showsPathAtBottom != pathIsAtBottom { applyAddressPlacement() }
            showPathBarAsWanted(animated: animates)
        }
        showIconSizeInStatusBar()
        if !isFolderDialog, statusBar.isHidden == settings.showsStatusBar {
            if animates { statusBar.animator().isHidden = !settings.showsStatusBar } else { statusBar.isHidden = !settings.showsStatusBar }
            if settings.showsStatusBar { statusBar.refreshAvailableSpace() }
        }
        state.setFoldersFirst(settings.keepsFoldersOnTop)
        // Hidden files are one setting for every window (the Settings window and Shift-Command-Period in
        // any window change it for all of them, as Finder's key does).
        if state.showsHidden != settings.showsHiddenFiles { state.setShowsHidden(settings.showsHiddenFiles) }
        scopeBar.criteria.followMenu(settings.searchMenuAttributes)
        // (The kind of search chosen in another window is this one's too: its button says so.)
        toolbarController.update()
    }

    /// Puts the address bar where Explorer's setting says: in the toolbar, where Finder shows the folder's
    /// name, or along the foot of the window in the place of Finder's path bar. There the toolbar has no
    /// address bar and shows the window's title as Finder's does, and Finder's own path bar is not shown.
    /// Works in a window that is open: the one bar moves, with whatever is being typed in it given up.
    private func applyAddressPlacement() {
        let atBottom = services.settings.current.showsPathAtBottom
        let bar = addressBar.view
        if atBottom {
            toolbarController.placeAddress(atBottom: true)
            bar.drawsCapsule = false
            bar.isInBottomBar = true
            addressAccessory.hold(bar)
            addressAccessory.isHidden = false
        } else {
            showFolders(false)
            addressAccessory.isHidden = true
            addressAccessory.release(bar)
            bar.isInBottomBar = false
            toolbarController.placeAddress(atBottom: false)
        }
        pathIsAtBottom = atBottom
        // The title is drawn only where the address bar does not stand in its place.
        window?.titleVisibility = atBottom ? .visible : .hidden
        showPathBarAsWanted(animated: false)
        fitSearchField()
        DispatchQueue.main.async { [weak self] in self?.fitSearchField() }
    }

    // MARK: The folders in the strip

    /// True for the keys that show the folders: Option alone, or Control alone, the same two as for the
    /// copy-path key. Held alone, the
    /// strip shows the folders to click, like Finder's path bar.
    nonisolated static func isFoldersKey(_ held: NSEvent.ModifierFlags) -> Bool {
        held == [.option] || held == [.control]
    }

    /// The folders key went down or came up. Held for a moment (`foldersDelay`) with the path along the
    /// foot of the window, the strip shows Finder's path bar there, each folder to be clicked; let go, it
    /// shows the path as text again at once. Not while a path is being typed: the keys are the text's then.
    func foldersKeyChanged(isHeld: Bool) {
        foldersSwitch?.cancel()
        foldersSwitch = nil
        guard isHeld, pathIsAtBottom, !addressBar.isEditing, !isClosed else {
            showFolders(false)
            return
        }
        guard !wantsFolders else { return }
        let delay = foldersDelay
        foldersSwitch = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.foldersSwitch = nil
            // (Let go meanwhile where the window was not told, behind a menu the click brought up: not
            // shown.)
            guard !self.isClosed, self.pathIsAtBottom, !self.addressBar.isEditing, self.foldersKeyIsStillHeld else { return }
            self.showFolders(true)
        }
    }

    /// What the system says of the key, where it can be asked (the app; tests say what is held themselves).
    private var foldersKeyIsStillHeld: Bool {
        guard let held = services.heldModifiers?() else { return true }
        return Self.isFoldersKey(held.intersection([.command, .control, .option, .shift]))
    }

    /// A window is told of the modifier keys only while it has the keyboard to itself: a key let go while
    /// a menu is open (a Control-click's), or during a drag, is never heard of, and the strip would go on
    /// showing the folders. So for as long as it shows them, the system is asked a few times a second
    /// whether the key is still held.
    private func watchFoldersKey(_ watch: Bool) {
        foldersWatch?.invalidate()
        foldersWatch = nil
        guard watch, services.heldModifiers != nil else { return }
        let timer = Timer(timeInterval: foldersWatchInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.wantsFolders, !self.foldersKeyIsStillHeld else { return }
                self.foldersKeyChanged(isHeld: false)
            }
        }
        // (In every mode of the run loop: a menu that is open and a drag under way have their own.)
        RunLoop.main.add(timer, forMode: .common)
        foldersWatch = timer
    }

    /// A key was pressed while the folders key is held and the strip has not switched yet: that is a
    /// shortcut being pressed, not the key being held for the folders.
    func foldersKeyWasPartOfAShortcut() {
        foldersSwitch?.cancel()
        foldersSwitch = nil
    }

    /// The mouse went down on a folder of the strip with the folders key held, and has not come up yet:
    /// which step, and the event (handed to the control if the mouse is dragged away with it).
    private var foldersClickPending: (step: Int, down: NSEvent)?

    /// A click on a folder of the strip while its key is held: there. The window takes such a click before
    /// its views see it, because the key can be Control, and a click with Control held is a call for a
    /// menu to AppKit, not a click. The button
    /// down on a step and up on the same one is the click; dragged away first, the step is the control's
    /// to drag as ever. Says whether it took the event.
    func foldersClick(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown:
            foldersClickPending = nil
            guard addressAccessory.showsFolders,
                  Self.isFoldersKey(event.modifierFlags.intersection([.command, .control, .option, .shift])),
                  let step = stepOfFolders(under: event) else { return false }
            foldersClickPending = (step, event)
            return true
        case .leftMouseDragged:
            guard let pending = foldersClickPending else { return false }
            let moved = hypot(event.locationInWindow.x - pending.down.locationInWindow.x,
                              event.locationInWindow.y - pending.down.locationInWindow.y)
            if moved > 4 {
                // A drag of the step, out of the bar: the control's own, from where the mouse went down.
                foldersClickPending = nil
                folderBar.pathControl.mouseDown(with: pending.down)
            }
            return true
        case .leftMouseUp:
            guard let pending = foldersClickPending else { return false }
            foldersClickPending = nil
            if stepOfFolders(under: event) == pending.step { folderBar.choose(componentAt: pending.step) }
            return true
        default:
            return false
        }
    }

    /// The step of the strip's folders under a mouse event, while the folders show.
    private func stepOfFolders(under event: NSEvent) -> Int? {
        let control = folderBar.pathControl
        guard addressAccessory.showsFolders, !control.isHiddenOrHasHiddenAncestor else { return nil }
        let point = control.convert(event.locationInWindow, from: nil)
        return control.bounds.contains(point) ? folderBar.step(at: point) : nil
    }

    /// Shows the folders in the strip, or the path as text again. The folders lead to the selected item
    /// when exactly one is selected, else to the folder shown, as Finder's path bar does; where there is
    /// neither (Recents with nothing selected, AirDrop) the strip keeps the place's name.
    func showFolders(_ shown: Bool) {
        if wantsFolders != shown {
            wantsFolders = shown
            watchFoldersKey(shown)
        }
        var target: (url: URL, isFolder: Bool)?
        if shown {
            let items = content.selectedItems
            target = items.count == 1 ? (items[0].url, items[0].isFolder) : state.location.folderURL.map { ($0, true) }
        }
        if let target { folderBar.show(target.url, lastIsFolder: target.isFolder) }
        let shows = target != nil
        if addressAccessory.showsFolders != shows { addressAccessory.showsFolders = shows }
    }

    /// Adds a bar above the file view, below the toolbar (the search scope bar goes here).
    public func addTopAccessory(_ accessory: NSSplitViewItemAccessoryViewController) {
        contentItem.addTopAlignedAccessoryViewController(accessory)
    }

    /// Takes a bar added with `addTopAccessory` away again.
    public func removeTopAccessory(_ accessory: NSSplitViewItemAccessoryViewController) {
        guard let index = contentItem.topAlignedAccessoryViewControllers.firstIndex(where: { $0 === accessory }) else { return }
        contentItem.removeTopAlignedAccessoryViewController(at: index)
    }

    // MARK: Search

    /// Shows what Spotlight finds for `text`. A search that starts in a folder looks in that folder when
    /// Finder's setting says so, else on the whole Mac; other words for a search that is already shown
    /// keep its scope and its kind and add nothing to the history. Empty text ends the search. The kind
    /// of the search made last is the kind of the searches that follow, in every window: other words for
    /// a search by meaning that is being shown (one that came back with the session, say) make the next
    /// searches searches by meaning too.
    public func search(_ text: String) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .search(let shown, let area, let filter, let kind) = state.location {
            // With criteria rows or tokens the search goes on without words; without, it ends. (Rows and
            // tokens narrow Spotlight's searches only: a search by meaning has neither.)
            let rows = kind == .semantic ? nil : currentFilter()
            guard !words.isEmpty || (kind == .spotlight && (scopeBar.criteria.hasRows || !searchTokens.isEmpty)) else {
                endSearch()
                return
            }
            guard shown != words || rows != filter else { return }
            pendingCriteria?.cancel()
            state.go(to: .search(words, area, rows, kind), as: .relocated)
            // (After the search has changed: a change of the settings brings every window's search
            // field in line with the place it shows.)
            if services.semanticSearch != nil, services.settings.current.searchKind != kind {
                services.settings.update { $0.searchKind = kind }
            }
        } else {
            let kind = searchKindInForce
            guard !words.isEmpty || (kind == .spotlight && !searchTokens.isEmpty) else { return }
            searchOrigin = state.location.folderURL
            let filter = kind == .semantic ? nil : SearchFilter.make(rows: nil, tokens: searchTokens)
            state.go(to: .search(words, areaForNewSearch(), filter, kind), as: .explicit)
        }
    }

    /// Where a search that starts now looks: in the folder shown when Finder's setting says so, else on
    /// the whole Mac.
    private func areaForNewSearch() -> SearchArea {
        if initialSearchScope() == .currentFolder, let folder = state.location.folderURL { return .folder(folder) }
        return .thisMac
    }

    /// How a search typed in the search field finds things now: as the search being shown does, else the
    /// way chosen last, in any window (Spotlight's where files cannot be searched by meaning).
    var searchKindInForce: SearchKind {
        if let kind = state.location.searchKind { return kind }
        return services.semanticSearch == nil ? .spotlight : services.settings.current.searchKind
    }

    /// The scope bar's choice of how the search finds things: the search being shown finds the same words
    /// the other way, in the same place and without a new step in the history, and searches typed from
    /// now on are of that kind, in every window. Criteria rows and tokens narrow Spotlight's searches
    /// only, so a search by meaning leaves them behind. Spotlight has nothing to look for without words:
    /// a search by meaning with none ends.
    public func searchWith(_ kind: SearchKind) {
        guard kind == .spotlight || services.semanticSearch != nil else { return }
        guard case .search(let words, var area, _, let shown) = state.location, shown != kind else {
            services.settings.update { $0.searchKind = kind }
            toolbarController.update()
            return
        }
        // What the field holds now is what is looked for, words typed a moment ago included. (The search
        // changes before the setting does: a change of the settings brings the toolbar's field in line
        // with the place shown.)
        let typed = (isTypingSearch ? toolbarController.searchWords : words).trimmingCharacters(in: .whitespacesAndNewlines)
        pendingSearch?.cancel()
        pendingSearch = nil
        pendingCriteria?.cancel()
        pendingCriteria = nil
        if kind == .spotlight, typed.isEmpty {
            endSearch()
        } else {
            // (The connected servers are not read by meaning.)
            if kind == .semantic, area == .network { area = .thisMac }
            searchTokens = []
            state.go(to: .search(typed, area, nil, kind), as: .relocated)
        }
        services.settings.update { $0.searchKind = kind }
    }

    /// Edit > Search by Name… (Control-Shift-Command-F): a search here with a row "Name matches" ready to be
    /// typed into, so that only names are matched. In a search already, the row is added to it.
    @objc public func searchByName(_ sender: Any?) {
        if case .search(let words, let area, _, let kind) = state.location {
            // Names are matched by Spotlight: a search by meaning becomes Spotlight's, with its words.
            if kind == .semantic { state.go(to: .search(words, area, nil, .spotlight), as: .relocated) }
        } else {
            searchOrigin = state.location.folderURL
            state.go(to: .search("", areaForNewSearch()), as: .explicit)
        }
        scopeBar.criteria.addNameRow()
    }

    /// What Finder would offer under the search field for the words typed there.
    func searchSuggestions(for text: String) -> [SearchSuggestion] {
        // (They become tokens, which narrow Spotlight's searches only.)
        guard searchKindInForce == .spotlight else { return [] }
        return SearchSuggestions.suggestions(for: text, tags: services.tagColors.tagNames)
    }

    /// A suggestion was chosen: it becomes a token of the search field, after the tokens there are, and
    /// the words typed go (Finder's tokens). A search starts if none is shown.
    func applySearchSuggestion(_ suggestion: SearchSuggestion) {
        searchFieldTextChanged("", tokens: searchTokens + [suggestion.token])
    }

    /// Runs the search being shown somewhere else: on the whole Mac, or in the folder it started in.
    public func searchIn(_ area: SearchArea) {
        guard case .search(let words, let shown, _, let kind) = state.location, shown != area else { return }
        pendingCriteria?.cancel()
        // (Rows and tokens narrow Spotlight's searches only.)
        state.go(to: .search(words, area, kind == .semantic ? nil : currentFilter(), kind), as: .relocated)
    }

    /// "Other…" in the scope bar: the user chooses the places to search (one or several folders), and the
    /// search being shown runs in them. Cancelled, the search stays where it is.
    func chooseSearchPlaces() {
        guard case .search = state.location else { return }
        searchPlacesChoice = Task { [weak self] in
            guard let self else { return }
            let chosen = await self.services.windows.chooseFolders(message: "Choose the places to search.", in: self.window,
                                                                   services: self.services)
            guard !chosen.isEmpty else { return }
            self.searchIn(.places(chosen))
        }
    }

    /// The folder the search being shown started in, when it started in one.
    func searchStartFolder() -> URL? { searchOrigin }

    /// The criteria rows and the search field's tokens, as the search place carries them.
    private func currentFilter() -> SearchFilter? {
        SearchFilter.make(rows: scopeBar.criteria.criterion, tokens: searchTokens)
    }

    /// The criteria rows changed: the search follows them once typing in a row pauses (choosing from a
    /// pop-up, adding or removing a row: at once).
    func searchCriteriaChanged(_ criterion: SearchCriterion?) {
        pendingCriteria?.cancel()
        let delay = searchDelay
        pendingCriteria = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.applyCriteria()
        }
    }

    /// Runs the search with the rows as they now are.
    func applyCriteria() {
        pendingCriteria?.cancel()
        pendingCriteria = nil
        guard case .search(let words, let area, let shown, let kind) = state.location, kind == .spotlight else { return }
        let rows = currentFilter()
        guard rows != shown else { return }
        state.go(to: .search(words, area, rows, kind), as: .relocated)
    }

    /// Leaves a search for the place it started from, with what was selected there.
    public func endSearch() {
        pendingSearch?.cancel()
        pendingSearch = nil
        pendingCriteria?.cancel()
        pendingCriteria = nil
        searchTokens = []
        guard case .search(_, let area, _, _) = state.location else { return }
        // A search is always entered from the place before it in the history.
        if state.goBack() { return }
        if case .folder(let url) = area {
            state.go(to: .folder(url), as: .explicit)
        } else {
            state.go(to: .folder(places.home), as: .explicit)
        }
    }

    /// The toolbar's button right of the search field switches searching by meaning on and off. On: the
    /// words the search field holds at that moment are looked for by meaning (typed in the usual field,
    /// then the button), and so is what is typed from now on; with no words, a search by meaning with
    /// nothing in it is shown and the keyboard goes to the search field. Off: the same words are searched
    /// by Spotlight again.
    @objc public func toggleSemanticSearch(_ sender: Any?) {
        guard services.semanticSearch != nil else { return }
        guard searchKindInForce == .spotlight else {
            searchWith(.spotlight)
            return
        }
        if case .search = state.location {
            searchWith(.semantic)
        } else {
            let words = toolbarController.searchWords.trimmingCharacters(in: .whitespacesAndNewlines)
            // The words go to this search: the one they would have started a moment later does not.
            pendingSearch?.cancel()
            pendingSearch = nil
            searchTokens = []
            searchOrigin = state.location.folderURL
            state.go(to: .search(words, areaForNewSearch(), nil, .semantic), as: .explicit)
            // (The search first, the setting after it: a change of the settings brings the toolbar's
            // field in line with the place shown, which now holds the words.)
            services.settings.update { $0.searchKind = .semantic }
        }
        if case .search(let words, _, _, .semantic) = state.location, words.isEmpty { focusSearchField(nil) }
    }

    /// The search field sent its action: Return there, the field emptied with its button or Escape, or the
    /// field itself a moment after its text changed. An empty field ends the search; the keyboard goes to
    /// the files only when the user is done with the field (`leavingField`), not when the words were just
    /// deleted to type others.
    func searchFieldCommitted(_ text: String, tokens: [SearchToken] = [], leavingField: Bool = true) {
        pendingSearch?.cancel()
        pendingSearch = nil
        searchTokens = tokens
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, tokens.isEmpty {
            endSearch()
            if leavingField { content.focus() }
        } else {
            search(text)
        }
    }

    /// Typing in the search field: the search starts once typing pauses, and follows what is typed. A
    /// token that comes or goes (a suggestion chosen, a token deleted) is followed at once.
    func searchFieldTextChanged(_ text: String, tokens: [SearchToken] = []) {
        pendingSearch?.cancel()
        pendingSearch = nil
        onSearchTextChange?(text)
        // (What answers a search by meaning is made ready while the question is typed.)
        if searchKindInForce == .semantic { services.semanticSearch?.prepareToSearch() }
        let tokensChanged = tokens != searchTokens
        searchTokens = tokens
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, tokens.isEmpty {
            // The words typed away: with criteria rows the search goes on with them alone.
            if scopeBar.criteria.hasRows, case .search = state.location { search("") } else { endSearch() }
            return
        }
        if tokensChanged {
            pendingCriteria?.cancel()
            pendingCriteria = nil
            search(text)
            return
        }
        let delay = searchDelay
        pendingSearch = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.pendingSearch = nil
            self.search(text)
        }
    }

    /// The scope bar is in the window while a search is shown, with the place being searched selected.
    private func showScopeBarIfSearching() {
        guard case .search(let words, let area, let filter, let kind) = state.location else {
            if scopeBarIsInstalled {
                removeTopAccessory(scopeBar)
                scopeBarIsInstalled = false
            }
            searchOrigin = nil
            searchTokens = []
            // Leaving a search drops its rows, as in Finder.
            scopeBar.showCriteria(nil)
            followSemanticIndex(false)
            return
        }
        // Back or Forward to a search, or a window restored: its tokens and its rows come back. (The ones
        // being edited are what the place carries already, so nothing changes under the user's hands.)
        let carried = filter?.searchTokens ?? []
        if carried != searchTokens { searchTokens = carried }
        if filter != currentFilter() {
            pendingCriteria?.cancel()
            pendingCriteria = nil
            scopeBar.showCriteria(filter)
        }
        // A search that came back with the session has no remembered start: the folder it looks in, or
        // the place before it in the history.
        var origin = searchOrigin
        if origin == nil, case .folder(let url) = area { origin = url }
        if origin == nil { origin = state.history.backList.first?.location.folderURL }
        searchOrigin = origin
        // (The connected servers are not read by meaning: not offered to a search of that kind.)
        scopeBar.show(area: area, startedIn: origin, hasServers: kind == .spotlight && sidebar.hasServerVolumes)
        scopeBar.show(kind: kind, offersKinds: services.semanticSearch != nil)
        if kind == .semantic {
            // What the index holds, or how far its reading is; the whole of it when the pointer rests there.
            if semanticPlace != state.location {
                semanticPlace = state.location
                bestMatchIsFar = false
            }
            followSemanticIndex(true)
            showSemanticNote()
        } else {
            followSemanticIndex(false)
            // Finder reads words such as "date:today" as filters; the ones Explorer does not read yet are said.
            let unknown = TypedKeywords.unknownKeywords(in: words)
            scopeBar.note = unknown.isEmpty ? "" : "“\(unknown[0])” is searched as a plain word for now."
            scopeBar.noteToolTip = nil
        }
        if !scopeBarIsInstalled {
            addTopAccessory(scopeBar)
            scopeBarIsInstalled = true
        }
    }

    // MARK: What a search by meaning reads

    /// Follows the index for as long as a search by meaning is shown: the scope bar says what it holds
    /// and how far its reading is.
    private func followSemanticIndex(_ follows: Bool) {
        guard follows, let service = services.semanticSearch else {
            guard semanticListening != nil else { return }
            semanticListening?.cancel()
            semanticListening = nil
            NotificationCenter.default.removeObserver(self, name: SemanticSource.didList, object: nil)
            semanticStatus = nil
            semanticPlace = nil
            bestMatchIsFar = false
            return
        }
        guard semanticListening == nil else { return }
        let changes = service.changes()
        semanticListening = Task { [weak self] in
            let status = await service.status()
            guard !Task.isCancelled else { return }
            self?.heardSemanticIndex(status)
            for await status in changes {
                guard let self else { return }
                self.heardSemanticIndex(status)
            }
        }
        // The search says when it has listed its matches, and whether even the best is far from what was
        // asked.
        NotificationCenter.default.addObserver(self, selector: #selector(semanticSearchListed(_:)), name: SemanticSource.didList, object: nil)
    }

    private func heardSemanticIndex(_ status: SemanticIndexStatus) {
        guard !isClosed, state.location.searchKind == .semantic else { return }
        semanticStatus = status
        showSemanticNote()
    }

    /// A search by meaning has listed its matches: when it is the one shown here, the bar says whether
    /// even the best of them is far from what was asked.
    @objc private func semanticSearchListed(_ note: Notification) {
        guard let place = note.userInfo?[SemanticSource.placeKey] as? Location, place == state.location else { return }
        semanticPlace = place
        bestMatchIsFar = note.userInfo?[SemanticSource.farKey] as? Bool ?? false
        showSemanticNote()
    }

    /// The scope bar's words for a search by meaning: how many documents are read or how far the reading
    /// is, and "No close matches" in their place when even the best match listed is far from what was
    /// asked.
    private func showSemanticNote() {
        guard state.location.searchKind == .semantic, let service = services.semanticSearch, let status = semanticStatus else {
            scopeBar.note = ""
            scopeBar.noteToolTip = nil
            return
        }
        scopeBar.note = bestMatchIsFar && status.modelAvailable ? SemanticSearchStatus.far : SemanticSearchStatus.short(status)
        scopeBar.noteToolTip = SemanticSearchStatus.full(status, folders: service.folders)
    }

    // MARK: AddressBarDelegate

    public func addressBar(_ addressBar: AddressBarController, didCommit destination: Paths.Destination) {
        switch destination {
        case .folder(let path):
            open(.folder(URL(fileURLWithPath: path, isDirectory: true)))
        case .item(let folder, let item):
            let folderURL = URL(fileURLWithPath: folder, isDirectory: true)
            // The item arrives as a full path (from the address bar) or as a name inside the folder.
            let itemURL = item.hasPrefix("/") ? URL(fileURLWithPath: item, isDirectory: false)
                : folderURL.appendingPathComponent(item, isDirectory: false)
            open(.folder(folderURL), selecting: [itemURL])
        }
        content.focus()
    }

    public func addressBarDidCancel(_ addressBar: AddressBarController) {
        content.focus()
    }

    /// A place's name typed in the address bar ("Downloads", "Recents", "Recycle Bin"): the place opens.
    public func addressBar(_ addressBar: AddressBarController, didCommitPlace place: NamedPlace) {
        switch place {
        case .recents: open(.recents)
        case .shared: open(.shared)
        case .computer: open(.computer)
        case .airDrop: open(.airDrop)
        case .network: open(.network)
        default:
            if let folder = folder(of: place) { open(.folder(folder)) }
        }
        content.focus()
    }

    /// A server's address typed in the address bar: Connect to Server.
    public func addressBar(_ addressBar: AddressBarController, didCommitServer url: URL) {
        connect(to: url)
    }

    /// The folder a place's name stands for (nil for the places that are not folders).
    func folder(of place: NamedPlace) -> URL? {
        switch place {
        case .home: return places.home
        case .desktop: return places.desktop
        case .documents: return places.documents
        case .downloads: return places.downloads
        case .library: return places.library
        case .iCloudDrive: return places.iCloudDrive
        case .applications: return places.applications
        case .utilities: return places.utilities
        case .trash: return SidebarDestinations(home: places.home).trash
        case .movies, .music, .pictures, .publicFolder:
            return place.homeFolderName.map { places.home.appendingPathComponent($0, isDirectory: true) }
        case .recents, .shared, .airDrop, .network, .computer:
            return nil
        }
    }

    // MARK: BrowserContentDelegate

    public func contentSelectionDidChange(_ content: any BrowserContentView) {
        guard content === self.content else { return }
        state.noteSelection(content.selectedItems.map(\.url))
        selectionShown()
        quickLook.selectionDidChange()
        // The inspector follows the selection of the window in front. (Never the folder dialog's: it is none of
        // the app's windows, and the window that asked for it would not be shown again when it is gone.)
        if services.info.isInspecting, !isFolderDialog, manager == nil || manager?.frontController === self {
            services.info.inspect(infoTargets, services: services)
        }
    }

    public func contentSummaryDidChange(_ content: any BrowserContentView) {
        guard content === self.content else { return }
        statusBar.show(content.summary, in: state.location)
    }

    public func content(_ content: any BrowserContentView, didMoveTo location: Location, because reason: LocationChangeReason) {
        guard content === self.content else { return }
        switch reason {
        case .browsed: state.go(to: location, as: .browsed)
        case .relocated: state.go(to: location, as: .relocated)
        }
    }

    /// The user chose an order in the view itself (a click on a list's heading): it is the place's order
    /// from now on, as when it is chosen in View > Sort By.
    public func content(_ content: any BrowserContentView, didChooseSort rule: SortRule) {
        guard content === self.content else { return }
        state.setSort(rule)
    }

    public func content(_ content: any BrowserContentView, open items: [FileItem], modifiers: NSEvent.ModifierFlags) {
        open(items, in: openTarget(for: modifiers))
    }

    /// A drag rested on a folder in the file view: the folder is shown, and the window goes back to this
    /// place when the drag ends without a drop in the window.
    public func content(_ content: any BrowserContentView, dragSprangOpen item: FileItem) {
        let before = state.location
        open([item], in: .here)
        if state.location != before { springBack.willSpring(from: before) }
    }

    /// A drag rested on a folder's row in a list and the list opened it in place: it is closed again when
    /// the drag ends without a drop in the window.
    public func content(_ content: any BrowserContentView, dragSprangOpenInPlace undo: @escaping () -> Void) {
        springBack.sprang(undo: undo)
    }

    public func content(_ content: any BrowserContentView, dragEndedWithDrop dropped: Bool) {
        if dropped { springBack.dropped() } else { springBack.ended() }
    }

    public func content(_ content: any BrowserContentView, menuFor items: [FileItem]) -> NSMenu? {
        contextMenuProvider?(items, nil)
    }

    /// The background of a column that is not the place shown: the menu's New Folder, Paste Item and Get Info
    /// are for that column's folder.
    public func content(_ content: any BrowserContentView, menuForBackgroundOf folder: URL) -> NSMenu? {
        contextMenuProvider?([], folder)
    }

    public func content(_ content: any BrowserContentView, beginPathEntryWith text: String) {
        showFolders(false)
        addressBar.beginEditing(replacingTextWith: text)
    }

    public func contentToggleQuickLook(_ content: any BrowserContentView) {
        quickLook.toggle()
    }

    // MARK: SidebarComponentDelegate

    public func sidebar(_ sidebar: any SidebarComponent, didChoose location: Location, modifiers: NSEvent.ModifierFlags) {
        switch openTarget(for: modifiers) {
        case .here:
            if location == .semanticSearchStart {
                showSemanticSearch()
            } else {
                open(location)
                content.focus()
            }
        case let target:
            show([location], in: target)
        }
    }

    /// The sidebar's Semantic Search row: a search by meaning with nothing in it yet and the keyboard in
    /// the search field, and searches typed from now on are by meaning. In such a search already, its
    /// words stay and the keyboard goes to the field.
    func showSemanticSearch() {
        guard services.semanticSearch != nil else { return }
        if state.location.searchKind != .semantic {
            pendingSearch?.cancel()
            pendingSearch = nil
            searchTokens = []
            searchOrigin = state.location.folderURL
            state.go(to: .semanticSearchStart, as: .explicit)
        }
        services.settings.update { $0.searchKind = .semantic }
        toolbarController.update()
        focusSearchField(nil)
    }

    public func sidebar(_ sidebar: any SidebarComponent, reveal url: URL) {
        open(.folder(url.deletingLastPathComponent()), selecting: [url])
        content.focus()
    }

    /// A drag rested on a place in the sidebar: the place is shown, and the window goes back to this one
    /// when the drag ends without a drop in the window.
    public func sidebar(_ sidebar: any SidebarComponent, dragSprangOpen location: Location) {
        let before = state.location
        guard location != before else { return }
        open(location)
        content.focus()
        if state.location != before { springBack.willSpring(from: before) }
    }

    public func sidebar(_ sidebar: any SidebarComponent, dragEndedWithDrop dropped: Bool) {
        if dropped { springBack.dropped() } else { springBack.ended() }
    }

    // MARK: QuickLookSource

    public var quickLookItems: [FileItem] { content.selectedItems }
    public func quickLookFrame(for url: URL) -> NSRect? { content.screenFrame(for: url) }
    public func quickLookIcon(for url: URL) -> NSImage? { content.displayedIcon(for: url) }
    public func quickLookHandleKey(_ event: NSEvent) -> Bool { content.handleKey(event) }

    // AppKit asks the window controller in front whether it will drive the Quick Look panel, then tells
    // it when that starts and ends. The three calls come from Objective-C with no actor stated, always on
    // the main thread.

    public nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { quickLook.acceptsControl() }
    }

    public nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { quickLook.beginControl() }
    }

    public nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { quickLook.endControl() }
    }

    /// The "+" button of the tab bar. AppKit shows the button only when something in the window's
    /// responder chain has this method.
    public override func newWindowForTab(_ sender: Any?) {
        newTab(sender)
    }

    // MARK: NSWindowDelegate

    /// Undo and Redo in this window: the app's list of file changes ("Undo Rename"), except while text is
    /// being typed (the address bar, the search field, a name being edited), where they undo the typing.
    public func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        window.firstResponder is NSText ? textUndoManager : services.operations.undoManager
    }

    /// The folder dialog closed some other way than by its buttons (Close Window): it is cancelled.
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let folderDialog, !folderDialog.isFinished else { return true }
        folderDialog.cancel()
        return false
    }

    public func windowWillClose(_ notification: Notification) {
        guard !isClosed else { return }
        isClosed = true
        followSemanticIndex(false)
        foldersSwitch?.cancel()
        foldersSwitch = nil
        watchFoldersKey(false)
        NotificationCenter.default.removeObserver(self)
        wheelScroller?.stop()
        content.close()
        preview.close()
        quickLook.close()
        onClose?(self)
    }

    public func windowDidBecomeMain(_ notification: Notification) {
        // (The dialog's options are its own, and go with it: View Options stays with the windows.)
        guard !isFolderDialog else { return }
        // View Options shows the options of the window in front.
        ViewOptionsController.shared?.follow(self)
        PreviewOptionsController.shared?.follow(self)
        // The inspector shows the selection of the window in front.
        if services.info.isInspecting { services.info.inspect(infoTargets, services: services) }
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        manager?.didComeForward(self)
    }

    public func windowDidResignKey(_ notification: Notification) {
        // Option let go while another window has the keyboard is never heard of here.
        peeksAtPathBar = false
        foldersKeyChanged(isHeld: false)
    }

    public func windowDidMove(_ notification: Notification) {
        manager?.sessionChanged()
    }

    public func windowDidResize(_ notification: Notification) {
        manager?.sessionChanged()
        fitSearchField()
    }

    /// The search field and the address bar share the toolbar's room by Finder's rule
    /// (`BrowserToolbarController.fitToolbar`).
    func fitSearchField(windowWidth: CGFloat? = nil) {
        // (In full screen the toolbar stands in a window of its own, at the same places across the screen.)
        guard let window, !isFolderDialog else { return }
        let x: CGFloat
        if pathIsAtBottom {
            // The window's title stands where the address bar would: right after Back and Forward.
            if let buttons = toolbarController.navigationGroup?.view, buttons.window != nil {
                x = buttons.convert(buttons.bounds, to: nil).maxX + 8
            } else if sidebarItem.isCollapsed {
                x = Self.titleStartWithoutSidebar
            } else {
                x = sidebar.viewController.view.convert(sidebar.viewController.view.bounds, to: nil).maxX + Self.addressBarAfterSidebar
            }
        } else {
            guard addressBar.view.window != nil else { return }
            x = addressBar.view.convert(addressBar.view.bounds, to: nil).minX
        }
        // Finder's rule counts the room right of the sidebar, where Back and Forward start; with the sidebar
        // hidden they start after the window's buttons, so the room is counted from the same distance
        // before the address bar as when the sidebar is shown.
        let sidebarEnd = sidebarItem.isCollapsed
            ? x - Self.addressBarAfterSidebar
            : sidebar.viewController.view.convert(sidebar.viewController.view.bounds, to: nil).maxX
        toolbarController.fitToolbar(windowWidth: windowWidth ?? window.frame.width, addressX: x, sidebarEnd: sidebarEnd)
    }

    /// How far right of the sidebar's edge the address bar starts: Back and Forward and the gaps beside them
    /// (measured in the hidden test window, 2026-11-26).
    static let addressBarAfterSidebar: CGFloat = 90
    /// Where the title starts in a window whose sidebar is hidden: after the window's buttons and Back and
    /// Forward (used only when the toolbar cannot say where its buttons stand).
    static let titleStartWithoutSidebar: CGFloat = 170

    /// The toolbar is fitted to the width the window is about to have, before it lays itself out for it.
    public func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        fitSearchField(windowWidth: frameSize.width)
        return frameSize
    }
}
