import ExplorerCore
import ExplorerSystem
import Foundation

/// What the window shell knows and asks about places on this Mac: where the user's standard folders are
/// (worked out from the home folder's path, nothing is read), and the few things it has to read from disk.
/// Every read runs off the main thread and is a closure, so tests can answer without a disk and a slow or
/// hung volume holds up one background task, never the window.
public nonisolated struct SystemPlaces: Sendable {
    /// What is at a URL, as far as opening it goes.
    public enum ItemKind: Sendable, Equatable {
        /// A folder that is browsed into (not a package).
        case folder
        /// Anything else that exists: a file, an app or another package.
        case file
        case missing
    }

    /// Which item is at a URL: equal for two URLs exactly when they lead to one and the same item on disk
    /// (its name written in other case leads to the same folder on a volume that ignores case).
    public struct ItemID: Sendable, Hashable {
        let volume: dev_t
        let file: ino_t
    }

    /// Where an alias or a symbolic link leads.
    public enum LinkTarget: Sendable, Equatable {
        case folder(URL)
        case file(URL)
        /// The original cannot be found (or is on a volume that is not mounted: nothing is mounted to
        /// find out).
        case broken
    }

    public var home: URL
    public var desktop: URL
    public var documents: URL
    public var downloads: URL
    public var library: URL
    /// iCloud Drive's folder on this Mac.
    public var iCloudDrive: URL
    public var applications: URL
    public var utilities: URL

    /// The name Finder shows for a folder (localized, "/" for ":" in names, the volume's name for its top
    /// folder). Nil when it cannot be read.
    public var displayName: @Sendable (URL) async -> String?
    /// The Mac's name, as the Computer window is titled.
    public var computerName: @Sendable () async -> String?
    /// Free space on the volume a folder is on, in bytes, as Finder's status bar counts it.
    public var availableSpace: @Sendable (URL) async -> Int64?
    public var kind: @Sendable (URL) async -> ItemKind
    /// The item at a URL now, read from the disk each time (a URL can remember what was read of it before).
    /// Nil when nothing is there.
    public var itemID: @Sendable (URL) async -> ItemID?
    /// Follows an alias or a symbolic link, with no dialog and without mounting anything.
    public var resolveLink: @Sendable (URL) async -> LinkTarget
    /// The folder itself when it exists, else the nearest folder above it that does.
    public var nearestExistingFolder: @Sendable (URL) async -> URL?

    /// The standard folders under `home`, with reads that go to the real disk.
    public init(home: URL) {
        self.home = home
        desktop = home.appendingPathComponent("Desktop", isDirectory: true)
        documents = home.appendingPathComponent("Documents", isDirectory: true)
        downloads = home.appendingPathComponent("Downloads", isDirectory: true)
        library = home.appendingPathComponent("Library", isDirectory: true)
        iCloudDrive = library.appendingPathComponent("Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        applications = URL(fileURLWithPath: "/Applications", isDirectory: true)
        utilities = URL(fileURLWithPath: "/Applications/Utilities", isDirectory: true)
        displayName = { url in await Self.offMain { Self.readDisplayName(url) } }
        computerName = { await Self.offMain { Host.current().localizedName } }
        availableSpace = { url in await Self.offMain { Self.readAvailableSpace(url) } }
        kind = { url in await Self.offMain { Self.readKind(url) } }
        itemID = { url in await Self.offMain { Self.readItemID(url) } }
        resolveLink = { url in await Self.offMain { Self.readLinkTarget(url) } }
        nearestExistingFolder = { url in await Self.offMain { Self.findNearestExistingFolder(url) } }
    }

    /// The places of the user who runs the app.
    public static func system() -> SystemPlaces {
        SystemPlaces(home: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// The place Finder's "New Finder windows show" setting stands for.
    public func location(for target: NewWindowTarget) -> Location {
        switch target {
        case .recents: return .recents
        case .computer: return .computer
        case .home: return .folder(home)
        case .desktop: return .folder(desktop)
        case .documents: return .folder(documents)
        case .iCloudDrive: return .folder(iCloudDrive)
        case .folder(let url): return .folder(url)
        }
    }

    // MARK: Reads (each called on a background task)

    private static func offMain<T: Sendable>(_ read: @escaping @Sendable () -> T) async -> T {
        await Task.detached(priority: .userInitiated, operation: read).value
    }

    private static func readDisplayName(_ url: URL) -> String? {
        (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName
    }

    /// Finder counts space that the system can free on demand (purgeable) as available; that is the
    /// "important usage" figure. Volumes that do not report it (it reads as 0) give their plain free space.
    private static func readAvailableSpace(_ url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else {
            return nil
        }
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values.volumeAvailableCapacity.map(Int64.init)
    }

    private static func readKind(_ url: URL) -> ItemKind {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) else { return .missing }
        return (values.isDirectory ?? false) && !(values.isPackage ?? false) ? .folder : .file
    }

    private static func readItemID(_ url: URL) -> ItemID? {
        var info = stat()
        let found = url.withUnsafeFileSystemRepresentation { path in path.map { lstat($0, &info) == 0 } ?? false }
        return found ? ItemID(volume: info.st_dev, file: info.st_ino) : nil
    }

    private static func readLinkTarget(_ url: URL) -> LinkTarget {
        guard var target = try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting]) else { return .broken }
        // A link to a link: symbolic links are followed to the end.
        if (try? target.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
            target = target.resolvingSymlinksInPath()
        }
        switch readKind(target) {
        case .folder: return .folder(target)
        case .file: return .file(target)
        case .missing: return .broken
        }
    }

    private static func findNearestExistingFolder(_ url: URL) -> URL? {
        var candidate = url.standardizedFileURL
        while true {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return URL(fileURLWithPath: candidate.path, isDirectory: true)
            }
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path { return nil }
            candidate = parent
        }
    }
}

/// The name a place goes by in the window's title, its tab, the address bar (for places that are not
/// folders) and the history menus. Worked out from the place alone: nothing is read.
public nonisolated enum PlaceTitle {
    public static func name(of location: Location) -> String {
        switch location {
        case .folder(let url): return folderName(url)
        case .computer: return "Computer"
        case .recents: return "Recents"
        case .shared: return "Shared"
        case .airDrop: return "AirDrop"
        case .network: return "Network"
        case .filing: return "Filing"
        // A smart folder by its file's name, as Finder titles it.
        case .savedSearch(let url): return url.deletingPathExtension().lastPathComponent
        case .tag(let name): return name
        case .search(let words, _, _, .semantic) where words.isEmpty:
            // The sidebar's row, before anything is typed.
            return "Semantic Search"
        case .search(let words, _, nil, _) where words.isEmpty:
            // File > New Smart Folder, before anything is typed or added: Finder's title.
            return "New Smart Folder"
        case .search(_, let area, _, _):
            // Finder titles a search window after where it searches: Searching “This Mac”.
            switch area {
            case .thisMac: return "Searching “This Mac”"
            case .folder(let url): return "Searching “\(folderName(url))”"
            case .network: return "Searching “Network”"
            case .places(let urls):
                // One chosen place by its name, several by their number, as Finder's scope bar counts them.
                return urls.count == 1 ? "Searching “\(folderName(urls[0]))”" : "Searching \(urls.count) Places"
            }
        }
    }

    /// A folder's last path component; "/" for the top of the startup disk.
    public static func folderName(_ url: URL) -> String {
        let name = url.standardizedFileURL.lastPathComponent
        return name.isEmpty ? "/" : name
    }
}
