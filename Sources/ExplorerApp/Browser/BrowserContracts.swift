import AppKit
import ExplorerCore

// The seams between the parts of a browser window. The window shell, the file views, the sidebar and the
// preview are built separately against these protocols, and tests replace any of them with a stand-in.
// Everything here lives on the main actor (the module's default).

// MARK: File views

/// What a window needs from a file view (columns, list, icons, gallery), whatever it looks like inside.
public protocol BrowserContentView: AnyObject {
    /// The view controller whose view shows the files.
    var viewController: NSViewController { get }
    var delegate: (any BrowserContentDelegate)? { get set }

    /// Shows a place from scratch, and selects these items once they are listed.
    func show(_ location: Location, selecting urls: [URL])
    /// The place shown now. In column view this is the deepest folder that has a column of its own.
    var location: Location { get }

    var sort: SortRule { get set }
    var showsHidden: Bool { get set }
    /// What the items are grouped by (Finder's Use Groups). A view without groups keeps `.none`.
    var group: GroupKey { get set }
    /// How the view's icons are arranged (Finder's Sort By > None and Snap to Grid, for icon view); nil for
    /// a view, or a place, whose items cannot be put by hand.
    var iconPlacement: IconPlacementMode? { get }
    /// List view's columns that can be shown and hidden, in Finder's order, with whether each is shown
    /// (View Options' "Show Columns"). Empty in the other views.
    var listColumnChoices: [(id: String, title: String, isShown: Bool)] { get }
    /// Shows or hides one of them, as the header's own menu does.
    func setListColumn(_ id: String, shown: Bool)
    /// The settings in force for the place shown, where the view knows of more than Explorer's own record
    /// of the place holds (icon view follows the options Finder keeps with a folder); nil otherwise. View
    /// Options shows these, and a change there starts from them.
    var optionsInForce: BrowserSettings? { get }
    /// Puts the icons by hand (where they are now, or onto the grid), or keeps them sorted again.
    func setIconPlacement(_ mode: IconPlacementMode)
    /// Finder's Clean Up and Clean Up Selection: icons put by hand go onto the grid.
    func cleanUpIcons(selectionOnly: Bool)
    /// Finder's Clean Up By: icons put by hand are set out once in the order of a key.
    func cleanUpIcons(by key: SortKey)

    /// Which items can be selected, where not every item can (the folder dialog's files): the others are
    /// drawn dimmed, and a click, the arrow keys, typing a name and Select All pass them by. Nil: every
    /// item can be selected. Set before the view first shows a place.
    var canSelectItem: ((FileItem) -> Bool)? { get set }

    /// The selected items, in the order the view shows them.
    var selectedItems: [FileItem] { get }
    /// Selects exactly these items (those that are listed) and scrolls the first one into view.
    func select(_ urls: [URL])
    /// What the status bar reports.
    var summary: ContentSummary { get }
    /// Puts the keyboard in the file view.
    func focus()

    /// Where an item is on screen, for Quick Look's zoom. Nil when it is not visible.
    func screenFrame(for url: URL) -> NSRect?
    /// The icon the view shows for an item, for Quick Look's zoom.
    func displayedIcon(for url: URL) -> NSImage?
    /// Hands a key press to the file view (Quick Look passes arrow keys on while its panel is open).
    /// Returns whether the view used it.
    func handleKey(_ event: NSEvent) -> Bool
    /// Stops listing and watching. Called once, when the window closes or another kind of view takes
    /// over; the view is not used again.
    func close()

    /// Starts renaming the selected item in place, when exactly one item is selected: its name becomes an
    /// editor. `text` is what the editor starts with (nil: the item's name). When the user commits the
    /// edit the delegate hears `content(_:rename:to:)`. Returns whether an editor opened.
    @discardableResult
    func beginRename(with text: String?) -> Bool
    /// The window's answer to `content(_:rename:to:)`: the item is at `newURL` now and is to be selected
    /// there, or (nil) it was not renamed and shows its old name again.
    func renameEnded(for url: URL, at newURL: URL?)
    /// Selects an item that was just made, as soon as the view lists it (it may take a moment to appear),
    /// and with `renaming` starts editing its name then, as Finder does for a new folder.
    func reveal(_ url: URL, renaming: Bool)
}

extension BrowserContentView {
    public var group: GroupKey {
        get { .none }
        set {}
    }

    /// A view without items to select (a page of its own) lets everything be selected.
    public var canSelectItem: ((FileItem) -> Bool)? {
        get { nil }
        set {}
    }

    public var iconPlacement: IconPlacementMode? { nil }
    public var listColumnChoices: [(id: String, title: String, isShown: Bool)] { [] }
    public func setListColumn(_ id: String, shown: Bool) {}
    public var optionsInForce: BrowserSettings? { nil }
    public func setIconPlacement(_ mode: IconPlacementMode) {}
    public func cleanUpIcons(selectionOnly: Bool) {}
    public func cleanUpIcons(by key: SortKey) {}

    @discardableResult
    public func beginRename(with text: String?) -> Bool { false }
    public func renameEnded(for url: URL, at newURL: URL?) {}
    public func reveal(_ url: URL, renaming: Bool) {}
}

/// How many items a file view holds and whether it is still reading them.
public nonisolated struct ContentSummary: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case loading
        case loaded
        case failed(ListingFailure)
    }

    public var state: State
    /// Items listed in the place shown (hidden ones are not counted unless they are shown).
    public var itemCount: Int
    public var selectedCount: Int

    public init(state: State = .loading, itemCount: Int = 0, selectedCount: Int = 0) {
        self.state = state
        self.itemCount = itemCount
        self.selectedCount = selectedCount
    }
}

/// Why the place a file view shows changed without the window asking for it.
public nonisolated enum LocationChangeReason: Sendable {
    /// The user moved through folders inside the view (selecting a folder in column view).
    case browsed
    /// The folder shown was renamed or moved on disk; the view followed it.
    case relocated
}

/// What a file view tells its window.
public protocol BrowserContentDelegate: AnyObject {
    func contentSelectionDidChange(_ content: any BrowserContentView)
    func contentSummaryDidChange(_ content: any BrowserContentView)
    /// The place shown changed from inside the view.
    func content(_ content: any BrowserContentView, didMoveTo location: Location, because reason: LocationChangeReason)
    /// The user asked to open items (double-click, Command-Down, Command-O), with the modifier keys held.
    /// The window decides what opening means: a folder is shown, a file goes to its app.
    func content(_ content: any BrowserContentView, open items: [FileItem], modifiers: NSEvent.ModifierFlags)
    /// The menu for a right-click on these items; an empty list means the background of the view.
    func content(_ content: any BrowserContentView, menuFor items: [FileItem]) -> NSMenu?
    /// The menu for a right-click on the background of one folder the view shows (a column of column
    /// view): what it offers for the place (New Folder, Paste Item, Get Info) is for that folder, which
    /// need not be the place shown.
    func content(_ content: any BrowserContentView, menuForBackgroundOf folder: URL) -> NSMenu?
    /// The user typed "/" or "~" in the file view. The window starts a path in the address bar with that
    /// character (file views check for these two before type-select sees the key).
    func content(_ content: any BrowserContentView, beginPathEntryWith text: String)
    /// The user pressed Space in the file view (and no type-select was in progress): open or close Quick Look.
    func contentToggleQuickLook(_ content: any BrowserContentView)
    /// The user edited an item's name in place and committed it. `name` is what was typed, as Finder shows
    /// names. The window checks it, asks what has to be asked, renames, and answers with
    /// `renameEnded(for:at:)`.
    func content(_ content: any BrowserContentView, rename item: FileItem, to name: String)
    /// Files were dropped on the view: `action` is what Finder's rules say the drop does, `folder` where
    /// they go (the folder shown, or a folder row they were dropped on). The window carries it out.
    func content(_ content: any BrowserContentView, drop urls: [URL], into folder: URL, action: DropAction)
    /// Files were dropped on an application's row or icon: they are opened with that application, as in
    /// Finder.
    func content(_ content: any BrowserContentView, open urls: [URL], withApplication app: URL)
    /// Files another app had promised (a Mail attachment, a photo from Photos) were dropped on the view
    /// and have been written by that app: here they are.
    func content(_ content: any BrowserContentView, receivedPromisedFiles urls: [URL])
    /// The user chose an order in the view itself (a click on a list's heading). The window makes it the
    /// place's order, as when it is chosen in a menu.
    func content(_ content: any BrowserContentView, didChooseSort rule: SortRule)
    /// A drag rested on a folder in the view and the folder springs open in the window: it is opened as for
    /// a double-click, and the window goes back to where it was if the drag ends without a drop in it
    /// (`SpringBack`).
    func content(_ content: any BrowserContentView, dragSprangOpen item: FileItem)
    /// A drag rested on a folder in the view and the view opened it in place (a list, the folder's rows under
    /// its own). `undo` closes it again: the window calls it if the drag ends without a drop in it.
    func content(_ content: any BrowserContentView, dragSprangOpenInPlace undo: @escaping () -> Void)
    /// A drag that had been over the view is over: dropped on the view (`dropped`), or dropped somewhere
    /// else or cancelled.
    func content(_ content: any BrowserContentView, dragEndedWithDrop dropped: Bool)
    /// Items dragged out of the view were dropped on the Trash in the Dock, which leaves them to the view
    /// they came from (`FileDrags.filesDroppedOnTrash`). The window moves them to the Trash, as for Move to
    /// Trash.
    func content(_ content: any BrowserContentView, draggedToTrash urls: [URL])
}

extension BrowserContentDelegate {
    public func content(_ content: any BrowserContentView, menuForBackgroundOf folder: URL) -> NSMenu? {
        self.content(content, menuFor: [])
    }
    public func content(_ content: any BrowserContentView, rename item: FileItem, to name: String) {}
    public func content(_ content: any BrowserContentView, drop urls: [URL], into folder: URL, action: DropAction) {}
    public func content(_ content: any BrowserContentView, open urls: [URL], withApplication app: URL) {}
    public func content(_ content: any BrowserContentView, receivedPromisedFiles urls: [URL]) {}
    public func content(_ content: any BrowserContentView, didChooseSort rule: SortRule) {}
    public func content(_ content: any BrowserContentView, dragSprangOpen item: FileItem) {
        self.content(content, open: [item], modifiers: [])
    }
    public func content(_ content: any BrowserContentView, dragSprangOpenInPlace undo: @escaping () -> Void) {}
    public func content(_ content: any BrowserContentView, dragEndedWithDrop dropped: Bool) {}
    public func content(_ content: any BrowserContentView, draggedToTrash urls: [URL]) {}
}

// MARK: Sidebar

/// The sidebar of a window: Finder's sections and rows, read from Finder's own lists.
public protocol SidebarComponent: AnyObject {
    var viewController: NSViewController { get }
    var delegate: (any SidebarComponentDelegate)? { get set }
    /// Highlights the row for this place, or no row when none matches.
    func showCurrent(_ location: Location)
    /// The volume `url` is on, when Finder offers Eject for it (every volume but the startup disk): where
    /// it is mounted and what it is called. For File > Eject.
    func ejectableVolume(containing url: URL) -> (url: URL, name: String)?
    /// Ejects the volume mounted at `url`, as its row's eject button does (with the question about a disk
    /// of several volumes, and macOS's own dialog when the disk is in use).
    func ejectVolume(at url: URL, named name: String)
    /// Whether favourites can be added from here (Finder's list can be changed).
    var canAddFavorites: Bool { get }
    /// File > Add to Sidebar: adds files and folders to the end of the favourites (after the user's
    /// one-time yes to changing Finder's list).
    func addFavorites(_ urls: [URL])
    /// Whether a server's volume is connected (the search bar then offers "Network", as Finder's).
    var hasServerVolumes: Bool { get }
    /// True to leave AirDrop's row out, where nothing could be done with it (the folder dialog).
    var leavesOutAirDrop: Bool { get set }
    /// True in the folder dialog, which opens no file and has no tabs: a favourite that is a file is shown in
    /// its folder, and a row's menu opens its place in the dialog itself.
    var isInFolderDialog: Bool { get set }
}

extension SidebarComponent {
    public func ejectableVolume(containing url: URL) -> (url: URL, name: String)? { nil }
    public func ejectVolume(at url: URL, named name: String) {}
    public var canAddFavorites: Bool { false }
    public func addFavorites(_ urls: [URL]) {}
    public var hasServerVolumes: Bool { false }
    public var leavesOutAirDrop: Bool {
        get { false }
        set {}
    }
    public var isInFolderDialog: Bool {
        get { false }
        set {}
    }
}

public protocol SidebarComponentDelegate: AnyObject {
    /// The user clicked a row that is a place to show, with the modifier keys held (Command opens a tab).
    /// Rows that are not places (AirDrop, an eject button) are handled by the sidebar itself.
    func sidebar(_ sidebar: any SidebarComponent, didChoose location: Location, modifiers: NSEvent.ModifierFlags)
    /// "Show in Enclosing Folder" was chosen from a row's menu: show the folder that holds `url`, with
    /// `url` selected in it.
    func sidebar(_ sidebar: any SidebarComponent, reveal url: URL)
    /// Files were dropped on a folder's or a disk's row: copied or moved there, as Finder's rules say.
    func sidebar(_ sidebar: any SidebarComponent, drop urls: [URL], into folder: URL, action: DropAction)
    /// Files were dropped on the Trash's row: they go to the Trash.
    func sidebar(_ sidebar: any SidebarComponent, trash urls: [URL])
    /// "Empty Trash" was chosen from the Trash row's menu.
    func sidebarEmptyTrash(_ sidebar: any SidebarComponent)
    /// Files were dropped on a tag's row: they get that tag.
    func sidebar(_ sidebar: any SidebarComponent, tag urls: [URL], with name: String)
    /// Files were dropped on the Filing row: where they belong is asked about, on the Filing page.
    func sidebar(_ sidebar: any SidebarComponent, suggestPlacesFor urls: [URL])
    /// A drag rested on a row that is a place and the place springs open: it is shown as for a click, and
    /// the window goes back to where it was if the drag ends without a drop in it (`SpringBack`).
    func sidebar(_ sidebar: any SidebarComponent, dragSprangOpen location: Location)
    /// A drag that had been over the sidebar is over: dropped on the sidebar (`dropped`), or dropped
    /// somewhere else or cancelled.
    func sidebar(_ sidebar: any SidebarComponent, dragEndedWithDrop dropped: Bool)
}

extension SidebarComponentDelegate {
    public func sidebar(_ sidebar: any SidebarComponent, reveal url: URL) {}
    public func sidebar(_ sidebar: any SidebarComponent, tag urls: [URL], with name: String) {}
    public func sidebar(_ sidebar: any SidebarComponent, drop urls: [URL], into folder: URL, action: DropAction) {}
    public func sidebar(_ sidebar: any SidebarComponent, trash urls: [URL]) {}
    public func sidebarEmptyTrash(_ sidebar: any SidebarComponent) {}
    public func sidebar(_ sidebar: any SidebarComponent, suggestPlacesFor urls: [URL]) {}
    public func sidebar(_ sidebar: any SidebarComponent, dragSprangOpen location: Location) {
        self.sidebar(sidebar, didChoose: location, modifiers: [])
    }
    public func sidebar(_ sidebar: any SidebarComponent, dragEndedWithDrop dropped: Bool) {}
}

// MARK: Preview

/// The preview of the selection: one item's preview with its details, a summary for several, an empty
/// state for none. Used as the window's preview pane and as the last pane of column view.
public protocol PreviewComponent: AnyObject {
    var viewController: NSViewController { get }
    func show(_ items: [FileItem])
    /// Lets go of the preview for good; called once when its window closes.
    func close()
    /// Gallery view's form of the pane: the item's icon small beside its name, no picture (the item is
    /// large in the gallery itself).
    func setGalleryForm(_ isGallery: Bool)
    /// What View > Show Preview Options offers for the item previewed now: its kind (Finder's Kind) and the
    /// captions of every line its Information can show, switched off ones included. Nil while nothing with
    /// lines is previewed.
    var previewOptions: (kind: String, captions: [String])? { get }
    /// The Option key went down or up while the window was in front: Rotate Left is Rotate Right meanwhile.
    func optionKeyChanged(_ isHeld: Bool)
}

public extension PreviewComponent {
    func setGalleryForm(_ isGallery: Bool) {}
    var previewOptions: (kind: String, captions: [String])? { nil }
    func optionKeyChanged(_ isHeld: Bool) {}
}

public extension Notification.Name {
    /// Posted by a preview when what Show Preview Options offers for it changed (another item, its lines
    /// read). The object is the preview's view controller.
    static let previewOptionsDidChange = Notification.Name("ExplorerPreviewOptionsDidChange")
}

// MARK: Quick Look

/// What Quick Look needs from the window it previews for.
public protocol QuickLookSource: AnyObject {
    /// The items to preview: the selection, in view order.
    var quickLookItems: [FileItem] { get }
    func quickLookFrame(for url: URL) -> NSRect?
    func quickLookIcon(for url: URL) -> NSImage?
    /// Arrow keys pressed while the panel is open go to the file view, so the selection moves under it.
    func quickLookHandleKey(_ event: NSEvent) -> Bool
}

/// Drives the system's Quick Look panel for one window.
public protocol QuickLookComponent: AnyObject {
    var isShowing: Bool { get }
    /// Space or Command-Y: opens the panel on the selection, or closes it.
    func toggle()
    /// Finder's Slideshow (Option-Command-Y): the panel over the whole screen, on the selection.
    func slideshow()
    /// The selection changed; an open panel follows it.
    func selectionDidChange()
    /// AppKit asks the window in front whether it will drive the panel, then tells it when that starts and
    /// ends. The window controller passes those three calls on.
    func acceptsControl() -> Bool
    func beginControl()
    func endControl()
    /// The window is closing: let go of the panel if this window is driving it.
    func close()
}

extension QuickLookComponent {
    public func slideshow() { toggle() }
}

// MARK: Putting a window together

/// Makes the parts of a browser window. The app's factory makes the real ones; tests pass stand-ins, so
/// each part can be built and tested without the others.
public protocol BrowserComponentFactory {
    func makeContentView(_ style: ViewStyle, services: AppServices) -> any BrowserContentView
    func makeSidebar(services: AppServices) -> any SidebarComponent
    func makePreview(services: AppServices) -> any PreviewComponent
    func makeQuickLook(for source: any QuickLookSource, services: AppServices) -> any QuickLookComponent
}
