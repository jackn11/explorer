import CSharedFileList
import Foundation

/// The two lists of Finder's that the sidebar is built from.
public enum SidebarListKind: Sendable, Hashable, CaseIterable {
    /// The Favorites list.
    case favorites
    /// The list behind Locations: special rows, the volumes Finder has seen, and the switches that say
    /// which kinds of volume show.
    case locations
}

/// One entry of a list, as the system reports it.
public struct SidebarListEntry: Sendable, Equatable {
    /// The entry's identifier within its list. Stays the same for as long as the entry exists.
    public var id: UInt32
    /// The name Finder shows for it. Empty for some special entries, which Finder names itself.
    public var name: String
    /// Where the entry points, or nil when it could not be resolved without mounting a volume or asking
    /// the user.
    public var url: URL?
    /// The entry's special-item identifier, for the rows that are not plain folders or volumes
    /// (see `FinderListNames`).
    public var specialIdentifier: String?
    /// True when the entry points at a package: a directory that is shown and opened as one file (an app,
    /// a bundle). Read from disk where the list is read, off the main thread.
    public var isPackage: Bool

    /// An entry.
    public init(id: UInt32, name: String, url: URL?, specialIdentifier: String? = nil, isPackage: Bool = false) {
        self.id = id
        self.name = name
        self.url = url
        self.specialIdentifier = specialIdentifier
        self.isPackage = isPackage
    }
}

/// What one read of a list gives.
public struct SidebarListContents: Sendable, Equatable {
    /// The list's change counter at the moment of the read.
    public var seed: UInt32
    /// The entries the list shows, in its order. Entries Finder keeps hidden are not among them.
    public var entries: [SidebarListEntry]
    /// The list's own on/off properties that were found, by name (see `FinderListNames`). A switch that
    /// is not stored is absent.
    public var switches: [String: Bool]

    /// The contents of a list.
    public init(seed: UInt32, entries: [SidebarListEntry], switches: [String: Bool] = [:]) {
        self.seed = seed
        self.entries = entries
        self.switches = switches
    }
}

/// Where `SidebarStore` gets Finder's lists from: `FinderSidebarLists` in the app, a stand-in in tests, so
/// that every sidebar rule can be tested without touching the real lists.
public protocol SidebarListSource: AnyObject, Sendable {
    /// Reads one list. Returns nil when the list cannot be opened or read.
    /// Talks to a system service: called off the main thread.
    func read(_ kind: SidebarListKind) -> SidebarListContents?
    /// The list's change counter now, or nil when the list cannot be opened. Cheap; any thread.
    func seed(of kind: SidebarListKind) -> UInt32?
    /// Sets or (with nil) removes the handler called after either list changed. The handler may be
    /// called on any thread.
    @MainActor func setChangeHandler(_ handler: (@Sendable () -> Void)?)
}

/// Where a favourite goes in Finder's Favorites list.
public enum SidebarListPosition: Sendable, Equatable {
    /// Before every other favourite.
    case first
    /// After every other favourite.
    case last
    /// Right after the entry with this identifier.
    case after(UInt32)
}

/// Changes to Finder's Favorites list: a favourite added, taken out or moved. They change Finder's own
/// sidebar, and the sidebar of every app's Open and Save windows with it, so the app makes them only after
/// the user has said yes to that once. `FinderSidebarLists` in the app, a stand-in in tests: no test
/// touches the real list.
///
/// Each call talks to the system's list service: called off the main thread. The list's observers
/// (Explorer's sidebar among them) hear of every change by themselves.
public protocol SidebarFavoritesEditing: AnyObject, Sendable {
    /// Adds a file or folder to the favourites. Returns the new entry's identifier, or nil when the
    /// system does not add it.
    func addFavorite(_ url: URL, at position: SidebarListPosition) -> UInt32?
    /// Takes an entry out of the favourites (the item itself is not touched). False when it was not there
    /// or the system refuses.
    func removeFavorite(_ id: UInt32) -> Bool
    /// Moves an entry within the favourites. False when it (or the entry it should follow) is not there
    /// or the system refuses.
    func moveFavorite(_ id: UInt32, to position: SidebarListPosition) -> Bool
}

/// The names Finder's lists use for the properties Explorer reads. All are undocumented strings; each is
/// used only as found in Finder's own data or binary on macOS 27.0 (2026-11-24).
public enum FinderListNames {
    /// The item property that marks a special row. Present in `FavoriteVolumes.sfl4` and returned by
    /// `LSSharedFileListItemCopyProperty`.
    public static let specialItemIdentifier = "com.apple.LSSharedFileList.SpecialItemIdentifier"

    /// The value of `specialItemIdentifier` for AirDrop. This and the five values after it are the ones
    /// stored in the Locations list.
    public static let airDropItem = "com.apple.LSSharedFileList.IsMeetingRoom"
    /// The Computer row. Its entry is a hidden placeholder marked "never visible", so the list
    /// does not report it at all.
    public static let computerItem = "com.apple.LSSharedFileList.IsComputer"
    /// iCloud Drive.
    public static let iCloudDriveItem = "com.apple.LSSharedFileList.IsICloudDrive"
    /// Remote Disc: a placeholder that is never shown.
    public static let remoteDiscItem = "com.apple.LSSharedFileList.IsRemoteDisc"
    /// The Trash.
    public static let trashItem = "com.apple.LSSharedFileList.IsTrash"
    /// The home folder.
    public static let homeItem = "com.apple.LSSharedFileList.IsHome"

    /// The Locations list's switch for "Hard disks" (Finder Settings > Sidebar > Locations). This and the
    /// two switches after it are list properties stored in `FavoriteVolumes.sfl4`.
    public static let showsHardDisks = "com.apple.LSSharedFileList.FavoriteVolumes.ShowHardDrives"
    /// "External disks" (and other ejectable volumes).
    public static let showsEjectableVolumes = "com.apple.LSSharedFileList.FavoriteVolumes.ShowEjectableVolumes"
    /// "Connected servers".
    public static let showsNetworkVolumes = "com.apple.LSSharedFileList.FavoriteVolumes.ShowNetworkVolumes"
    /// Whether the Network row is in the sidebar. Not set on a Mac, where Finder shows the row (2026-11-25):
    /// it is there unless this says no.
    public static let showsNetwork = "com.apple.LSSharedFileList.FavoriteVolumes.NetworkIsVisible"

    /// The name Finder 27.0's Settings code gives the Sidebar switch for Shared (the shared iCloud
    /// documents list), in the same table that names the volume switches above. Where a changed value is
    /// stored was not observed: with the switch at its default no list holds the property.
    /// Explorer looks for it as a property of both lists and hides Shared only if one says false.
    public static let showsShared = "kSidebarShowSharedCloudDocumentsLibrary"

    /// The list switches read from each list.
    static let switches: [SidebarListKind: [String]] = [
        .favorites: [showsShared],
        .locations: [showsHardDisks, showsEjectableVolumes, showsNetworkVolumes, showsNetwork, showsShared],
    ]
}

/// Finder's Favorites and Locations lists, read through `LSSharedFileList` in the C target
/// `CSharedFileList` (deprecated, but what Finder itself calls; an experiment).
///
/// The Locations list is only read. The Favorites list can be changed (`SidebarFavoritesEditing`): the
/// app does so only after the user has said yes to changing Finder's sidebar.
public final class FinderSidebarLists: SidebarListSource, SidebarFavoritesEditing, @unchecked Sendable {
    // Why `@unchecked Sendable` is sound here: the two handles are set once in `init` and only read
    // afterwards. The functions called through them from other threads (seed, copy items, copy property)
    // are thin covers of LSSharedFileList calls that its header documents as thread safe. The change
    // handler is installed and removed on the main actor only (`setChangeHandler` is `@MainActor`), and
    // the lists are closed on the main thread (`deinit` hands them to the main queue), which is also where
    // the system delivers the change callback.
    private struct Handle: @unchecked Sendable {
        let pointer: OpaquePointer
    }

    private let favorites: Handle?
    private let locations: Handle?

    /// Opens both lists. A list the system will not open reads as nil later.
    public init() {
        favorites = EXPSharedListCreate(.favoriteItems).map(Handle.init(pointer:))
        locations = EXPSharedListCreate(.favoriteVolumes).map(Handle.init(pointer:))
    }

    deinit {
        let handles = [favorites, locations].compactMap { $0 }
        guard !handles.isEmpty else { return }
        DispatchQueue.main.async {
            for handle in handles {
                EXPSharedListDestroy(handle.pointer)
            }
        }
    }

    private func handle(for kind: SidebarListKind) -> Handle? {
        switch kind {
        case .favorites: return favorites
        case .locations: return locations
        }
    }

    /// Reads one list: its visible entries, each resolved without mounting anything and without any
    /// dialog, and the list's switches. Talks to the system's list service: call it off the main thread.
    public func read(_ kind: SidebarListKind) -> SidebarListContents? {
        guard let handle = handle(for: kind) else { return nil }
        var seed: UInt32 = 0
        let properties = [FinderListNames.specialItemIdentifier] as CFArray
        guard let copied = EXPSharedListCopyItems(handle.pointer, properties, &seed),
              let items = (copied as NSArray) as? [[String: Any]] else { return nil }
        var entries: [SidebarListEntry] = []
        for item in items {
            guard let id = (item[EXPSharedListItemIDKey] as? NSNumber)?.uint32Value else { continue }
            let itemProperties = item[EXPSharedListItemPropertiesKey] as? [String: Any]
            let url = item[EXPSharedListItemURLKey] as? URL
            // Whether a favourite is a package (an app) is asked here, where the disk may be read. Only a
            // file URL on a volume that is there is asked; the answer for anything else is no.
            var isPackage = false
            if let url, url.isFileURL, url.hasDirectoryPath {
                isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
            }
            entries.append(SidebarListEntry(
                id: id,
                name: item[EXPSharedListItemNameKey] as? String ?? "",
                url: url,
                specialIdentifier: itemProperties?[FinderListNames.specialItemIdentifier] as? String,
                isPackage: isPackage))
        }
        var switches: [String: Bool] = [:]
        for name in FinderListNames.switches[kind] ?? [] {
            if let value = PreferenceValue.bool(EXPSharedListCopyProperty(handle.pointer, name as CFString)) {
                switches[name] = value
            }
        }
        return SidebarListContents(seed: seed, entries: entries, switches: switches)
    }

    // MARK: Changing the favourites

    private static func place(_ position: SidebarListPosition) -> (EXPSharedListPlace, UInt32) {
        switch position {
        case .first: return (.first, 0)
        case .last: return (.last, 0)
        case .after(let id): return (.afterItem, id)
        }
    }

    public func addFavorite(_ url: URL, at position: SidebarListPosition) -> UInt32? {
        guard let handle = favorites, url.isFileURL else { return nil }
        let (place, after) = Self.place(position)
        var id: UInt32 = 0
        guard EXPSharedListInsertURL(handle.pointer, url as CFURL, place, after, &id) else { return nil }
        return id
    }

    public func removeFavorite(_ id: UInt32) -> Bool {
        guard let handle = favorites else { return false }
        return EXPSharedListRemoveItem(handle.pointer, id)
    }

    public func moveFavorite(_ id: UInt32, to position: SidebarListPosition) -> Bool {
        guard let handle = favorites else { return false }
        let (place, after) = Self.place(position)
        return EXPSharedListMoveItem(handle.pointer, id, place, after)
    }

    /// The list's change counter now (`LSSharedFileListGetSeedValue`).
    public func seed(of kind: SidebarListKind) -> UInt32? {
        handle(for: kind).map { EXPSharedListGetSeed($0.pointer) }
    }

    /// Observes both lists with `LSSharedFileListAddObserver` on the main run loop, as Finder does; the
    /// handler is called on the main thread after either list changed. Nil stops observing.
    @MainActor
    public func setChangeHandler(_ handler: (@Sendable () -> Void)?) {
        for handle in [favorites, locations].compactMap({ $0 }) {
            if let handler {
                EXPSharedListSetChangeHandler(handle.pointer) { handler() }
            } else {
                EXPSharedListSetChangeHandler(handle.pointer, nil)
            }
        }
    }
}
