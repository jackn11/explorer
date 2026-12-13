import Foundation

/// Parsing and completing paths typed into the address bar. Pure logic: no UI, no global state.
public enum Paths {
    /// Where Return should take the window.
    public enum Destination: Equatable, Sendable {
        /// A folder to open.
        case folder(String)
        /// A file (or an app or other package typed without a trailing "/"): open `folder`, select `item`.
        case item(folder: String, item: String)
    }

    public struct Entry: Equatable, Sendable {
        public let name: String
        public let isFolder: Bool
        public let hidden: Bool

        public init(name: String, isFolder: Bool, hidden: Bool) {
            self.name = name
            self.isFolder = isFolder
            self.hidden = hidden
        }
    }

    /// What completion works on: the folder to list, the partly typed name, and the text before that name
    /// exactly as typed (so accepting a suggestion keeps the user's own prefix, "~/" included).
    public struct Context: Equatable, Sendable {
        public let dir: String
        public let partial: String
        public let keep: String

        public init(dir: String, partial: String, keep: String) {
            self.dir = dir
            self.partial = partial
            self.keep = keep
        }
    }

    /// True for a Trash folder and for everything inside one: the user's own (`~/.Trash`), iCloud Drive's,
    /// and the ones other disks keep (`/Volumes/Stick/.Trashes/501`). What is in the Trash is looked at and
    /// taken out, as in Finder: it is not renamed, copied in place or "moved to the Trash" once more.
    public static func isInTrash(_ path: String) -> Bool {
        path.split(separator: "/").contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    /// The text the address bar shows for a folder: its POSIX path with no trailing slash ("/" stays "/"). A
    /// path that does not fit, with folders left out from its start until it does:
    /// ".../CoreTypes.bundle/Contents/Resources". Only whole folders are left out, never part of a name, so
    /// the text stands still while a window is made narrower and changes only when one more folder has to go.
    ///
    /// `fits` says whether a text has room. Returns the path itself when it fits, and nil when not even
    /// its last name fits behind the dots, or the text is not a path: the caller then cuts it its own way.
    public static func shortened(_ path: String, fits: (String) -> Bool) -> String? {
        if fits(path) { return path }
        guard path.hasPrefix("/") else { return nil }
        let names = path.split(separator: "/", omittingEmptySubsequences: true)
        guard names.count >= 2 else { return nil }
        for count in stride(from: names.count - 1, through: 1, by: -1) {
            let candidate = "…/" + names.suffix(count).joined(separator: "/")
            if fits(candidate) { return candidate }
        }
        return nil
    }

    public static func display(_ posix: String) -> String {
        posix.count > 1 && posix.hasSuffix("/") ? String(posix.dropLast()) : posix
    }

    /// The readings of typed text to try, in order: as typed (trimmed, one pair of quotes and a file://
    /// prefix removed), then with Terminal-style backslash escapes undone.
    public static func forms(_ raw: String) -> [String] {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count >= 2,
           (text.hasPrefix("\"") && text.hasSuffix("\"")) || (text.hasPrefix("'") && text.hasSuffix("'")) {
            text = String(text.dropFirst().dropLast())
        }
        if text.lowercased().hasPrefix("file://"), let url = URL(string: text), url.isFileURL {
            text = url.path + (text.hasSuffix("/") && url.path != "/" ? "/" : "")
        }
        var out = [text]
        if text.contains("\\") {
            let plain = unescaped(text)
            if plain != text { out.append(plain) }
        }
        return out.filter { !$0.isEmpty }
    }

    public static func unescaped(_ text: String) -> String {
        var out = ""
        var escaping = false
        for ch in text {
            if escaping {
                out.append(ch)
                escaping = false
            } else if ch == "\\" {
                escaping = true
            } else {
                out.append(ch)
            }
        }
        return out
    }

    /// Absolute, standardized path for one reading; relative text is taken from `base`, the folder shown.
    public static func absolute(_ text: String, base: String?) -> String? {
        var path = text
        if path.hasPrefix("~") { path = (path as NSString).expandingTildeInPath }
        if !path.hasPrefix("/") {
            guard let base, base.hasPrefix("/") else { return nil }
            path = (base as NSString).appendingPathComponent(path)
        }
        return URL(fileURLWithPath: path).standardized.path
    }

    public static func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    public static func isPackage(_ path: String) -> Bool {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
    }

    /// The deepest folder that holds every one of these folders: the folder itself when they are all the same
    /// one, their parent when they lie side by side, "/" when they share nothing nearer. Nil when there are
    /// none, or when one of them is not an absolute path. Pure: the paths are compared name by name, as written.
    public static func sharedFolder(_ folders: [String]) -> String? {
        var shared: [String]?
        for folder in folders {
            guard folder.hasPrefix("/") else { return nil }
            let names = URL(fileURLWithPath: folder).standardized.pathComponents.filter { $0 != "/" }
            guard let soFar = shared else {
                shared = names
                continue
            }
            shared = zip(soFar, names).prefix { $0.0 == $0.1 }.map { $0.0 }
        }
        return shared.map { "/" + $0.joined(separator: "/") }
    }

    /// The folder at this path when it is there, or else the nearest folder above it that is: where to begin
    /// looking for a folder that may not have been made yet. Nil for a path that is not absolute. Touches the
    /// disk: call it off the main thread.
    public static func nearestFolder(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        var path = URL(fileURLWithPath: path).standardized.path
        while !isDirectory(path) {
            guard path != "/" else { return nil }
            path = (path as NSString).deletingLastPathComponent
        }
        return path
    }

    /// Where Return should take the window, or nil when nothing exists at what was typed. A folder is
    /// opened; a file, or an app or other package typed without a trailing "/", is selected in its folder.
    /// Touches the disk: call it off the main thread.
    public static func destination(_ raw: String, base: String?) -> Destination? {
        for form in forms(raw) {
            guard let path = absolute(form, base: base) else { continue }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { continue }
            if isDir.boolValue && (path == "/" || form.hasSuffix("/") || !isPackage(path)) { return .folder(path) }
            return .item(folder: (path as NSString).deletingLastPathComponent, item: path)
        }
        return nil
    }

    /// The folder whose contents should be suggested for the text typed so far, or nil when there is none.
    /// Touches the disk: call it off the main thread.
    public static func context(_ text: String, base: String?) -> Context? {
        if let slash = text.range(of: "/", options: .backwards) {
            let keep = String(text[..<slash.upperBound])
            let partial = String(text[slash.upperBound...])
            var dirText = keep
            if dirText.hasPrefix("\"") || dirText.hasPrefix("'") { dirText.removeFirst() }
            if dirText.lowercased().hasPrefix("file://"), let url = URL(string: dirText) { dirText = url.path + "/" }
            for form in [dirText, unescaped(dirText)] {
                if let dir = absolute(form, base: base), isDirectory(dir) {
                    return Context(dir: dir, partial: partial, keep: keep)
                }
            }
            return nil
        }
        if text.hasPrefix("~") || text.hasPrefix("\"") || text.hasPrefix("'") { return nil }
        guard let base, isDirectory(base) else { return nil }
        return Context(dir: base, partial: text, keep: "")
    }

    /// The entries of a folder, for suggestions. Touches the disk: call it off the main thread.
    public static func listing(_ dir: String) -> [Entry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: dir), includingPropertiesForKeys: keys, options: []) else { return [] }
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return Entry(name: url.lastPathComponent,
                         isFolder: (values?.isDirectory ?? false) && !(values?.isPackage ?? false),
                         hidden: values?.isHidden ?? false)
        }
    }

    /// Names starting with what was typed, ignoring case and accents: folders first, then Finder's own name
    /// order. Dot files only once a "." is typed; other hidden items (~/Library) only once something is typed.
    public static func matches(_ entries: [Entry], partial raw: String, limit: Int = 12) -> [Entry] {
        let partial = raw.contains("\\") ? unescaped(raw) : raw
        let found = entries.filter { entry in
            if entry.name.hasPrefix(".") && !partial.hasPrefix(".") { return false }
            if entry.hidden && !entry.name.hasPrefix(".") && partial.isEmpty { return false }
            return partial.isEmpty
                || entry.name.range(of: partial, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
        }
        let sorted = found.sorted { a, b in
            a.isFolder != b.isFolder ? a.isFolder : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return Array(sorted.prefix(limit))
    }
}
