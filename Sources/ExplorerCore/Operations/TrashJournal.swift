import Foundation

/// Where the items Explorer moved to the Trash itself came from.
///
/// Finder notes where an item was only when Finder moves it to the Trash (`TrashRecords` reads those
/// notes). For what Explorer moved there with the system's own call, this journal is the record Put Back
/// goes by. It is a small file of Explorer's own; entries whose item is no longer in the Trash (put back,
/// emptied) are dropped when it is read.
///
/// A place in the Trash is a name, and names come back: once the Trash was emptied (or the item taken out
/// by Finder), another item of the same name gets the same place. Each entry therefore also keeps what
/// the item was (`mark`), and an entry whose place holds another item now is dropped instead of sending
/// that item to where the first one came from.
public actor TrashJournal {
    /// Where the journal is kept. Nil: in memory only (for tests that have nothing to keep).
    private let file: URL?
    /// Trash path → the path the item had.
    private var entries: [String: String] = [:]
    /// Trash path → what the item there was when it was noted (`mark`). None for an item that could not be
    /// looked at then, and for entries written before marks were kept: those are believed as they are.
    private var marks: [String: String] = [:]
    /// Trash paths, oldest first, to keep the journal from growing without end.
    private var order: [String] = []
    private var isLoaded = false

    /// At most this many items are remembered.
    static let limit = 5_000

    public init(file: URL) {
        self.file = file
    }

    /// A journal that writes no file: what it is told it knows for as long as it lives. For tests, whose
    /// worlds would otherwise each leave a file to clean up (and did, when an item went to the Trash just
    /// as its test ended: the note was written after the world had removed its file).
    public init() {
        file = nil
    }

    /// Notes where items that were just moved to the Trash came from.
    public func note(_ moves: [(original: URL, inTrash: URL)]) {
        load()
        for move in moves {
            let key = move.inTrash.standardizedFileURL.path
            if entries[key] == nil { order.append(key) }
            entries[key] = move.original.standardizedFileURL.path
            marks[key] = Self.mark(ofItemAt: key)
        }
        if order.count > Self.limit {
            for key in order.prefix(order.count - Self.limit) {
                entries[key] = nil
                marks[key] = nil
            }
            order.removeFirst(order.count - Self.limit)
        }
        save()
    }

    /// Where the item at `inTrash` came from, when Explorer moved it there.
    public func original(of inTrash: URL) -> URL? {
        load()
        let key = inTrash.standardizedFileURL.path
        guard let original = entries[key] else { return nil }
        // Another item has that place in the Trash now: where the first one came from says nothing of it.
        if let mark = marks[key], Self.mark(ofItemAt: key) != mark {
            entries[key] = nil
            marks[key] = nil
            order.removeAll { $0 == key }
            save()
            return nil
        }
        return URL(fileURLWithPath: original)
    }

    /// What tells the item at a place in the Trash from another that takes the same name there later: when
    /// it was created, and what kind of thing it is (a move into the Trash changes neither). Nil when
    /// nothing is there.
    private static func mark(ofItemAt path: String) -> String? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return "\(info.st_birthtimespec.tv_sec).\(info.st_birthtimespec.tv_nsec).\(info.st_mode & S_IFMT)"
    }

    /// Forgets items that left the Trash.
    public func forget(_ items: [URL]) {
        load()
        for item in items {
            let key = item.standardizedFileURL.path
            entries[key] = nil
            marks[key] = nil
            order.removeAll { $0 == key }
        }
        save()
    }

    /// Each item: its place in the Trash, where it came from and, when it is known, its mark.
    private struct Stored: Codable {
        var items: [[String]]
    }

    private func load() {
        guard !isLoaded else { return }
        isLoaded = true
        guard let file, let data = try? Data(contentsOf: file), let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        for pair in stored.items where pair.count >= 2 {
            // What is no longer in the Trash is no longer anything to put back.
            guard FileChanges.exists(URL(fileURLWithPath: pair[0])), entries[pair[0]] == nil else { continue }
            entries[pair[0]] = pair[1]
            if pair.count > 2 { marks[pair[0]] = pair[2] }
            order.append(pair[0])
        }
    }

    private func save() {
        guard let file else { return }
        let stored = Stored(items: order.compactMap { key -> [String]? in
            guard let original = entries[key] else { return nil }
            if let mark = marks[key] { return [key, original, mark] }
            return [key, original]
        })
        guard let data = try? JSONEncoder().encode(stored) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
