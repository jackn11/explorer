import Foundation

/// One line of the record of changes: a `FileChange` as it was written down, with who made it and when,
/// and what the item was.
public struct ChangeRecord: Codable, Sendable, Equatable, Identifiable {
    /// Sortable by time, unique.
    public var id: String
    public var time: Date
    /// Who made the change: "explorer" for the app, or the name a tool or agent gave.
    public var by: String
    public var run: String
    public var action: FileChange.Action
    public var cause: FileChange.Cause?
    public var undoes: String?
    public var from: String?
    public var to: String
    /// What identifies the item after the change (`FileIdentity`), and when it was created.
    public var volume: String?
    public var file: UInt64?
    public var created: Date?
    /// "file", "folder" or "package", and bytes (for a file).
    public var kind: String?
    public var size: Int64?
    public var reason: String?
    public var proposal: String?

    public init(id: String, time: Date, by: String, run: String, action: FileChange.Action, cause: FileChange.Cause? = nil,
                undoes: String? = nil, from: String?, to: String, volume: String? = nil, file: UInt64? = nil,
                created: Date? = nil, kind: String? = nil, size: Int64? = nil, reason: String? = nil, proposal: String? = nil) {
        self.id = id
        self.time = time
        self.by = by
        self.run = run
        self.action = action
        self.cause = cause
        self.undoes = undoes
        self.from = from
        self.to = to
        self.volume = volume
        self.file = file
        self.created = created
        self.kind = kind
        self.size = size
        self.reason = reason
        self.proposal = proposal
    }

    /// The item's identity when it was written down, if it was known.
    public var identity: FileIdentity? {
        guard let volume, let file else { return nil }
        return FileIdentity(volume: volume, file: file)
    }

    public var fromURL: URL? { from.map { URL(fileURLWithPath: $0) } }
    public var toURL: URL { URL(fileURLWithPath: to) }
}

/// The record of every change Explorer made to where items are and what they are called: moved, renamed,
/// sent to the Trash, put back, new folders, and the undos and redos of those. It is what "where did it
/// go" is answered from, and what a change is taken back from after a restart.
///
/// One file of JSON lines (`Changes.jsonl`): appended, never rewritten. A line is written whole with one
/// `write` under a file lock, so the app and a tool appending at the same time never mix their lines; a
/// line left torn by a crash is skipped when the file is read, and the next append starts on a line of its
/// own. Lines another program appended are taken up by `refresh()`.
public actor ChangeLog {
    /// Where the record is kept. Nil: in memory only (tests).
    public let file: URL?
    private var records: [ChangeRecord] = []
    private var known: Set<String> = []
    /// How much of the file has been read, in bytes, up to the end of the last whole line.
    private var readUpTo: UInt64 = 0
    private var counter = 0

    public init(file: URL?) {
        self.file = file
    }

    /// A record kept in memory only.
    public init() {
        file = nil
    }

    /// Writes changes down. Each gets an id, the time, who made it and, when the item can be looked at,
    /// its identity, kind and size (read here, off the main thread).
    @discardableResult
    public func append(_ changes: [FileChange], by: String, at time: Date = Date()) -> [ChangeRecord] {
        let made = changes.map { change in record(for: change, by: by, at: time) }
        append(made)
        return made
    }

    /// Writes records down as they are (a tool's, or an import).
    public func append(_ made: [ChangeRecord]) {
        guard !made.isEmpty else { return }
        if let file {
            refresh()
            let encoder = Self.encoder
            var data = Data()
            for record in made {
                guard let line = try? encoder.encode(record) else { continue }
                data.append(line)
                data.append(0x0A)
            }
            // Kept now so it is seen at once; the next refresh reads it back with whatever another program
            // appended meanwhile, and skips it by its id.
            if Self.appendLocked(data, to: file) { keep(made) }
        } else {
            keep(made)
        }
    }

    /// Every record, oldest first, with what other programs appended since the last look.
    public func all() -> [ChangeRecord] {
        refresh()
        return records
    }

    /// The records of one run.
    public func records(ofRun run: String) -> [ChangeRecord] {
        all().filter { $0.run == run }
    }

    /// Takes up lines appended since the last read. A torn last line is left for the next look (it may be
    /// half written right now); a line that does not read as a record is skipped.
    public func refresh() {
        guard let file, let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        guard end > readUpTo else { return }
        try? handle.seek(toOffset: readUpTo)
        guard let data = try? handle.readToEnd(), !data.isEmpty else { return }
        guard let lastNewline = data.lastIndex(of: 0x0A) else { return }
        let whole = data[data.startIndex...lastNewline]
        let decoder = Self.decoder
        for line in whole.split(separator: 0x0A, omittingEmptySubsequences: true) {
            if let record = try? decoder.decode(ChangeRecord.self, from: Data(line)) { keep([record]) }
        }
        readUpTo += UInt64(whole.count)
    }

    private func keep(_ new: [ChangeRecord]) {
        for record in new where known.insert(record.id).inserted {
            records.append(record)
        }
    }

    // MARK: Making a record

    private func record(for change: FileChange, by: String, at time: Date) -> ChangeRecord {
        counter += 1
        let id = String(format: "%013d-%04d-%@", Int64(time.timeIntervalSince1970 * 1000), counter % 10_000,
                        String(UUID().uuidString.prefix(6)).lowercased())
        var record = ChangeRecord(id: id, time: time, by: by, run: change.run, action: change.action, cause: change.cause,
                                  undoes: change.undoes, from: change.from?.standardizedFileURL.path,
                                  to: change.to.standardizedFileURL.path, reason: change.reason, proposal: change.proposal)
        let item = change.item ?? ChangedItem.read(change.to)
        record.volume = item?.identity?.volume
        record.file = item?.identity?.file
        record.created = item?.created
        if let values = try? change.to.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .fileSizeKey]) {
            if values.isPackage == true {
                record.kind = "package"
            } else if values.isDirectory == true {
                record.kind = "folder"
            } else {
                record.kind = "file"
                record.size = values.fileSize.map(Int64.init)
            }
        }
        return record
    }

    // MARK: The file

    /// Appends `data` under an exclusive lock, starting on a line of its own when the file ends in a torn
    /// line. True when all of it was written.
    static func appendLocked(_ data: Data, to file: URL) -> Bool {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = file.withUnsafeFileSystemRepresentation { path in open(path!, O_WRONLY | O_APPEND | O_CREAT, 0o600) }
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { return false }
        defer { flock(fd, LOCK_UN) }
        var out = data
        var info = stat()
        if fstat(fd, &info) == 0, info.st_size > 0 {
            var last: UInt8 = 0
            let reader = file.withUnsafeFileSystemRepresentation { path in open(path!, O_RDONLY) }
            if reader >= 0 {
                if pread(reader, &last, 1, info.st_size - 1) == 1, last != 0x0A { out.insert(0x0A, at: 0) }
                close(reader)
            }
        }
        return out.withUnsafeBytes { buffer -> Bool in
            guard let base = buffer.baseAddress else { return true }
            return write(fd, base, buffer.count) == buffer.count
        }
    }

    static func size(of file: URL) -> UInt64 {
        var info = stat()
        guard file.withUnsafeFileSystemRepresentation({ lstat($0!, &info) }) == 0 else { return 0 }
        return UInt64(info.st_size)
    }

    /// Times are written in local time with their offset, as a person reads them in the file.
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(timeStyle))
        }
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date(text, strategy: timeStyle) { return date }
            if let date = try? Date(text, strategy: Date.ISO8601FormatStyle()) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a time: \(text)"))
        }
        return decoder
    }

    static var timeStyle: Date.ISO8601FormatStyle {
        Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current)
    }
}
