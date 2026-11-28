import Darwin
import Foundation

/// What dropping files on a folder does: Finder's rules.
public enum DropAction: Equatable, Sendable {
    /// Nothing: the drop is refused.
    case none
    case copy
    case move
    /// An alias of each item is made there (Option and Command held).
    case alias
}

/// What a drop may do, from what the place the files come from allows (the dragging source's operation
/// mask: a mail attachment can only be copied, for example).
public struct DropAllowance: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let copy = DropAllowance(rawValue: 1)
    public static let move = DropAllowance(rawValue: 2)
    /// A link to the items: an alias.
    public static let alias = DropAllowance(rawValue: 4)
    public static let all: DropAllowance = [.copy, .move, .alias]
}

/// One dragged item, as far as the decision needs it.
public struct DraggedItem: Equatable, Sendable {
    public var url: URL
    /// The volume it is on (`st_dev`); nil when it could not be looked at.
    public var volume: Int32?
    /// Whether it can be taken out of the folder it is in (that folder may be changed).
    public var canLeave: Bool
    /// An application in one of the Applications folders: dragged out of there it is not moved, Finder
    /// makes an alias of it instead.
    public var isInstalledApplication: Bool

    public init(url: URL, volume: Int32?, canLeave: Bool, isInstalledApplication: Bool = false) {
        self.url = url
        self.volume = volume
        self.canLeave = canLeave
        self.isInstalledApplication = isInstalledApplication
    }

    /// The folders applications are installed in: the Mac's, the system's and the user's own.
    public static func applicationFolders(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Set<String> {
        ["/Applications", "/System/Applications", "/Applications/Utilities", "/System/Applications/Utilities",
         home.appendingPathComponent("Applications").standardizedFileURL.path]
    }

    /// True for an application that is directly in one of the Applications folders.
    public static func isInstalledApplication(_ url: URL, folders: Set<String> = applicationFolders()) -> Bool {
        url.pathExtension.lowercased() == "app" && folders.contains(url.deletingLastPathComponent().standardizedFileURL.path)
    }

    /// Reads what the decision needs about each URL. Asks the disk: call it once per drag, not for every
    /// movement of the pointer.
    public static func read(_ urls: [URL]) -> [DraggedItem] {
        urls.map { url in
            var info = stat()
            let found = url.withUnsafeFileSystemRepresentation { lstat($0, &info) } == 0
            let parent = url.deletingLastPathComponent()
            let canLeave = parent.withUnsafeFileSystemRepresentation { access($0, W_OK) } == 0
            return DraggedItem(url: url, volume: found ? info.st_dev : nil, canLeave: canLeave, isInstalledApplication: isInstalledApplication(url))
        }
    }
}

/// The folder the files would be dropped in.
public struct DropTarget: Equatable, Sendable {
    public var folder: URL
    public var volume: Int32?
    /// Whether things can be put in it (it may be changed, and its volume is not read-only).
    public var isWritable: Bool

    public init(folder: URL, volume: Int32?, isWritable: Bool) {
        self.folder = folder
        self.volume = volume
        self.isWritable = isWritable
    }

    /// Reads what the decision needs about a folder. Asks the disk.
    public static func read(_ folder: URL) -> DropTarget {
        var info = stat()
        let found = folder.withUnsafeFileSystemRepresentation { stat($0, &info) } == 0
        let writable = found && folder.withUnsafeFileSystemRepresentation { access($0, W_OK) } == 0
        return DropTarget(folder: folder, volume: found ? info.st_dev : nil, isWritable: writable)
    }
}

public enum DropDecision {
    /// What a drop of `items` on `target` does, with Option and Command held or not, within what the
    /// source allows.
    ///
    /// - Nothing, when the folder cannot take files, or is one of the dragged items or inside one.
    /// - Option copies, Command moves.
    /// - Without either: items on the folder's own volume are moved, as long as they can leave the folder
    ///   they are in; anything from another volume (or from a folder that may not be changed) is copied.
    /// - A move into the folder the items are already in does nothing.
    /// - What the source does not allow falls back from moving to copying, else nothing.
    ///
    /// Option and Command together make aliases (when the source allows a link).
    ///
    /// Applications dragged out of an Applications folder with no key held are not moved: an alias of
    /// each is made, as Finder does (the application stays installed). Into another Applications folder
    /// the plain rules hold.
    public static func action(items: [DraggedItem], target: DropTarget, option: Bool, command: Bool,
                              allowed: DropAllowance = .all) -> DropAction {
        guard target.isWritable, !items.isEmpty else { return .none }
        let targetPath = Location.key(target.folder)
        for item in items {
            let path = Location.key(item.url)
            if targetPath == path || targetPath.hasPrefix(path == "/" ? "/" : path + "/") { return .none }
        }
        var wanted: DropAction
        switch (option, command) {
        case (true, true): return allowed.contains(.alias) ? .alias : .none
        case (true, false): wanted = .copy
        case (false, true): wanted = .move
        case (false, false):
            if items.allSatisfy(\.isInstalledApplication), allowed.contains(.alias),
               !DraggedItem.applicationFolders().contains(target.folder.standardizedFileURL.path) {
                return .alias
            }
            let sameVolume = items.allSatisfy { $0.volume != nil && $0.volume == target.volume }
            wanted = sameVolume && items.allSatisfy(\.canLeave) ? .move : .copy
        }
        if wanted == .move {
            // Already there: nothing to do.
            if items.allSatisfy({ Location.key($0.url.deletingLastPathComponent()) == targetPath }) { return .none }
            // (Only an explicit move gets here with an item that cannot leave its folder.)
            if !items.allSatisfy(\.canLeave) { return .none }
            if !allowed.contains(.move) { wanted = .copy }
        }
        if wanted == .copy, !allowed.contains(.copy) { return .none }
        return wanted
    }
}
