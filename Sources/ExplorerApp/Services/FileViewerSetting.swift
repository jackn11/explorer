import AppKit
import ExplorerCore

/// Which app the Mac uses to show files and open folders, and switching it between Explorer and Finder.
public protocol FileViewerSetting {
    /// Whether Explorer is the file viewer now; nil where that can be neither told nor changed.
    var isExplorer: Bool? { get }
    /// Makes Explorer the file viewer. False when a part of it could not be set.
    @discardableResult func makeExplorer() -> Bool
    /// Makes Finder the file viewer again. False when a part of it could not be set back.
    @discardableResult func restoreFinder() -> Bool
}

/// Nothing to tell and nothing to change: what code outside the running app gets, unless a test gives a
/// stand-in. A test never changes the Mac's file viewer.
public struct NoFileViewerSetting: FileViewerSetting {
    public init() {}
    public var isExplorer: Bool? { nil }
    public func makeExplorer() -> Bool { false }
    public func restoreFinder() -> Bool { false }
}

/// The Mac's own settings. Two of them decide where files are shown and folders opened:
///  - `NSFileViewer` in the global defaults: the app that "Show in Finder" and `open -R` go to. Not documented
///    by Apple; the setting other file managers use. Absent means Finder.
///  - Who opens folders. Launch Services' documented call for it refuses every app but Finder on macOS 27, so
///    the entry goes into Launch Services' own list of handlers, after a copy of that list is kept in
///    `backups`. Launch Services reads the list when it starts: folders follow from the next login.
public struct SystemFileViewerSetting: FileViewerSetting {
    public let bundleIdentifier: String
    /// Where a copy of Launch Services' list is kept before it is changed.
    public let backups: URL

    static let viewerKey = "NSFileViewer" as CFString
    static let handlersDomain = "com.apple.LaunchServices/com.apple.launchservices.secure" as CFString
    static let handlersKey = "LSHandlers" as CFString
    static let folderType = "public.folder"

    public init(bundleIdentifier: String, backups: URL) {
        self.bundleIdentifier = bundleIdentifier
        self.backups = backups
    }

    public var isExplorer: Bool? {
        (CFPreferencesCopyAppValue(Self.viewerKey, kCFPreferencesAnyApplication) as? String) == bundleIdentifier
    }

    public func makeExplorer() -> Bool {
        CFPreferencesSetAppValue(Self.viewerKey, bundleIdentifier as CFString, kCFPreferencesAnyApplication)
        let viewer = CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let folders = write(Self.withFolderHandler(bundleIdentifier, in: handlers()))
        Log.app.info("made the file viewer: show \(viewer, privacy: .public), folders \(folders, privacy: .public)")
        return viewer && folders
    }

    public func restoreFinder() -> Bool {
        CFPreferencesSetAppValue(Self.viewerKey, nil, kCFPreferencesAnyApplication)
        let viewer = CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let list = handlers()
        let folders = !list.contains(where: Self.isFolderEntry) || write(Self.withoutFolderHandler(list))
        Log.app.info("file viewer back to Finder: show \(viewer, privacy: .public), folders \(folders, privacy: .public)")
        return viewer && folders
    }

    // MARK: Launch Services' list of handlers

    /// The list with Explorer as the one handler of folders (any other folder entry replaced).
    static func withFolderHandler(_ identifier: String, in list: [[String: Any]], now: Date = Date()) -> [[String: Any]] {
        withoutFolderHandler(list) + [[
            "LSHandlerContentType": folderType,
            "LSHandlerRoleAll": identifier,
            "LSHandlerPreferredVersions": ["LSHandlerRoleAll": "-"],
            "LSHandlerModificationDate": Int(now.timeIntervalSinceReferenceDate),
        ]]
    }

    /// The list without an entry for folders: Finder opens them again.
    static func withoutFolderHandler(_ list: [[String: Any]]) -> [[String: Any]] {
        list.filter { !isFolderEntry($0) }
    }

    static func isFolderEntry(_ entry: [String: Any]) -> Bool {
        (entry["LSHandlerContentType"] as? String) == folderType
    }

    private func handlers() -> [[String: Any]] {
        (CFPreferencesCopyAppValue(Self.handlersKey, Self.handlersDomain) as? [[String: Any]]) ?? []
    }

    private func write(_ list: [[String: Any]]) -> Bool {
        keepCopy()
        CFPreferencesSetAppValue(Self.handlersKey, list as CFArray, Self.handlersDomain)
        return CFPreferencesAppSynchronize(Self.handlersDomain)
    }

    /// A copy of Launch Services' list as it is now, before it is changed.
    private func keepCopy() {
        let fm = FileManager.default
        let list = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist")
        guard fm.fileExists(atPath: list.path) else { return }
        try? fm.createDirectory(at: backups, withIntermediateDirectories: true)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = format.string(from: Date())
        try? fm.copyItem(at: list, to: backups.appendingPathComponent("launchservices.secure-\(stamp).plist"))
    }
}
