import Foundation
import Testing
@testable import ExplorerSystem

/// Files shaped like Finder's `.DS_Store`, built here; no folder's real one is read by these tests.
enum DSStoreFixture {
    static func be32(_ value: Int) -> Data {
        Data([UInt8(value >> 24 & 0xff), UInt8(value >> 16 & 0xff), UInt8(value >> 8 & 0xff), UInt8(value & 0xff)])
    }

    static func utf16(_ text: String) -> Data {
        var data = Data()
        for unit in text.utf16 {
            data.append(UInt8(unit >> 8))
            data.append(UInt8(unit & 0xff))
        }
        return data
    }

    /// One record: the name it is about, the setting, the kind of value, the value's bytes.
    static func record(_ name: String, _ field: String, _ kind: String, _ payload: Data) -> Data {
        be32(name.utf16.count) + utf16(name) + Data(field.utf8) + Data(kind.utf8) + payload
    }

    static func long(_ name: String, _ field: String, _ value: Int) -> Data { record(name, field, "long", be32(value)) }
    static func short(_ name: String, _ field: String, _ value: Int) -> Data { record(name, field, "shor", be32(value)) }
    static func bool(_ name: String, _ field: String, _ value: Bool) -> Data { record(name, field, "bool", Data([value ? 1 : 0])) }
    static func blob(_ name: String, _ field: String, _ value: Data) -> Data { record(name, field, "blob", be32(value.count) + value) }
    static func type(_ name: String, _ field: String, _ value: String) -> Data { record(name, field, "type", Data(value.utf8)) }
    static func string(_ name: String, _ field: String, _ value: String) -> Data {
        record(name, field, "ustr", be32(value.utf16.count) + utf16(value))
    }
    static func comp(_ name: String, _ field: String, _ value: UInt64) -> Data {
        record(name, field, "comp", be32(Int(value >> 32)) + be32(Int(value & 0xffff_ffff)))
    }

    static func plist(_ values: [String: Any]) -> Data {
        (try? PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)) ?? Data()
    }

    /// A leaf node: its records.
    static func leaf(_ records: [Data]) -> Data {
        be32(0) + be32(records.count) + records.reduce(Data(), +)
    }

    /// An inner node: each record with the block that comes before it, then the block after the last.
    static func inner(_ pairs: [(before: Int, record: Data)], last: Int) -> Data {
        be32(last) + be32(pairs.count) + pairs.reduce(Data()) { $0 + be32($1.before) + $1.record }
    }

    /// A whole file. Block 0 is the allocator's table, block 1 the tree's header, `nodes` are blocks 2 and up.
    static func file(nodes: [Data], root: Int = 2) -> Data {
        let tableOffset = 0x800, tableLog = 11
        var blocks: [(offset: Int, log: Int, body: Data)] = []
        blocks.append((0x20, 5, be32(root) + be32(nodes.count > 1 ? 1 : 0) + be32(0) + be32(nodes.count) + be32(0x1000)))
        var offset = 0x1000
        for node in nodes {
            blocks.append((offset, 12, node))
            offset += 0x1000
        }
        let count = 1 + blocks.count
        var table = be32(count) + be32(0) + be32(tableOffset | tableLog)
        for block in blocks { table += be32(block.offset | block.log) }
        table += Data(count: 4 * (256 - count))
        table += be32(1) + Data([4]) + Data("DSDB".utf8) + be32(1)
        table += Data(count: 4 * 32)
        var data = Data(count: 4 + offset)
        func put(_ bytes: Data, at position: Int) {
            data.replaceSubrange(position..<position + bytes.count, with: bytes)
        }
        put(Data([0, 0, 0, 1]) + Data("Bud1".utf8) + be32(tableOffset) + be32(1 << tableLog) + be32(tableOffset), at: 0)
        put(table, at: 4 + tableOffset)
        for block in blocks { put(block.body, at: 4 + block.offset) }
        return data
    }

    static var iconOptions: [String: Any] {
        ["iconSize": 64.0, "gridSpacing": 54.0, "textSize": 12.0, "axTextSize": 12.0, "labelOnBottom": true,
         "showItemInfo": false, "showIconPreview": true, "arrangeBy": "name", "viewOptionsVersion": 1]
    }

    /// A file of the shape Finder writes for a folder with options of its own: the folder's own window and
    /// icon view options and its view, then records about the items in it.
    static func applications(iconOptions: [String: Any] = iconOptions) -> Data {
        file(nodes: [leaf([
            blob(".", "bwsp", plist(["ShowStatusBar": false, "WindowBounds": "{{100, 100}, {800, 500}}"])),
            blob(".", "icvp", plist(iconOptions)),
            long(".", "vSrn", 1),
            type(".", "vstl", "clmv"),
            comp("Alpha.app", "lg1S", 123_456_789_012),
            blob("Beta", "Iloc", Data(count: 16)),
            string("Beta", "cmmt", "a note"),
            short("Gamma", "fwvh", 7),
            bool("Gamma", "xbol", true),
        ])])
    }
}

@Suite struct FolderViewSettingsTests {
    @Test func theRecordsOfALeafAreRead() throws {
        let file = DSStoreFixture.applications()
        let own = try DSStore.records(about: ".", in: file)
        #expect(own.map(\.field) == ["bwsp", "icvp", "vSrn", "vstl"])
        #expect(own[2].value == .integer(1))
        #expect(own[3].value == .type("clmv"))
        let all = try DSStore.records(in: file)
        #expect(all.map(\.name) == [".", ".", ".", ".", "Alpha.app", "Beta", "Beta", "Gamma", "Gamma"])
        #expect(all[4].value == .integer(123_456_789_012))
        #expect(all[5].value == .data(Data(count: 16)))
        #expect(all[6].value == .string("a note"))
        #expect(all[7].value == .integer(7))
        #expect(all[8].value == .bool(true))
    }

    @Test func aTreeOfTwoLevelsIsReadInOrder() throws {
        // Block 2 is the inner node; blocks 3 and 4 are its leaves, before and after its one record.
        let options = DSStoreFixture.plist(DSStoreFixture.iconOptions)
        let file = DSStoreFixture.file(nodes: [
            DSStoreFixture.inner([(before: 3, record: DSStoreFixture.type(".", "vstl", "icnv"))], last: 4),
            DSStoreFixture.leaf([DSStoreFixture.long(".", "aaaa", 1), DSStoreFixture.blob(".", "icvp", options)]),
            DSStoreFixture.leaf([DSStoreFixture.comp("Alpha.app", "lg1S", 5), DSStoreFixture.string("Beta", "cmmt", "a note")]),
        ])
        #expect(try DSStore.records(in: file).map(\.field) == ["aaaa", "icvp", "vstl", "lg1S", "cmmt"])
        #expect(try DSStore.records(about: ".", in: file).map(\.field) == ["aaaa", "icvp", "vstl"])
        #expect(FolderViewSettings.decode(file)?.iconView?.iconSize == 64)
    }

    @Test func aFoldersOwnIconViewOptionsAreDecoded() throws {
        let settings = try #require(FolderViewSettings.decode(DSStoreFixture.applications()))
        let options = try #require(settings.iconView)
        #expect(options.iconSize == 64)
        #expect(options.gridSpacing == 54)
        #expect(options.textSize == 12)
        #expect(options.displayTextSize == 12)
        #expect(options.labelOnBottom)
        #expect(options.arrangeBy == .sorted(.name))
        // An option the file does not give takes Finder's default; a size that makes no sense counts as missing.
        var odd = DSStoreFixture.iconOptions
        odd["iconSize"] = -3.0
        odd["gridSpacing"] = nil
        odd["axTextSize"] = 15.0
        let read = try #require(FolderViewSettings.decode(DSStoreFixture.applications(iconOptions: odd))?.iconView)
        #expect(read.iconSize == IconViewOptions().iconSize)
        #expect(read.gridSpacing == IconViewOptions().gridSpacing)
        #expect(read.displayTextSize == 15)
    }

    /// Where Finder has a folder's icons: its `Iloc` records, the middle of each icon as two whole numbers.
    @Test func whereFinderHasTheIconsIsRead() throws {
        func place(_ x: Int, _ y: Int) -> Data {
            DSStoreFixture.be32(x) + DSStoreFixture.be32(y) + Data([0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0, 0])
        }
        let file = DSStoreFixture.file(nodes: [DSStoreFixture.leaf([
            DSStoreFixture.blob("Alpha", "Iloc", place(120, 80)), DSStoreFixture.blob("Beta", "Iloc", place(300, 80)),
            // Not a place: too short, and Finder's "no place yet".
            DSStoreFixture.blob("Gamma", "Iloc", Data([1, 2])), DSStoreFixture.blob("Delta", "Iloc", Data(repeating: 0xff, count: 16)),
            DSStoreFixture.string("Beta", "cmmt", "a note"),
        ])])
        let settings = try #require(FolderViewSettings.decode(file))
        #expect(settings.iconView == nil)
        #expect(settings.iconPositions == ["Alpha": CGPoint(x: 120, y: 80), "Beta": CGPoint(x: 300, y: 80)])
        #expect(FolderViewSettings.position(fromIloc: place(7, 9)) == CGPoint(x: 7, y: 9))
    }

    @Test func aFolderWithoutOptionsOfItsOwnGivesNothing() throws {
        let file = DSStoreFixture.file(nodes: [DSStoreFixture.leaf([
            DSStoreFixture.blob(".", "bwsp", DSStoreFixture.plist(["ShowStatusBar": false])),
            DSStoreFixture.blob("Beta", "icvp", DSStoreFixture.plist(DSStoreFixture.iconOptions)),
        ])])
        #expect(try DSStore.records(about: ".", in: file).count == 1)
        #expect(FolderViewSettings.decode(file) == nil)
        // Options that are not a property list are passed over.
        let broken = DSStoreFixture.file(nodes: [DSStoreFixture.leaf([DSStoreFixture.blob(".", "icvp", Data("not a list".utf8))])])
        #expect(FolderViewSettings.decode(broken) == nil)
    }

    @Test func aFileOfAnotherShapeGivesNothingAndNeverCrashes() throws {
        let good = DSStoreFixture.applications()
        #expect(FolderViewSettings.decode(Data()) == nil)
        #expect(FolderViewSettings.decode(Data("hello, this is not a settings file at all".utf8)) == nil)
        #expect(throws: DSStore.Malformed.self) { try DSStore.records(in: Data(count: 64)) }
        // Cut short anywhere: nothing, or what could still be read whole; never a crash.
        for length in stride(from: 0, to: good.count, by: 97) {
            _ = FolderViewSettings.decode(good.prefix(length))
        }
        #expect(FolderViewSettings.decode(good.prefix(0x1000 + 40)) == nil)
        // Every byte of the header and of the tree's first node damaged in turn: still no crash.
        for position in Array(0..<40) + Array((4 + 0x1000)..<(4 + 0x1000 + 64)) {
            var damaged = good
            damaged[position] = damaged[position] ^ 0xff
            _ = FolderViewSettings.decode(damaged)
        }
        // A node that names itself as the block before its record does not end the reader in a loop.
        let loop = DSStoreFixture.file(nodes: [DSStoreFixture.inner([(before: 2, record: DSStoreFixture.long(".", "vSrn", 1))], last: 2)])
        #expect(throws: DSStore.Malformed.self) { try DSStore.records(in: loop) }
        // A block the table does not have, and a value of a kind nobody knows the length of.
        let missing = DSStoreFixture.file(nodes: [DSStoreFixture.leaf([DSStoreFixture.long(".", "vSrn", 1)])], root: 9)
        #expect(throws: DSStore.Malformed.self) { try DSStore.records(in: missing) }
        let strange = DSStoreFixture.file(nodes: [DSStoreFixture.leaf([DSStoreFixture.record(".", "what", "zzzz", Data(count: 8))])])
        #expect(throws: DSStore.Malformed.self) { try DSStore.records(in: strange) }
        // The same bytes inside a larger buffer (a slice that does not start at zero) read the same.
        let padded = Data(count: 7) + good
        #expect(try DSStore.records(about: ".", in: padded.dropFirst(7)).count == 4)
    }

    @Test func theReaderReadsAFoldersFileAndNoticesWhenItChanges() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("explorer-dsstore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let reader = FolderViewSettingsReader()
        // No file: no settings.
        #expect(await reader.settings(for: folder) == nil)
        let file = folder.appendingPathComponent(".DS_Store")
        try DSStoreFixture.applications().write(to: file)
        #expect(await reader.settings(for: folder)?.iconView?.iconSize == 64)
        #expect(await reader.settings(for: folder)?.iconView?.iconSize == 64)
        // Finder writes other options: the next read has them.
        var larger = DSStoreFixture.iconOptions
        larger["iconSize"] = 128.0
        larger["arrangeBy"] = "dateModified"
        try DSStoreFixture.applications(iconOptions: larger).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 120)], ofItemAtPath: file.path)
        let read = await reader.settings(for: folder)
        #expect(read?.iconView?.iconSize == 128)
        #expect(read?.iconView?.arrangeBy == .sorted(.dateModified))
        // The file goes: no settings again.
        try FileManager.default.removeItem(at: file)
        #expect(await reader.settings(for: folder) == nil)
        // Something that is not a settings file under that name, and a folder under that name.
        try Data("nothing of the kind".utf8).write(to: file)
        #expect(await reader.settings(for: folder) == nil)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        #expect(await reader.settings(for: folder) == nil)
    }
}
