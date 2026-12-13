import AppKit
import ExplorerCore
import ExplorerSearch
import ExplorerSystem
import Quartz

// What the views ask the rest of the app for: live items for a place, icons, where a place sits among the
// sidebar's places, and settings. Protocols, so tests can script them.

/// Makes the live source of items for a place. The app's implementation reads and watches folders, runs
/// Spotlight queries and lists volumes; tests return scripted sources.
public protocol ItemSourceProviding {
    /// Never nil: a place that cannot be listed gives a source that reports why (`.failed`).
    func source(for location: Location) -> any ItemSource
    /// Reads the dates files were last opened (Spotlight's record), for lists that show or sort by Date
    /// Last Opened. Nil: those dates are not available (the column then shows what the items came with).
    var lastOpenedReader: ItemList.LastOpenedReader? { get }
}

extension ItemSourceProviding {
    public var lastOpenedReader: ItemList.LastOpenedReader? { nil }

    /// The live list of a place, sorted and filtered: what a file view shows. Not started yet.
    public func list(for location: Location, sort: SortRule, showsHidden: Bool) -> ItemList {
        let list = ItemList(source: source(for: location), sort: sort, showsHidden: showsHidden)
        // What a search finds comes with its date last opened (the query carries it, see
        // `LiveSources.request`), so only the items of folders are asked about one by one. One such lookup
        // takes about a quarter of a millisecond, and few of the files a search finds have such a date:
        // asked file by file, a search with 100,000 results would keep a thread busy for half a minute to
        // learn next to nothing.
        list.lastOpenedReader = location.isSearch ? nil : lastOpenedReader
        return list
    }
}

/// Icons for file rows. Nothing here reads the disk on the main thread.
public protocol IconProviding {
    /// The icon for the item's type (folder, PDF, application), available at once.
    func typeIcon(for item: FileItem) -> NSImage
    /// The item's own icon when one was loaded before (so a reused row does not flicker), else nil.
    func cachedIcon(for item: FileItem, pointSize: CGFloat, scale: CGFloat) -> NSImage?
    /// The item's own icon (an app's, a volume's, a custom folder icon), read off the main thread and kept
    /// in a cache. Nil when it could not be read.
    func icon(for item: FileItem, pointSize: CGFloat, scale: CGFloat) async -> NSImage?
    /// A thumbnail of the item's contents, for icon and gallery views and the preview. Nil when the file
    /// has none.
    func thumbnail(for item: FileItem, pointSize: CGSize, scale: CGFloat) async -> NSImage?
}

/// Where folders sit among the sidebar's places.
public protocol PlacesProviding {
    /// The folder column view starts from when showing `folder`: the nearest enclosing sidebar favourite or
    /// volume, as in Finder. Answered from what is already known; never reads the disk.
    func root(for folder: URL) -> URL
    /// The name the sidebar shows for `folder` when the folder is one of its rows (a favourite, a volume, the
    /// home folder, iCloud Drive); nil when it is none. Answered from what is already known; never reads the
    /// disk.
    func rowName(of folder: URL) -> String?
}

extension PlacesProviding {
    public func rowName(of folder: URL) -> String? { nil }
}

/// The colours of tags. A file carries only the names of its tags; which colour a name has is in Finder's
/// tag list.
public protocol TagColorProviding {
    /// Finder's label number for a tag name: 0 no colour, 1 grey, 2 green, 3 purple, 4 blue, 5 yellow,
    /// 6 red, 7 orange.
    func labelNumber(forTag name: String) -> Int
    /// The user's tags by name, in the order Finder lists them. None where that is not known.
    var tagNames: [String] { get }
}

extension TagColorProviding {
    public var tagNames: [String] { [] }
}

/// The colour of a tag dot for each label number.
public enum TagPalette {
    public static func color(forLabelNumber number: Int) -> NSColor? {
        switch number {
        case 1: return .systemGray
        case 2: return .systemGreen
        case 3: return .systemPurple
        case 4: return .systemBlue
        case 5: return .systemYellow
        case 6: return .systemRed
        case 7: return .systemOrange
        default: return nil
        }
    }
}

/// The system's shared Quick Look panel, behind a seam so that tests never create or show it. One window at
/// a time drives the panel; AppKit finds that window through the responder chain when the panel is shown.
public protocol QuickLookPanelPresenting: AnyObject {
    var isVisible: Bool { get }
    func show()
    /// Shows the panel over the whole screen (Finder's Slideshow).
    func showFullScreen()
    func hide()
    /// The object that supplies the items and answers the panel's questions. The panel does not retain it:
    /// whoever sets it must set nil again before going away.
    func setController(_ controller: (any QLPreviewPanelDataSource & QLPreviewPanelDelegate)?)
    func reloadData()
    var currentIndex: Int { get set }
}

/// How a new-window target (`NewWindowTarget`, from Finder's setting) is written into Explorer's settings.
/// (`nonisolated`: an extension written in this module would otherwise make its members main-actor only.)
nonisolated extension NewWindowTarget {
    var stored: String {
        switch self {
        case .recents: return "recents"
        case .home: return "home"
        case .desktop: return "desktop"
        case .documents: return "documents"
        case .computer: return "computer"
        case .iCloudDrive: return "icloud"
        case .folder(let url): return "folder:" + url.path
        }
    }

    init?(stored: String) {
        switch stored {
        case "recents": self = .recents
        case "home": self = .home
        case "desktop": self = .desktop
        case "documents": self = .documents
        case "computer": self = .computer
        case "icloud": self = .iCloudDrive
        default:
            guard stored.hasPrefix("folder:") else { return nil }
            self = .folder(URL(fileURLWithPath: String(stored.dropFirst("folder:".count)), isDirectory: true))
        }
    }
}

/// Explorer's own settings for browsing. The defaults are Finder's defaults; at first launch they are
/// replaced by what the user's Finder is set to, and from then on they are Explorer's (Finder's settings are
/// never written).
public nonisolated struct BrowserSettings: Equatable, Sendable {
    /// The view a new window starts in.
    public var viewStyle: ViewStyle = .icon
    public var showsSidebar = true
    public var showsPathBar = false
    /// The path (the address bar) stands along the foot of the window, where Finder has its path bar, and not
    /// in the toolbar. So this is how the app is: nothing stores it and nothing in the app switches it off.
    /// The toolbar's own place for the bar is still built, and tests of that layout say false here.
    public var showsPathAtBottom = true
    public var showsStatusBar = false
    public var showsPreviewPane = false
    /// Explorer's own switch (Shift-Command-Period); Finder's hidden-files setting is not followed.
    public var showsHiddenFiles = false
    /// Finder's "Keep folders on top: In windows when sorting by name".
    public var keepsFoldersOnTop = false
    /// Finder's "Open folders in tabs instead of new windows".
    public var opensFoldersInTabs = true
    public var newWindowTarget: NewWindowTarget = .recents
    public var columnTextSize: CGFloat = 13
    public var listTextSize: CGFloat = 13
    public var iconTextSize: CGFloat = 12
    /// Finder's "Icon size" and "Grid spacing" for icon view (its View Options), in points.
    public var iconViewIconSize: CGFloat = 64
    public var iconGridSpacing: CGFloat = 54
    /// Finder's "Label position" for icon view: the names under the icons (true), or to their right.
    public var iconLabelOnBottom = true
    /// Finder's "Show item info" for icon view: a second line under a name (how many items a folder
    /// holds, a picture's size in pixels).
    public var iconShowsItemInfo = false
    /// The icon view's background colour as "#RRGGBB"; nil for the window's own (Finder's "Default").
    public var iconBackground: String?
    /// The width a new column starts with.
    public var columnWidth: CGFloat = 245
    /// Whether column view shows the preview of a selected file as its last pane.
    public var columnShowsPreview = true
    /// Finder's "Show icon preview", per view: a file's icon is a small picture of its contents.
    public var columnShowsThumbnails = true
    public var listShowsThumbnails = true
    public var iconShowsThumbnails = true
    public var sidebarWidth: CGFloat = 180
    public var previewPaneWidth: CGFloat = 250
    /// Gallery view's preview pane: shown or not, and its width (Finder keeps both apart from the other
    /// views' pane).
    public var galleryShowsPreview = true
    /// Gallery view's "Thumbnail size": how large the strip's thumbnails are, in points.
    public var galleryThumbnailSize: CGFloat = 48
    /// Gallery view's "Show icon preview": the strip shows pictures of the files' contents.
    public var galleryShowsThumbnails = true
    public var galleryPreviewWidth: CGFloat = 250
    /// Whether the preview shows its full list of lines ("Show Less" offered) or the short one ("Show
    /// More" offered). Finder's at first use; Explorer's own after.
    public var previewShowsMore = false
    /// "Today at 10:30" in date columns.
    public var usesRelativeDates = true
    /// Finder's "Calculate all sizes" (list view): folders show the sizes of everything in them, added up.
    public var listCalculatesAllSizes = false
    /// Finder's "Resize columns to fit filenames" (column view): each column is as wide as its longest
    /// name needs.
    public var columnResizesToFitNames = false
    /// Reopen the windows and tabs that were open at the last quit. Off unless it is switched on in
    /// Explorer's Settings: Explorer starts with one new window.
    public var reopensWindows = false
    /// Return (and Enter) open the selection instead of renaming it, as in Windows; F2 renames either way.
    /// On unless it is switched off in Explorer's Settings, which makes Return rename, as in Finder.
    public var returnOpens = true
    /// Finder's "Show warning before changing an extension".
    public var warnsBeforeChangingExtension = true
    /// Finder's "Show warning before emptying the Trash". Followed, never stored.
    public var warnsBeforeEmptyingTrash = true
    /// Finder's "Show warning before removing from iCloud Drive". Followed, never stored.
    public var warnsBeforeRemovingFromICloudDrive = true
    /// The attributes kept in the pop-up of the search rows besides Finder's six (taken from "Other…").
    public var searchMenuAttributes: [SearchAttribute] = []
    /// How a search typed in the search field finds things: the kind chosen last, in any window.
    public var searchKind: SearchKind = .spotlight
    /// View > Show Preview Options: the lines of the preview's Information that are switched off, by kind
    /// of file (Finder's Kind, such as "PDF document") and by the line's caption.
    public var previewHiddenLines: [String: [String]] = [:]
    /// The tags of the tag row in the File and shortcut menus, in order, and of Control-1 to Control-7
    /// (Finder's `FavoriteTagNames`; the seven colour tags when Finder has none). Followed, never stored.
    public var favoriteTagNames = BrowserSettings.colourTagNames

    /// Finder's seven colour tags, in the order of its menus.
    public static let colourTagNames = ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"]

    /// The settings Explorer follows from Finder that the user has since changed in Explorer's own View
    /// Options: those are Explorer's own from then on, and Finder's are no longer followed for them. Their
    /// names are the names of the properties ("columnTextSize").
    public var ownSettings: Set<String> = []

    public init() {}

    /// The names of the options a place has for itself once one of them is changed there, for a kind of
    /// view: the ones Finder keeps with each folder. Column view has none: its options are every place's.
    static func placeOptionNames(for style: ViewStyle) -> [String] {
        switch style {
        case .icon:
            return ["iconViewIconSize", "iconGridSpacing", "iconTextSize", "iconLabelOnBottom", "iconShowsItemInfo",
                    "iconShowsThumbnails", "iconBackground"]
        case .list: return ["listTextSize", "usesRelativeDates", "listCalculatesAllSizes", "listShowsThumbnails"]
        case .gallery: return ["galleryThumbnailSize", "galleryShowsThumbnails"]
        case .column: return []
        }
    }

    /// Those options as these settings have them, by name, as they are stored.
    func placeOptions(for style: ViewStyle) -> [String: Any] {
        let all = dictionary()
        var options: [String: Any] = [:]
        for name in Self.placeOptionNames(for: style) { options[name] = all[name] }
        return options
    }

    /// These settings with a place's own options written over the general ones.
    func with(placeOptions options: [String: Any]?) -> BrowserSettings {
        guard let options, !options.isEmpty else { return self }
        return BrowserSettings(dictionary: options, startingFrom: self)
    }

    func dictionary() -> [String: Any] {
        [
            "viewStyle": viewStyle.rawValue, "showsSidebar": showsSidebar, "showsPathBar": showsPathBar,
            "showsStatusBar": showsStatusBar, "showsPreviewPane": showsPreviewPane,
            "showsHiddenFiles": showsHiddenFiles, "keepsFoldersOnTop": keepsFoldersOnTop,
            "opensFoldersInTabs": opensFoldersInTabs, "newWindowTarget": newWindowTarget.stored,
            "columnTextSize": Double(columnTextSize), "listTextSize": Double(listTextSize),
            "iconTextSize": Double(iconTextSize), "columnWidth": Double(columnWidth),
            "columnShowsPreview": columnShowsPreview, "sidebarWidth": Double(sidebarWidth),
            "previewPaneWidth": Double(previewPaneWidth), "usesRelativeDates": usesRelativeDates,
            Self.reopensWindowsKey: reopensWindows, Self.returnOpensKey: returnOpens, "columnShowsThumbnails": columnShowsThumbnails,
            "listShowsThumbnails": listShowsThumbnails, "iconShowsThumbnails": iconShowsThumbnails,
            "listCalculatesAllSizes": listCalculatesAllSizes, "columnResizesToFitNames": columnResizesToFitNames,
            "warnsBeforeChangingExtension": warnsBeforeChangingExtension,
            "iconViewIconSize": Double(iconViewIconSize), "iconGridSpacing": Double(iconGridSpacing),
            "iconLabelOnBottom": iconLabelOnBottom, "iconShowsItemInfo": iconShowsItemInfo, "iconBackground": iconBackground ?? "",
            "searchMenuAttributes": (try? JSONEncoder().encode(searchMenuAttributes)) ?? Data(),
            "previewShowsMore": previewShowsMore, "previewHiddenLines": previewHiddenLines,
            "galleryShowsPreview": galleryShowsPreview, "galleryPreviewWidth": Double(galleryPreviewWidth),
            "galleryThumbnailSize": Double(galleryThumbnailSize), "galleryShowsThumbnails": galleryShowsThumbnails,
            "ownSettings": ownSettings.sorted(), "searchKind": searchKind.rawValue,
        ]
    }

    /// The name "Reopen windows from last time" is stored under. A new one since 2026-11-26, when it went
    /// from on to off unless chosen: what was stored under the old name ("reopensWindows", written as on
    /// with every other setting) is not followed.
    static let reopensWindowsKey = "reopensWindowsFromLastTime"

    /// The name "Return opens the selected item" is stored under. A new one since 2026-11-28, when it went
    /// from off to on unless chosen: what was stored under the old name ("returnOpens", written as off with
    /// every other setting) is not followed.
    static let returnOpensKey = "returnOpensSelection"

    /// Reads what `dictionary()` wrote. A missing or malformed value keeps its default, so settings added
    /// later never reset the ones already saved.
    init(dictionary: [String: Any], startingFrom seed: BrowserSettings) {
        self = seed
        func bool(_ key: String, _ path: WritableKeyPath<BrowserSettings, Bool>) {
            if let value = dictionary[key] as? Bool { self[keyPath: path] = value }
        }
        func size(_ key: String, _ path: WritableKeyPath<BrowserSettings, CGFloat>) {
            if let value = dictionary[key] as? Double, value.isFinite, value > 0 { self[keyPath: path] = CGFloat(value) }
        }
        if let raw = dictionary["viewStyle"] as? String, let style = ViewStyle(rawValue: raw) { viewStyle = style }
        if let raw = dictionary["newWindowTarget"] as? String, let target = NewWindowTarget(stored: raw) {
            newWindowTarget = target
        }
        bool("showsSidebar", \.showsSidebar)
        bool("showsPathBar", \.showsPathBar)
        bool("showsStatusBar", \.showsStatusBar)
        bool("showsPreviewPane", \.showsPreviewPane)
        bool("showsHiddenFiles", \.showsHiddenFiles)
        bool("keepsFoldersOnTop", \.keepsFoldersOnTop)
        bool("opensFoldersInTabs", \.opensFoldersInTabs)
        bool("columnShowsPreview", \.columnShowsPreview)
        bool("usesRelativeDates", \.usesRelativeDates)
        bool(Self.reopensWindowsKey, \.reopensWindows)
        bool(Self.returnOpensKey, \.returnOpens)
        bool("columnShowsThumbnails", \.columnShowsThumbnails)
        bool("listShowsThumbnails", \.listShowsThumbnails)
        bool("listCalculatesAllSizes", \.listCalculatesAllSizes)
        bool("columnResizesToFitNames", \.columnResizesToFitNames)
        bool("iconShowsThumbnails", \.iconShowsThumbnails)
        bool("iconLabelOnBottom", \.iconLabelOnBottom)
        bool("iconShowsItemInfo", \.iconShowsItemInfo)
        if let colour = dictionary["iconBackground"] as? String { iconBackground = colour.isEmpty ? nil : colour }
        bool("warnsBeforeChangingExtension", \.warnsBeforeChangingExtension)
        bool("previewShowsMore", \.previewShowsMore)
        bool("galleryShowsPreview", \.galleryShowsPreview)
        bool("galleryShowsThumbnails", \.galleryShowsThumbnails)
        size("galleryThumbnailSize", \.galleryThumbnailSize)
        size("columnTextSize", \.columnTextSize)
        size("listTextSize", \.listTextSize)
        size("iconTextSize", \.iconTextSize)
        size("columnWidth", \.columnWidth)
        size("sidebarWidth", \.sidebarWidth)
        size("previewPaneWidth", \.previewPaneWidth)
        size("galleryPreviewWidth", \.galleryPreviewWidth)
        size("iconViewIconSize", \.iconViewIconSize)
        size("iconGridSpacing", \.iconGridSpacing)
        if let hidden = dictionary["previewHiddenLines"] as? [String: [String]] { previewHiddenLines = hidden }
        if let data = dictionary["searchMenuAttributes"] as? Data, let menu = try? JSONDecoder().decode([SearchAttribute].self, from: data) {
            searchMenuAttributes = menu
        }
        if let own = dictionary["ownSettings"] as? [String] { ownSettings = Set(own) }
        if let raw = dictionary["searchKind"] as? String, let kind = SearchKind(rawValue: raw) { searchKind = kind }
    }
}

/// Holds the settings, saves every change and tells whoever is listening.
public final class SettingsStore {
    static let key = "BrowserSettings"

    public private(set) var current: BrowserSettings
    /// True when nothing had been saved before, which is when the app copies Finder's settings in.
    public let isFirstUse: Bool
    private let store: any KeyValueStoring
    private var observers: [(owner: () -> AnyObject?, handler: (BrowserSettings) -> Void)] = []

    /// `store` is the app's user defaults in the app and memory in tests.
    public init(store: any KeyValueStoring, seed: BrowserSettings = BrowserSettings()) {
        self.store = store
        if let saved = store.dictionary(forKey: Self.key) {
            current = BrowserSettings(dictionary: saved, startingFrom: seed)
            isFirstUse = false
        } else {
            current = seed
            isFirstUse = true
        }
    }

    /// Changes settings, saves them, and calls every observer when something really changed.
    public func update(_ change: (inout BrowserSettings) -> Void) {
        var next = current
        change(&next)
        guard next != current else { return }
        current = next
        store.set(next.dictionary(), forKey: Self.key)
        observers.removeAll { $0.owner() == nil }
        for observer in observers { observer.handler(next) }
    }

    /// Calls `handler` after every change for as long as `owner` is alive: with the general settings, also
    /// when what changed was a place's own options (a view asks `inForce` for its place).
    public func observe(_ owner: AnyObject, handler: @escaping (BrowserSettings) -> Void) {
        observers.append((owner: { [weak owner] in owner }, handler: handler))
    }

    // MARK: A place's own options

    /// The record of what each place has of its own (kept in the same store as the settings).
    var viewMemory: ViewMemory { ViewMemory(store: store) }

    /// The settings in force for a place shown in a kind of view: the general ones, with the options the
    /// place has of its own written over them.
    public func inForce(at location: Location?, in style: ViewStyle) -> BrowserSettings {
        guard let location else { return current }
        return current.with(placeOptions: viewMemory.options(of: location, in: style))
    }

    /// True when a place has options of its own in a kind of view.
    public func hasOptions(at location: Location, in style: ViewStyle) -> Bool {
        viewMemory.options(of: location, in: style) != nil
    }

    /// Changes options of a kind of view at one place. They are the place's own from then on: all of that
    /// view's options as they are in force there (`starting`, from a view that knows of more than the
    /// record holds, else `inForce`), with the change; other places keep theirs. Observers are told. A
    /// place without a record of its own, and column view, change the general settings.
    public func update(at location: Location, in style: ViewStyle, startingFrom starting: BrowserSettings? = nil,
                       _ change: (inout BrowserSettings) -> Void) {
        guard ViewMemory.name(of: location) != nil, !BrowserSettings.placeOptionNames(for: style).isEmpty else {
            update(change)
            return
        }
        var next = starting ?? inForce(at: location, in: style)
        change(&next)
        viewMemory.rememberOptions(next.placeOptions(for: style), of: location, in: style)
        announce()
    }

    /// Tells every observer to read its settings again: a place's own options changed.
    public func announce() {
        observers.removeAll { $0.owner() == nil }
        for observer in observers { observer.handler(current) }
    }
}
