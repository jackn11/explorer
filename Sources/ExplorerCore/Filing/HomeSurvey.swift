import Foundation

/// A home folder as the filing assistant is shown it: the folders that are kept, each with its files, and the
/// loose files (the top of Downloads and the Desktop) to find places for. Only names, dates, sizes and the
/// first words of files are read; nothing is changed.
///
/// The method is the filing lab's (`explorer-filing-lab`, `big.py`), which was measured on made-up homes of up
/// to 10,006 folders: whatever differs from it here is a fact a Mac has and the lab's files did not (where a
/// file was downloaded from), or a limit a real home needs (hidden folders, packages, Library).
public struct HomeSurvey: Sendable {
    public struct File: Sendable, Equatable {
        /// Its name, and its path from the home folder ("Downloads/Statement.pdf").
        public var name: String
        public var path: String
        public var modified: Date
        public var size: Int64
        /// Its first words (at most 300 characters, on one line); empty when nothing in it could be read.
        public var text: String
        /// True for a file with contents of which nothing could be read (a scan, a picture without words).
        public var unreadable: Bool
        /// For a loose file: the kept file it is an exact copy of, byte for byte.
        public var identicalTo: String?
        /// For a loose file: the site it was downloaded from, when the Mac noted one.
        public var source: String?
        /// A loose folder (in Downloads, or dropped on the Filing page): placed whole, with what it holds.
        public var isFolder = false
        /// For a loose folder: how many files are in it, at every depth (counted up to `mostCounted`).
        public var files = 0

        public init(name: String, path: String, modified: Date, size: Int64, text: String, unreadable: Bool = false,
                    identicalTo: String? = nil, source: String? = nil) {
            self.name = name
            self.path = path
            self.modified = modified
            self.size = size
            self.text = text
            self.unreadable = unreadable
            self.identicalTo = identicalTo
            self.source = source
        }
    }

    /// How a file's first words are read. The live app reads documents, PDFs and pictures (`DocumentText`);
    /// tests read the bytes as the lab did.
    public struct Reading: Sendable {
        /// The words of a loose file: all of what can be read (nil when nothing).
        public var loose: @Sendable (URL) -> String?
        /// The words of a kept file. Only the first five files of each folder are read, so this should be
        /// quick (a real home has thousands of folders): plain text is, a scan read by Vision is not.
        public var kept: @Sendable (URL) -> String?
        /// Where a loose file was downloaded from.
        public var source: @Sendable (URL) -> String?

        public init(loose: @escaping @Sendable (URL) -> String?, kept: @escaping @Sendable (URL) -> String?,
                    source: @escaping @Sendable (URL) -> String? = { _ in nil }) {
            self.loose = loose
            self.kept = kept
            self.source = source
        }

        /// The lab's reading: a file is its bytes as UTF-8, unless it starts with a zero byte (a made-up scan).
        public static let bytes = Reading(loose: Reading.plainBytes, kept: Reading.plainBytes)

        @Sendable public static func plainBytes(_ url: URL) -> String? {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: 4096), let first = data.first, first != 0 else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
    }

    public var home: URL
    /// The folders that are kept, by their path from the home folder ("Clients/Birch Dental"), each with its
    /// files in order of name. Folders that hold only folders, and empty ones, are here too.
    public var folders: [String: [File]]
    /// Every folder path in the order of a walk that takes names in order: what "the folders in it" lists.
    public var order: [String]
    public var loose: [File]
    /// True when the home was larger than a survey reads (`mostFiles`): the rest is not shown to the model.
    public var cutShort: Bool

    /// The folders whose top files are loose ones.
    public static let looseFolders = ["Downloads", "Desktop"]
    /// Folders at the top of the home that are not the user's filing: the system's, and the apps'.
    static let notFiling: Set<String> = ["Library", "Applications", "Public"]
    /// Folders anywhere that hold a program's parts, not the user's documents.
    static let programFolders: Set<String> = ["node_modules", ".git", "__pycache__", "DerivedData", "Pods", ".build", "venv", ".venv"]
    public static let mostFiles = 300_000
    static let mostCharacters = 300
    /// A loose folder's files are counted up to this many, and this many of the names at its top are shown.
    static let mostCounted = 1_000
    static let namesShown = 12

    public init(home: URL, folders: [String: [File]], order: [String], loose: [File], cutShort: Bool = false) {
        self.home = home
        self.folders = folders
        self.order = order
        self.loose = loose
        self.cutShort = cutShort
    }

    /// Reads the home. `looseFolders` are read at their top only; the files there are the loose ones. `extra` are
    /// files to find places for wherever they are (dropped on the Filing page): each is a loose file too, named by
    /// its path from the home, or by its whole path when it is outside the home.
    public static func make(home: URL, looseFolders: [String] = looseFolders, extra: [URL] = [], reading: Reading,
                            mostFiles: Int = mostFiles) -> HomeSurvey {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey,
                                      .contentModificationDateKey, .fileSizeKey]
        var folders: [String: [File]] = [:]
        var order: [String] = []
        var seen = 0
        var cutShort = false

        func entries(of folder: URL) -> [URL] {
            let found = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [])) ?? []
            return found.sorted { $0.lastPathComponent.unicodeScalars.lexicographicallyPrecedes($1.lastPathComponent.unicodeScalars) }
        }
        func file(_ url: URL, path: String, values: URLResourceValues) -> File {
            File(name: url.lastPathComponent, path: path, modified: values.contentModificationDate ?? .distantPast,
                 size: Int64(values.fileSize ?? 0), text: "")
        }
        // A loose folder: the names at its top (its words, for the model and the word search) and how many files it holds.
        func folder(_ url: URL, path: String, values: URLResourceValues) -> File {
            var made = file(url, path: path, values: values)
            made.isFolder = true
            made.size = 0
            let names = entries(of: url).map(\.lastPathComponent).filter { !$0.hasPrefix(".") }
            made.text = names.prefix(namesShown).joined(separator: ", ") + (names.count > namesShown ? " and \(names.count - namesShown) more" : "")
            var count = 0
            let walker = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while count < mostCounted, let next = walker?.nextObject() as? URL {
                if (try? next.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { count += 1 }
            }
            made.files = count
            return made
        }
        // Kept folders, depth first with names in order, as the lab walked them.
        func walk(_ folder: URL, path: String) {
            folders[path] = []
            order.append(path)
            var subfolders: [(URL, String)] = []
            for url in entries(of: folder) {
                let name = url.lastPathComponent
                guard let values = try? url.resourceValues(forKeys: Set(keys)), !skipped(name, values) else { continue }
                let inner = path + "/" + name
                if values.isDirectory == true && values.isPackage != true {
                    if !programFolders.contains(name) { subfolders.append((url, inner)) }
                } else if values.isRegularFile == true || values.isPackage == true {
                    seen += 1
                    if seen > mostFiles { cutShort = true; return }
                    folders[path, default: []].append(file(url, path: inner, values: values))
                }
            }
            for (url, inner) in subfolders where !cutShort { walk(url, path: inner) }
        }
        for url in entries(of: home) {
            let name = url.lastPathComponent
            guard let values = try? url.resourceValues(forKeys: Set(keys)), !skipped(name, values),
                  values.isDirectory == true, values.isPackage != true,
                  !looseFolders.contains(name), !notFiling.contains(name) else { continue }
            if cutShort { break }
            walk(url, path: name)
        }

        // The loose files: the top of each loose folder, in order of name without regard to case.
        var loose: [File] = []
        for top in looseFolders.sorted(by: { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) }) {
            for url in entries(of: home.appendingPathComponent(top, isDirectory: true)) {
                let name = url.lastPathComponent
                // Files and folders; an app or another package is the user's to place.
                guard let values = try? url.resourceValues(forKeys: Set(keys)), !skipped(name, values) else { continue }
                if values.isRegularFile == true {
                    loose.append(file(url, path: top + "/" + name, values: values))
                } else if values.isDirectory == true, values.isPackage != true {
                    loose.append(folder(url, path: top + "/" + name, values: values))
                }
            }
        }
        for url in extra {
            let path = Self.path(of: url, home: home)
            guard !loose.contains(where: { $0.path == path }), let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isRegularFile == true {
                loose.append(file(url, path: path, values: values))
            } else if values.isDirectory == true, values.isPackage != true {
                loose.append(folder(url, path: path, values: values))
            }
        }
        // Reading a picture's words takes Vision about half a second, so loose files are read side by side.
        let read = Gathered(count: loose.count)
        DispatchQueue.concurrentPerform(iterations: loose.count) { index in
            // A folder's words are the names in it, read already.
            if loose[index].isFolder { return read.put(index, text: loose[index].text, source: nil) }
            let url = Self.url(of: loose[index].path, home: home)
            let text = loose[index].size > 0 ? String((reading.loose(url).map(Self.oneLine) ?? "").prefix(mostCharacters)) : ""
            read.put(index, text: text, source: reading.source(url))
        }
        for index in loose.indices {
            (loose[index].text, loose[index].source) = read.got(index)
            loose[index].unreadable = loose[index].size > 0 && loose[index].text.isEmpty
        }
        loose = loose.enumerated().sorted { a, b in
            let x = a.element.name.lowercased(), y = b.element.name.lowercased()
            return x == y ? a.offset < b.offset : x.unicodeScalars.lexicographicallyPrecedes(y.unicodeScalars)
        }.map(\.element)

        // The first five files of each folder are read: the word search looks at their words.
        for path in order {
            guard var files = folders[path], !files.isEmpty else { continue }
            for index in files.indices.prefix(5) {
                files[index].text = String((reading.kept(home.appendingPathComponent(files[index].path)).map(Self.oneLine) ?? "").prefix(mostCharacters))
            }
            folders[path] = files
        }

        var survey = HomeSurvey(home: home, folders: folders, order: order, loose: loose, cutShort: cutShort)
        survey.markCopies()
        return survey
    }

    /// A file named by its path from the home, or by its whole path when it is outside the home.
    public static func url(of path: String, home: URL) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : home.appendingPathComponent(path)
    }

    public func url(of file: File) -> URL { Self.url(of: file.path, home: home) }

    /// How a file is named to the model: its path from the home, or its whole path when it is outside the home.
    public static func path(of url: URL, home: URL) -> String {
        let full = url.standardized.path, homePath = home.standardized.path + "/"
        return full.hasPrefix(homePath) ? String(full.dropFirst(homePath.count)) : full
    }

    /// Hidden files, aliases and the Finder's own files are not the user's.
    static func skipped(_ name: String, _ values: URLResourceValues) -> Bool {
        name.hasPrefix(".") || name == "Icon\r" || values.isHidden == true || values.isSymbolicLink == true
    }

    /// Text on one line, its runs of spaces and line breaks made single spaces.
    public static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    /// Notes for each loose file that is an exact copy of a kept file, byte for byte. Only kept files of the same
    /// size are read. The model is told which loose files are copies, and only those may go to the Trash.
    mutating func markCopies() {
        let sizes = Set(loose.filter { $0.size > 0 }.map(\.size))
        guard !sizes.isEmpty else { return }
        var bySize: [Int64: [String]] = [:]
        for path in order {
            for file in folders[path] ?? [] where sizes.contains(file.size) { bySize[file.size, default: []].append(file.path) }
        }
        for index in loose.indices where loose[index].size > 0 && !loose[index].isFolder {
            guard let candidates = bySize[loose[index].size] else { continue }
            let mine = Self.url(of: loose[index].path, home: home)
            // A dropped file that is itself kept is not a copy of itself.
            loose[index].identicalTo = candidates.first { $0 != loose[index].path && Self.sameBytes(mine, home.appendingPathComponent($0)) }
        }
    }

    static func sameBytes(_ a: URL, _ b: URL) -> Bool {
        guard let x = try? FileHandle(forReadingFrom: a), let y = try? FileHandle(forReadingFrom: b) else { return false }
        defer { try? x.close(); try? y.close() }
        while true {
            let one = (try? x.read(upToCount: 1 << 20)) ?? Data()
            let two = (try? y.read(upToCount: 1 << 20)) ?? Data()
            if one != two { return false }
            if one.isEmpty { return true }
        }
    }
}

/// What side-by-side reads found, kept under a lock.
private final class Gathered: @unchecked Sendable {
    private var texts: [String]
    private var sources: [String?]
    private let lock = NSLock()

    init(count: Int) {
        texts = Array(repeating: "", count: count)
        sources = Array(repeating: nil, count: count)
    }

    func put(_ index: Int, text: String, source: String?) {
        lock.lock(); defer { lock.unlock() }
        texts[index] = text
        sources[index] = source
    }

    func got(_ index: Int) -> (String, String?) {
        lock.lock(); defer { lock.unlock() }
        return (texts[index], sources[index])
    }
}
