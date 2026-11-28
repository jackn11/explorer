import ExplorerCore
import Foundation

/// A read-only snapshot of the Finder and system settings Explorer follows, so that it starts out behaving
/// like the user's Finder: the same default view, the same bars shown, the same columns, the same warnings.
///
/// Explorer never writes these settings. `init(finder:global:)` does all the parsing from plain
/// dictionaries; `load()` fills those dictionaries from the live preferences.
///
/// **Where the defaults come from.** When a key is unset Finder uses a built-in default. Unless a comment
/// says otherwise, the defaults below were read on 2026-11-24 from the table of preference keys and
/// default values that Finder 27.0 (macOS 27.0, build 26A428) builds at start-up, in its own binary
/// (`/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder`): each entry stores the key, its
/// default and its type, and the same key index is used wherever Finder reads the setting.
///
/// **Where the four-character codes come from.** Recorded next to each code below (`ViewStyle`'s four are
/// in `preferredViewStyle`).
public struct FinderPreferences: Sendable, Equatable {
    // MARK: Windows

    /// The view new folders open in (`FXPreferredViewStyle`; Finder's default: icons).
    ///
    /// Codes (`ViewStyle`'s raw values): `icnv` icons, `Nlsv` list, `clmv` columns, `glyv` gallery.
    /// Established from Finder 27.0's binary: one function turns the stored code into the View menu's
    /// position (`Nlsv` 1, `clmv` 2, `glyv` 3, anything else 0; the menu reads as Icons, as List, as
    /// Columns, as Gallery), and another turns it into the scripting codes that `Finder.sdef` in Finder's
    /// Resources names (`Nlsv` to `lsvw` "list view", `clmv` to `clvw` "column view", `glyv` to `flvw`
    /// "flow view", anything else to `icnv` "icon view"). A code Finder does not know shows as icons, here
    /// too.
    public var preferredViewStyle: ViewStyle
    /// View > Show Path Bar (`ShowPathbar`; default off).
    public var showsPathBar: Bool
    /// View > Show Status Bar (`ShowStatusBar`; default off).
    public var showsStatusBar: Bool
    /// View > Show Sidebar (`ShowSidebar`; default on).
    public var showsSidebar: Bool
    /// View > Show Preview (`ShowPreviewPane`; default off).
    public var showsPreviewPane: Bool
    /// Whether the preview shows its full list of lines, "Show Less" being offered
    /// (`PreviewPaneInfoExpanded`; default off).
    public var previewShowsMore: Bool
    /// The sidebar's width in points (`SidebarWidth2`). Nil when Finder has stored none (its built-in
    /// default is -1, "no width"; the split view's own sidebar width applies then).
    public var sidebarWidth: Double?
    /// The preview pane's width in points (`PreviewPaneWidth`; default 250).
    public var previewPaneWidth: Double
    /// The preview pane's width in gallery view (`PreviewPaneGalleryWidth`; default 250).
    public var galleryPreviewPaneWidth: Double
    /// What a new window shows (`NewWindowTarget`, `NewWindowTargetPath`).
    public var newWindowTarget: NewWindowTarget
    /// "Open folders in tabs instead of new windows" (`FinderSpawnTab`; default on).
    public var opensFoldersInTabs: Bool

    // MARK: Advanced

    /// "Keep folders on top: In windows when sorting by name" (`_FXSortFoldersFirst`; default off).
    public var keepsFoldersOnTop: Bool
    /// "Show all filename extensions" (`AppleShowAllExtensions`; default off). The switch is stored in the
    /// global domain; Finder reads it through its own domain, which falls back to the global one, so a
    /// value in Finder's domain wins here as well.
    public var showsAllExtensions: Bool
    /// "Show warning before changing an extension" (`FXEnableExtensionChangeWarning`; default on).
    public var warnsBeforeChangingExtension: Bool
    /// "Show warning before emptying the Trash" (`WarnOnEmptyTrash`; default on).
    public var warnsBeforeEmptyingTrash: Bool
    /// "Show warning before removing from iCloud Drive" (`FXEnableRemoveFromICloudDriveWarning`;
    /// default on).
    public var warnsBeforeRemovingFromICloudDrive: Bool
    /// "When performing a search" (`FXDefaultSearchScope`; default: Search This Mac).
    public var defaultSearchScope: SearchScope
    /// The scope the last search used (`FXLastSearchScope`; default: the current folder). Only this Mac
    /// and the current folder are kept; any other stored scope reads as the default.
    public var lastSearchScope: SearchScope

    // MARK: Views

    /// How items are grouped (`FXPreferredGroupBy`; default: not grouped, View > Use Groups off).
    public var groupBy: GroupBy
    /// The grouping View > Use Groups switches on (`FXArrangeGroupViewBy`; default: Name). That this key
    /// is the remembered choice rather than the active one was observed on macOS 27.0 (it says Name while
    /// Use Groups is off and `FXPreferredGroupBy` is unset); it is not documented.
    public var groupByWhenEnabled: GroupBy
    /// List view's options (`StandardViewSettings` > `ExtendedListViewSettingsV2`, or the older
    /// `ListViewSettings`).
    public var listView: ListViewOptions
    /// Column view's options (`StandardViewOptions` > `ColumnViewOptions`).
    public var columnView: ColumnViewOptions
    /// Icon view's options (`StandardViewSettings` > `IconViewSettings`).
    public var iconView: IconViewOptions
    /// Gallery view's options (`StandardViewSettings` > `GalleryViewSettings`).
    public var galleryView: GalleryViewOptions

    // MARK: Tags, dragging, sidebar

    /// The tags in the File and shortcut menus, in order (`FavoriteTagNames`, without its empty
    /// placeholder entries). Empty when unset: Finder then offers the seven colour tags, which
    /// `SidebarTags.standardLabels(from:)` gives in the same order.
    public var favoriteTagNames: [String]
    /// Spring-loaded folders (global `com.apple.springing.enabled` and `com.apple.springing.delay`).
    public var springLoading: SpringLoading
    /// The system's sidebar icon size (global `NSTableViewDefaultSizeMode`).
    public var sidebarIconSize: SidebarIconSize

    /// The scope a new search starts in: the default scope, or the last one used when the setting says
    /// "Use the Previous Search Scope" (Finder 27.0 has a function doing exactly this substitution).
    public var initialSearchScope: SearchScope {
        defaultSearchScope == .previousScope ? lastSearchScope : defaultSearchScope
    }

    /// How a list view starts out sorted: its saved sort column in that column's direction, with folders
    /// first when the Advanced setting says so.
    public var listSortOrder: SortRule {
        let column = listView.columns.first { $0.identifier == listView.sortColumn }
        let key = FinderColumn.sortKey(for: listView.sortColumn) ?? .name
        return SortRule(key: key, ascending: column?.ascending ?? key.startsAscending, foldersFirst: keepsFoldersOnTop)
    }

    // MARK: Parsing

    /// Parses the two preference dictionaries: `finder` holds values of the `com.apple.finder` domain,
    /// `global` those of the global domain. Keys that are missing or hold something of the wrong shape
    /// take Finder's default; nothing here fails.
    public init(finder: [String: Any], global: [String: Any]) {
        preferredViewStyle = PreferenceValue.fourCharCode(finder["FXPreferredViewStyle"]).flatMap(ViewStyle.init(rawValue:)) ?? .icon
        showsPathBar = PreferenceValue.bool(finder["ShowPathbar"]) ?? false
        showsStatusBar = PreferenceValue.bool(finder["ShowStatusBar"]) ?? false
        showsSidebar = PreferenceValue.bool(finder["ShowSidebar"]) ?? true
        showsPreviewPane = PreferenceValue.bool(finder["ShowPreviewPane"]) ?? false
        previewShowsMore = PreferenceValue.bool(finder["PreviewPaneInfoExpanded"]) ?? false
        sidebarWidth = PreferenceValue.double(finder["SidebarWidth2"]).flatMap { $0 > 0 ? $0 : nil }
        previewPaneWidth = PreferenceValue.double(finder["PreviewPaneWidth"]).flatMap { $0 > 0 ? $0 : nil } ?? 250
        galleryPreviewPaneWidth = PreferenceValue.double(finder["PreviewPaneGalleryWidth"]).flatMap { $0 > 0 ? $0 : nil } ?? 250
        newWindowTarget = NewWindowTarget(code: finder["NewWindowTarget"], path: finder["NewWindowTargetPath"])
        opensFoldersInTabs = PreferenceValue.bool(finder["FinderSpawnTab"]) ?? true

        keepsFoldersOnTop = PreferenceValue.bool(finder["_FXSortFoldersFirst"]) ?? false
        showsAllExtensions = PreferenceValue.bool(finder["AppleShowAllExtensions"])
            ?? PreferenceValue.bool(global["AppleShowAllExtensions"]) ?? false
        warnsBeforeChangingExtension = PreferenceValue.bool(finder["FXEnableExtensionChangeWarning"]) ?? true
        warnsBeforeEmptyingTrash = PreferenceValue.bool(finder["WarnOnEmptyTrash"]) ?? true
        warnsBeforeRemovingFromICloudDrive = PreferenceValue.bool(finder["FXEnableRemoveFromICloudDriveWarning"]) ?? true
        defaultSearchScope = PreferenceValue.fourCharCode(finder["FXDefaultSearchScope"]).flatMap(SearchScope.init(rawValue:)) ?? .thisMac
        let last = PreferenceValue.fourCharCode(finder["FXLastSearchScope"]).flatMap(SearchScope.init(rawValue:))
        lastSearchScope = last == .thisMac ? .thisMac : .currentFolder

        groupBy = PreferenceValue.string(finder["FXPreferredGroupBy"]).flatMap(GroupBy.init(rawValue:)) ?? .ungrouped
        groupByWhenEnabled = PreferenceValue.string(finder["FXArrangeGroupViewBy"]).flatMap(GroupBy.init(rawValue:)) ?? .name

        let settings = PreferenceValue.dictionary(finder["StandardViewSettings"]) ?? [:]
        let options = PreferenceValue.dictionary(finder["StandardViewOptions"]) ?? [:]
        listView = ListViewOptions(
            extended: PreferenceValue.dictionary(settings["ExtendedListViewSettingsV2"]),
            legacy: PreferenceValue.dictionary(settings["ListViewSettings"]))
        columnView = ColumnViewOptions(PreferenceValue.dictionary(options["ColumnViewOptions"]) ?? [:])
        iconView = IconViewOptions(PreferenceValue.dictionary(settings["IconViewSettings"]) ?? [:])
        galleryView = GalleryViewOptions(PreferenceValue.dictionary(settings["GalleryViewSettings"]) ?? [:])

        favoriteTagNames = (PreferenceValue.array(finder["FavoriteTagNames"]) ?? [])
            .compactMap { PreferenceValue.string($0) }
            .filter { !$0.isEmpty }
        springLoading = SpringLoading(
            isEnabled: PreferenceValue.bool(global["com.apple.springing.enabled"]) ?? true,
            delay: PreferenceValue.double(global["com.apple.springing.delay"]).flatMap { $0 >= 0 ? $0 : nil } ?? SpringLoading.defaultDelay)
        sidebarIconSize = PreferenceValue.int(global["NSTableViewDefaultSizeMode"]).flatMap(SidebarIconSize.init(rawValue:)) ?? .medium
    }

    /// The Finder keys `load()` reads.
    static let finderKeys = [
        "FXPreferredViewStyle", "PreviewPaneGalleryWidth", "ShowPathbar", "ShowStatusBar", "ShowSidebar", "ShowPreviewPane", "SidebarWidth2",
        "PreviewPaneWidth", "NewWindowTarget", "NewWindowTargetPath", "FinderSpawnTab", "_FXSortFoldersFirst",
        "AppleShowAllExtensions", "FXEnableExtensionChangeWarning", "WarnOnEmptyTrash",
        "FXEnableRemoveFromICloudDriveWarning", "FXDefaultSearchScope", "FXLastSearchScope", "FXPreferredGroupBy",
        "FXArrangeGroupViewBy", "StandardViewSettings", "StandardViewOptions", "FavoriteTagNames",
    ]

    /// The global-domain keys `load()` reads.
    static let globalKeys = [
        "AppleShowAllExtensions", "com.apple.springing.enabled", "com.apple.springing.delay", "NSTableViewDefaultSizeMode",
    ]

    /// Reads the live settings: Finder's with `CFPreferencesCopyAppValue(key, "com.apple.finder")`, the
    /// global ones with `CFPreferencesCopyValue(key, kCFPreferencesAnyApplication,
    /// kCFPreferencesCurrentUser, kCFPreferencesAnyHost)`. Both work from Explorer, which is not sandboxed
    /// (an experiment). Nothing is written.
    ///
    /// This asks the preferences service and may take a moment, so call it off the main thread.
    /// `load`, run away from the main thread.
    @concurrent public static func loadInBackground() async -> FinderPreferences {
        load()
    }

    public static func load() -> FinderPreferences {
        let finderDomain = "com.apple.finder" as CFString
        // Picks up what Finder has saved since this process last looked. Explorer never sets a value in
        // this domain, so there is nothing of its own to write out.
        CFPreferencesAppSynchronize(finderDomain)
        var finder: [String: Any] = [:]
        for key in finderKeys {
            if let value = CFPreferencesCopyAppValue(key as CFString, finderDomain) {
                finder[key] = value
            }
        }
        var global: [String: Any] = [:]
        for key in globalKeys {
            if let value = CFPreferencesCopyValue(key as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) {
                global[key] = value
            }
        }
        return FinderPreferences(finder: finder, global: global)
    }
}

/// What "New Finder windows show" is set to.
///
/// Codes of `NewWindowTarget`, established from the function in Finder 27.0's binary that turns the
/// setting into the place a new window opens. It compares the stored code with `PfAF`, `PfCm`, `PfDe`,
/// `PfDo`, `PfHm` and `PfID`, each of which leads to its own built-in place, and for every other code
/// opens the location stored in `NewWindowTargetPath`; when that gives nothing it falls back to the home
/// folder. What each code means:
///
/// - `PfAF`, Recents: it runs the function that also makes the place for Finder's own address
///   `x-finder:AllMyFiles` (All My Files is the old name of Recents). It is the built-in default of the
///   key, so an unset key means Recents.
/// - `PfCm`, Computer, and `PfID`, iCloud Drive: likewise the functions behind `x-finder:Computer` and
///   `x-finder:iCloud`.
/// - `PfHm`, the home folder: the function Finder also runs when its older switch `NewWindowTargetIsHome`
///   is on, and as its last resort.
/// - `PfDe` Desktop and `PfDo` Documents: read from their letters, in line with the long-standing public
///   descriptions of this setting. Not observed by changing the setting.
///
/// Not established: `PfIP`, a seventh code that function handles without `NewWindowTargetPath`; here it is
/// treated like any other unknown code. `PfVo` (the startup disk) and `PfLo` ("Other…"), the codes older
/// descriptions give for the remaining choices, have no case of their own in Finder 27.0 and go the
/// `NewWindowTargetPath` way, as here.
public enum NewWindowTarget: Sendable, Equatable {
    /// Recents (`PfAF`), also when the key is unset.
    case recents
    /// The Computer window (`PfCm`).
    case computer
    /// The home folder (`PfHm`), also when a stored location cannot be read.
    case home
    /// The Desktop folder (`PfDe`).
    case desktop
    /// The Documents folder (`PfDo`).
    case documents
    /// iCloud Drive (`PfID`).
    case iCloudDrive
    /// A chosen location: the folder in `NewWindowTargetPath`.
    case folder(URL)

    init(code: Any?, path: Any?) {
        guard let code = PreferenceValue.fourCharCode(code) else {
            self = .recents
            return
        }
        switch code {
        case "PfAF": self = .recents
        case "PfCm": self = .computer
        case "PfHm": self = .home
        case "PfDe": self = .desktop
        case "PfDo": self = .documents
        case "PfID": self = .iCloudDrive
        default:
            if let url = NewWindowTarget.location(from: path) {
                self = .folder(url)
            } else {
                self = .home
            }
        }
    }

    /// `NewWindowTargetPath` holds a `file://` URL string; a plain absolute path is accepted too.
    private static func location(from value: Any?) -> URL? {
        guard let text = PreferenceValue.string(value), !text.isEmpty else { return nil }
        if text.hasPrefix("/") {
            return URL(fileURLWithPath: text, isDirectory: true)
        }
        guard let url = URL(string: text), url.isFileURL, !url.path.isEmpty else { return nil }
        return url
    }
}

/// Where a search looks first: Finder Settings > Advanced > "When performing a search".
///
/// Codes established from Finder 27.0: the Settings pane's code writes `SCev` for the pop-up's first item,
/// `SCcf` for its second and `SCsp` for its third, and the pop-up in `PreferencesWindow.nib` holds, in
/// that order, "Search This Mac", "Search the Current Folder" and "Use the Previous Search Scope". `SCev`
/// is also the scope code in Finder's own canned searches, and the built-in default of the setting.
public enum SearchScope: String, Sendable, CaseIterable {
    /// "Search This Mac".
    case thisMac = "SCev"
    /// "Search the Current Folder".
    case currentFolder = "SCcf"
    /// "Use the Previous Search Scope".
    case previousScope = "SCsp"
}

/// What a view's items can be grouped by (View > Use Groups, the Group toolbar button).
///
/// Finder stores the choice by its English menu name. The names are the strings in Finder 27.0's binary
/// (its built-in defaults for the two grouping keys are "None" and "Name", and "Date Last Opened" for
/// Recents) and match the entries of its Arrange By menu.
public enum GroupBy: String, Sendable, CaseIterable {
    /// Not grouped: View > Use Groups is off. (Finder's name for it is "None"; the case is not called
    /// `none` so that it cannot be mistaken for a missing value.)
    case ungrouped = "None"
    /// By first letter of the name.
    case name = "Name"
    /// By kind of file (Finder's kind groups: Folders, Images, PDF Documents and so on).
    case kind = "Kind"
    /// By the application that opens the item.
    case application = "Application"
    /// By the App Store category of the application (the Applications folder).
    case applicationCategory = "Application Category"
    /// Today, Yesterday, Previous 7 Days and so on, by when the item was last opened.
    case dateLastOpened = "Date Last Opened"
    /// The same date groups, by when the item was added to its folder.
    case dateAdded = "Date Added"
    /// The same date groups, by when the item was last changed.
    case dateModified = "Date Modified"
    /// The same date groups, by when the item was created.
    case dateCreated = "Date Created"
    /// By size range.
    case size = "Size"
    /// One group per tag, then the untagged items.
    case tags = "Tags"
    /// By who shared the item.
    case sharedBy = "Shared By"
    /// By who last changed a shared item.
    case lastModifiedBy = "Last Modified By"
}

/// Spring-loaded folders: a folder opens when something is held over it while dragging
/// (System Settings > Accessibility > Pointer Control).
public struct SpringLoading: Sendable, Equatable {
    /// Whether folders spring open (`com.apple.springing.enabled`; on when unset).
    public var isEnabled: Bool
    /// How long to hover first, in seconds (`com.apple.springing.delay`).
    public var delay: TimeInterval

    /// The delay used when the system setting is unset: Finder 27.0's own built-in default for its
    /// spring-loading delay, 668 milliseconds. That this is the value in force when the global key is
    /// unset is an inference.
    public static let defaultDelay: TimeInterval = 0.668

    /// Spring-loading that is on or off, with the given hover time in seconds.
    public init(isEnabled: Bool, delay: TimeInterval) {
        self.isEnabled = isEnabled
        self.delay = delay
    }
}

/// The system-wide sidebar icon size (System Settings > Appearance). The values are AppKit's row size
/// styles (`NSTableView.RowSizeStyle`: small 1, medium 2, large 3); macOS starts out at medium.
public enum SidebarIconSize: Int, Sendable, CaseIterable {
    /// `NSTableView.RowSizeStyle.small`.
    case small = 1
    /// `NSTableView.RowSizeStyle.medium`, also when the setting is unset or unknown.
    case medium = 2
    /// `NSTableView.RowSizeStyle.large`.
    case large = 3
}

/// Reading loosely typed preference values the way Core Foundation's own typed readers do, so that a value
/// written with `defaults write` in another type is understood as Finder would understand it, and
/// anything else counts as unset.
enum PreferenceValue {
    /// True and false; also numbers (zero is false) and the words "true", "yes", "false", "no", "1", "0",
    /// as `CFPreferencesGetAppBooleanValue` accepts them.
    static func bool(_ value: Any?) -> Bool? {
        switch value {
        case let number as NSNumber:
            return number.boolValue
        case let text as String:
            switch text.lowercased() {
            case "true", "yes", "1": return true
            case "false", "no", "0": return false
            default: return nil
            }
        default:
            return nil
        }
    }

    /// A finite number; also a string that reads as one. A boolean is not a number.
    static func double(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber:
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let result = number.doubleValue
            return result.isFinite ? result : nil
        case let text as String:
            guard let result = Double(text.trimmingCharacters(in: .whitespaces)), result.isFinite else { return nil }
            return result
        default:
            return nil
        }
    }

    /// A whole number (a fraction is rounded towards zero, as Core Foundation does).
    static func int(_ value: Any?) -> Int? {
        guard let number = double(value), abs(number) < 1e15 else { return nil }
        return Int(number)
    }

    static func string(_ value: Any?) -> String? {
        value as? String
    }

    static func dictionary(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    static func array(_ value: Any?) -> [Any]? {
        value as? [Any]
    }

    /// A four-character code: stored as a four-letter string (what Finder writes), or as the number those
    /// four bytes spell (what its saved searches hold).
    static func fourCharCode(_ value: Any?) -> String? {
        if let text = value as? String {
            return text.utf8.count == 4 ? text : nil
        }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let raw = number.int64Value
        guard raw > 0, raw <= Int64(UInt32.max) else { return nil }
        let bytes = [UInt8(truncatingIfNeeded: raw >> 24), UInt8(truncatingIfNeeded: raw >> 16),
                     UInt8(truncatingIfNeeded: raw >> 8), UInt8(truncatingIfNeeded: raw)]
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }
}
