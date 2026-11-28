import Foundation

// What Finder remembers about one folder's own view: the file `.DS_Store` inside the folder.
//
// Finder writes the options a folder was given with View > Show View Options (without "Use as Defaults")
// into a hidden file in that folder (Applications often has one), and draws that folder with those sizes
// while every other folder gets the general ones. Explorer reads the file so the folder looks the same
// here. It is only ever read:
// nothing of Finder's is written.
//
// The file has no documented format. What is read here is what such files were seen to hold (macOS 27.0) and
// what earlier descriptions of it say (the "Bud1" layout: a block allocator, and in it a tree of records
// named by the item they are about). Every offset and count is checked against the size of the file, and a
// file that does not have the expected shape gives no settings rather than wrong ones.

/// The records of a `.DS_Store` file.
public enum DSStore {
    /// One record's value.
    public enum Value: Equatable, Sendable {
        /// `long`, `shor`, `comp`, `dutc`.
        case integer(UInt64)
        /// `bool`.
        case bool(Bool)
        /// `blob`, `book`: bytes, most often a property list.
        case data(Data)
        /// `type`: four characters, such as `icnv`.
        case type(String)
        /// `ustr`.
        case string(String)
    }

    /// One record: what it is about (an item's name, or "." for the folder itself), which setting, its value.
    public struct Record: Equatable, Sendable {
        public var name: String
        public var field: String
        public var value: Value

        public init(name: String, field: String, value: Value) {
            self.name = name
            self.field = field
            self.value = value
        }
    }

    /// The file does not have the shape of a `.DS_Store`.
    public struct Malformed: Error, Equatable {
        public var reason: String
    }

    /// No more nodes than this are read from one file (a folder of 100,000 items has a few thousand).
    static let nodeLimit = 200_000

    /// The records about `name`, in the file's order. Throws `Malformed` for a file of another shape.
    public static func records(about name: String, in file: Data) throws -> [Record] {
        try records(in: file) { $0 == name }
    }

    /// The records whose name `wanted` accepts, in the file's order.
    public static func records(in file: Data, where wanted: (String) -> Bool = { _ in true }) throws -> [Record] {
        let bytes = Bytes(Data(file))
        // Four bytes, then the allocator's header: "Bud1", where its table is, how long, and where again.
        guard try bytes.u32(0) == 1, try bytes.ascii(4, 4) == "Bud1" else { throw Malformed(reason: "not a Bud1 file") }
        let tableOffset = try bytes.u32(8)
        let tableSize = try bytes.u32(12)
        guard try bytes.u32(16) == tableOffset else { throw Malformed(reason: "the two table offsets differ") }
        // Every offset in the file counts from after the first four bytes.
        let base = 4
        let table = try bytes.slice(base + tableOffset, tableSize)

        // The table: how many blocks, their addresses (in runs of 256), then the named blocks.
        let blockCount = try table.u32(0)
        guard blockCount <= 1_000_000 else { throw Malformed(reason: "too many blocks") }
        var position = 8
        var addresses: [Int] = []
        addresses.reserveCapacity(blockCount)
        for index in 0..<blockCount {
            addresses.append(try table.u32(position + 4 * index))
        }
        position += 4 * ((blockCount + 255) / 256) * 256
        let namedCount = try table.u32(position)
        position += 4
        guard namedCount <= 64 else { throw Malformed(reason: "too many named blocks") }
        var tree: Int?
        for _ in 0..<namedCount {
            let length = try table.u8(position)
            let blockName = try table.ascii(position + 1, length)
            let number = try table.u32(position + 1 + length)
            position += 1 + length + 4
            if blockName == "DSDB" { tree = number }
        }
        guard let tree else { throw Malformed(reason: "no DSDB block") }

        // An address is where the block starts (a multiple of 32) with the power of two of its size in the
        // five low bits.
        func block(_ number: Int) throws -> Bytes {
            guard addresses.indices.contains(number) else { throw Malformed(reason: "no block \(number)") }
            let address = addresses[number]
            let size = 1 << (address & 0x1f)
            return try bytes.slice(base + (address & ~0x1f), size)
        }

        let root = try block(tree).u32(0)
        var result: [Record] = []
        var visited = Set<Int>()

        func walk(_ number: Int, depth: Int) throws {
            guard depth <= 32, visited.insert(number).inserted, visited.count <= nodeLimit else {
                throw Malformed(reason: "the tree does not end")
            }
            let node = try block(number)
            // A node: the block after its last record (zero for a leaf), how many records, the records, each
            // one in an inner node with the block that comes before it.
            let last = try node.u32(0)
            let count = try node.u32(4)
            var at = 8
            for _ in 0..<count {
                if last != 0 {
                    try walk(try node.u32(at), depth: depth + 1)
                    at += 4
                }
                let record = try readRecord(node, &at)
                if wanted(record.name) { result.append(record) }
            }
            if last != 0 { try walk(last, depth: depth + 1) }
        }
        try walk(root, depth: 0)
        return result
    }

    private static func readRecord(_ node: Bytes, _ at: inout Int) throws -> Record {
        let nameLength = try node.u32(at)
        guard nameLength <= 1024 else { throw Malformed(reason: "a name of \(nameLength) characters") }
        let name = try node.utf16(at + 4, nameLength)
        at += 4 + 2 * nameLength
        let field = try node.ascii(at, 4)
        let kind = try node.ascii(at + 4, 4)
        at += 8
        let value: Value
        switch kind {
        case "long", "shor":
            value = .integer(UInt64(try node.u32(at)))
            at += 4
        case "bool":
            value = .bool(try node.u8(at) != 0)
            at += 1
        case "blob", "book":
            let length = try node.u32(at)
            value = .data(try node.slice(at + 4, length).data)
            at += 4 + length
        case "type":
            value = .type(try node.ascii(at, 4))
            at += 4
        case "ustr":
            let length = try node.u32(at)
            value = .string(try node.utf16(at + 4, length))
            at += 4 + 2 * length
        case "comp", "dutc":
            value = .integer(UInt64(try node.u32(at)) << 32 | UInt64(try node.u32(at + 4)))
            at += 8
        default:
            // The length of a value of an unknown kind is not known, so nothing after it can be read.
            throw Malformed(reason: "a value of kind \(kind)")
        }
        return Record(name: name, field: field, value: value)
    }

    /// A run of bytes that is only read through checked offsets.
    private struct Bytes {
        let data: Data

        init(_ data: Data) { self.data = data }

        private func check(_ at: Int, _ count: Int) throws {
            guard at >= 0, count >= 0, at <= data.count, count <= data.count - at else {
                throw Malformed(reason: "\(count) bytes at \(at) of \(data.count)")
            }
        }

        func u8(_ at: Int) throws -> Int {
            try check(at, 1)
            return Int(data[data.startIndex + at])
        }

        func u32(_ at: Int) throws -> Int {
            try check(at, 4)
            let start = data.startIndex + at
            return Int(data[start]) << 24 | Int(data[start + 1]) << 16 | Int(data[start + 2]) << 8 | Int(data[start + 3])
        }

        func slice(_ at: Int, _ count: Int) throws -> Bytes {
            try check(at, count)
            let start = data.startIndex + at
            return Bytes(data[start..<start + count])
        }

        func ascii(_ at: Int, _ count: Int) throws -> String {
            String(decoding: try slice(at, count).data, as: Unicode.ASCII.self)
        }

        func utf16(_ at: Int, _ characters: Int) throws -> String {
            let raw = try slice(at, 2 * characters).data
            var units: [UInt16] = []
            units.reserveCapacity(characters)
            var index = raw.startIndex
            while index < raw.endIndex {
                units.append(UInt16(raw[index]) << 8 | UInt16(raw[index + 1]))
                index += 2
            }
            return String(decoding: units, as: UTF16.self)
        }
    }
}

/// The view options Finder keeps for one folder of its own, where it keeps any.
public struct FolderViewSettings: Sendable, Equatable {
    /// The folder's own icon view options, or nil when it has none (Finder's general ones apply).
    public var iconView: IconViewOptions?
    /// Where Finder has the folder's icons (its `Iloc` records), by item name: the middle of each icon,
    /// measured from the top left of the window's contents. Empty when Finder keeps none for the folder.
    public var iconPositions: [String: CGPoint]

    public init(iconView: IconViewOptions? = nil, iconPositions: [String: CGPoint] = [:]) {
        self.iconView = iconView
        self.iconPositions = iconPositions
    }

    /// The place in an `Iloc` record: two whole numbers at the start, most significant byte first (the
    /// eight bytes after them are not a place). Nil for a record of another shape, and for the value
    /// Finder writes for "no place yet".
    static func position(fromIloc data: Data) -> CGPoint? {
        guard data.count >= 8 else { return nil }
        let bytes = [UInt8](data.prefix(8))
        let x = UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
        let y = UInt32(bytes[4]) << 24 | UInt32(bytes[5]) << 16 | UInt32(bytes[6]) << 8 | UInt32(bytes[7])
        guard x < 1_000_000, y < 1_000_000 else { return nil }
        return CGPoint(x: CGFloat(x), y: CGFloat(y))
    }

    /// The settings in the bytes of a `.DS_Store`, or nil when it holds none that Explorer reads or does
    /// not have the expected shape.
    public static func decode(_ file: Data) -> FolderViewSettings? {
        guard let all = try? DSStore.records(in: file) else { return nil }
        var settings = FolderViewSettings()
        for record in all where record.field == "Iloc" && record.name != "." {
            guard case .data(let data) = record.value, let position = position(fromIloc: data) else { continue }
            settings.iconPositions[record.name] = position
        }
        let records = all.filter { $0.name == "." }
        for record in records where record.field == "icvp" {
            guard case .data(let data) = record.value,
                  let list = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                  let options = list as? [String: Any] else { continue }
            settings.iconView = IconViewOptions(options)
        }
        return settings == FolderViewSettings() ? nil : settings
    }
}

/// Reads folders' own view settings off the main thread and remembers them until the file changes.
public actor FolderViewSettingsReader {
    public static let shared = FolderViewSettingsReader()

    /// Files larger than this are not read (the one in a folder of 100,000 items is a few megabytes).
    static let sizeLimit = 32 << 20

    private struct Entry: Sendable {
        var modified: Date?
        var size: Int
        var settings: FolderViewSettings?
    }

    private enum Outcome: Sendable {
        case noFile
        case unchanged
        case read(Entry)
    }

    private var cache: [String: Entry] = [:]

    public init() {}

    /// The folder's own settings, or nil when Finder keeps none for it (or the file cannot be read).
    public func settings(for folder: URL) async -> FolderViewSettings? {
        let known = cache[folder.path]
        // The disk is read on a thread of its own, not on the actor: a volume that does not answer holds up
        // that one request and no other folder's.
        let outcome = await Task.detached(priority: .userInitiated) { Self.read(folder, known: known) }.value
        switch outcome {
        case .noFile:
            cache[folder.path] = nil
            return nil
        case .unchanged:
            return known?.settings
        case .read(let entry):
            if cache.count > 500 { cache.removeAll() }
            cache[folder.path] = entry
            return entry.settings
        }
    }

    private static func read(_ folder: URL, known: Entry?) -> Outcome {
        let file = folder.appendingPathComponent(".DS_Store", isDirectory: false)
        let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey])
        guard let values, values.isRegularFile == true, let size = values.fileSize, size > 0, size <= sizeLimit else {
            return .noFile
        }
        if let known, known.modified == values.contentModificationDate, known.size == size {
            return .unchanged
        }
        let settings = (try? Data(contentsOf: file, options: [.mappedIfSafe])).flatMap(FolderViewSettings.decode)
        return .read(Entry(modified: values.contentModificationDate, size: size, settings: settings))
    }
}
