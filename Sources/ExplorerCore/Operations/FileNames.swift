import Foundation

/// The rules for the names of files and folders, as Finder applies them when a name is typed.
///
/// What Finder shows and what is on disk differ in one character: a "/" in a name as Finder shows it is a
/// ":" on disk (the file system keeps "/" for itself), and a ":" cannot be typed at all.
public enum FileNames {
    /// Why a typed name cannot be used. The wording for each is Finder's own (see `RenameMessages`).
    public enum Refusal: Equatable, Sendable {
        /// Nothing was typed (or only spaces).
        case empty
        /// The name holds a colon, or is "." or "..".
        case notAllowed(String)
        /// More than 255 bytes on disk.
        case tooLong(String)
        /// It begins with a dot, and hidden files are not being shown.
        case beginsWithDot
    }

    /// What has to be asked before a typed name is used.
    public enum Question: Equatable, Sendable {
        /// The name begins with a dot: the item would be hidden. (Asked only while hidden files are shown;
        /// otherwise such a name is refused.)
        case beginsWithDot
        /// The extension would change, appear or go away. Extensions are given with their dot (".txt").
        case changesExtension(from: String, to: String)
        case addsExtension(String)
        case removesExtension(String)
    }

    /// The longest name the file systems of macOS take, in bytes of UTF-8.
    public static let maximumBytes = 255

    /// A name as it is written to disk: what the user typed with every "/" turned into ":".
    public static func onDisk(_ typed: String) -> String {
        typed.replacingOccurrences(of: "/", with: ":")
    }

    /// A name from disk as Finder shows it and as it is edited: every ":" shown as "/".
    public static func shown(_ onDisk: String) -> String {
        onDisk.replacingOccurrences(of: ":", with: "/")
    }

    /// Why `typed` cannot be a name at all, or nil when it can.
    public static func refusal(of typed: String, showsHiddenFiles: Bool) -> Refusal? {
        guard !typed.trimmingCharacters(in: .whitespaces).isEmpty else { return .empty }
        if typed.contains(":") || typed == "." || typed == ".." { return .notAllowed(typed) }
        if onDisk(typed).utf8.count > maximumBytes { return .tooLong(typed) }
        if typed.hasPrefix("."), !showsHiddenFiles { return .beginsWithDot }
        return nil
    }

    /// What must be asked before `typed` replaces `old` as the name of an item. An extension only counts
    /// for a file or a package: a plain folder's name may hold a dot without that being an extension,
    /// though adding one (".app") still asks, since the folder may then look like a single file.
    public static func questions(renaming old: String, to typed: String, isPlainFolder: Bool) -> [Question] {
        var questions: [Question] = []
        if typed.hasPrefix("."), !old.hasPrefix(".") { questions.append(.beginsWithDot) }
        let before = isPlainFolder ? "" : fileExtension(of: old)
        let after = fileExtension(of: typed)
        if before != after {
            if before.isEmpty {
                questions.append(.addsExtension(after))
            } else if after.isEmpty {
                questions.append(.removesExtension(before))
            } else if before.lowercased() != after.lowercased() {
                questions.append(.changesExtension(from: before, to: after))
            }
        }
        return questions
    }

    /// The extension of a name with its dot (".txt"), or "" when it has none. A name that is nothing but
    /// a dot and letters (".profile") has no extension, and an extension has no spaces in it, so that a
    /// sentence ending in "… v2. final" is not taken for one.
    public static func fileExtension(of name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        let ext = name[name.index(after: dot)...]
        guard !ext.isEmpty, !ext.contains(" ") else { return "" }
        return String(name[dot...])
    }

    /// The name without its extension: the part that is selected when a rename starts.
    public static func stem(of name: String) -> String {
        String(name.dropLast(fileExtension(of: name).count))
    }

    /// The first of "name", "name 2", "name 3", … that `isTaken` does not hold: how Finder names a new
    /// folder ("untitled folder 2") and the incoming item of Keep Both. The number goes before the
    /// extension ("report 2.pdf").
    public static func firstFree(_ name: String, hasExtension: Bool, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        let ext = hasExtension ? fileExtension(of: name) : ""
        let stem = String(name.dropLast(ext.count))
        var number = 2
        while true {
            let candidate = "\(stem) \(number)\(ext)"
            if !isTaken(candidate) { return candidate }
            number += 1
        }
    }

    /// The name Finder gives a duplicate: "report copy.pdf", then "report copy 2.pdf", …; a folder's dot
    /// is part of its name ("v1.2 copy").
    public static func duplicateName(of name: String, hasExtension: Bool, isTaken: (String) -> Bool) -> String {
        let ext = hasExtension ? fileExtension(of: name) : ""
        let stem = String(name.dropLast(ext.count))
        let first = "\(stem) copy\(ext)"
        guard isTaken(first) else { return first }
        var number = 2
        while true {
            let candidate = "\(stem) copy \(number)\(ext)"
            if !isTaken(candidate) { return candidate }
            number += 1
        }
    }

    /// Finder's name for a new folder, and for the folder that New Folder with Selection makes.
    public static let untitledFolder = "untitled folder"
    public static let folderWithItems = "New Folder With Items"
}
