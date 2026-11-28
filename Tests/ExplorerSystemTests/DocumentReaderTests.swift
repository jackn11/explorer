import AppKit
import CoreText
import Foundation
import ImageIO
import Testing
@testable import ExplorerSystem

/// The readers for the kinds of document the search by meaning takes in: zip archives, Keynote (and Pages
/// and Numbers), PowerPoint, Excel, Word, Outlook messages, drawings and pictures. The files are made up here (see the end of
/// this file for how); nothing of the user's is read and nothing is shown.
@Suite struct DocumentReaderTests {
    private func scratch() throws -> URL {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func data(_ base64: String) throws -> Data { try #require(Data(base64Encoded: base64)) }

    @Test func aZipArchivesFilesAreReadWhetherPackedOrNot() throws {
        let zip = try #require(ZipFile(data: try data(Made.plain)))
        #expect(zip.entries.map(\.name) == ["sowing.txt", "shed/rakes.txt", "blank.txt"])
        #expect(zip.entries.map(\.method) == [0, 8, 8])
        #expect(zip.contents(named: "sowing.txt").map { String(decoding: $0, as: UTF8.self) } == "sow in early spring")
        #expect(zip.contents(named: "shed/rakes.txt").map { String(decoding: $0, as: UTF8.self) } == String(repeating: "rake and hoe ", count: 40))
        #expect(zip.contents(named: "blank.txt") == Data())
        #expect(zip.contents(named: "absent.txt") == nil)
        // No more than what is asked for is unpacked.
        #expect(zip.contents(named: "shed/rakes.txt", most: 100) == nil)
        // The same archive as a slice of something longer, and things that are no archive.
        let longer = Data([1, 2, 3]) + (try data(Made.plain))
        #expect(ZipFile(data: longer.dropFirst(3))?.entries.count == 3)
        #expect(ZipFile(data: Data("only a line about planting tomatoes in tubs by the fence".utf8)) == nil)
        #expect(ZipFile(data: Data()) == nil)
    }

    @Test func snappyBlocksAreUnpackedPieceByPiece() {
        var output: [UInt8] = [7]
        #expect(Snappy.unpack(Made.snappy[...], appendingTo: &output))
        #expect(String(decoding: output.dropFirst(), as: UTF8.self) == Made.snappyGives)
        // A damaged block is refused: cut short, or repeating from before its own start.
        var other: [UInt8] = []
        #expect(!Snappy.unpack(Made.snappy.dropLast(3), appendingTo: &other))
        other = []
        #expect(!Snappy.unpack([4, 0x01, 0x05], appendingTo: &other))
        // A file of many blocks that each repeat a byte is unpacked no further than the most there is room
        // for: what is unpacked up to then is read.
        var block: [UInt8] = [0xE8, 0x07, 0x00, 0x41]          // 1,000 bytes: a literal "A", then copies
        for _ in 0..<15 { block += [0xFE, 0x01, 0x00] }           // 64 bytes again, 15 times
        block += [38 << 2 | 2, 0x01, 0x00]                       // and 39 more
        var many = Data()
        for _ in 0..<50 { many += Data([0, UInt8(block.count & 0xFF), UInt8(block.count >> 8 & 0xFF), 0]) + Data(block) }
        #expect(IWorkText.unpacked(many)?.count == 50_000)
        #expect(IWorkText.unpacked(many, most: 4_500)?.count == 5_000)
        // A block that claims to unpack to gigabytes is refused before any room is made for it.
        other = []
        #expect(!Snappy.unpack([0xFF, 0xFF, 0xFF, 0xFF, 0x0F, 0x00, 0x41], appendingTo: &other))
        #expect(other.isEmpty && other.capacity < Snappy.mostUnpacked)
    }

    /// Keynote's own format: the text of slides and notes, and what a table's cells say; a theme's
    /// placeholder slides are left out.
    @Test func aKeynoteFilesTextIsReadFromItsArchives() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Fair.key")
        try data(Made.key).write(to: file)
        let lines = try #require(IWorkText.text(of: file)).components(separatedBy: "\n")
        #expect(lines == ["Village bake sale", "Scones sold out by noon", "Ten new tables set up", "Bring spare aprons and string", "Muffins on the left",
                          "Flour sits in a tall tin", "Cooling racks"])
        #expect(DocumentText.text(of: file)?.contains("Muffins on the left") == true)
        // The same document kept as a folder, as Keynote also saves it.
        let package = folder.appendingPathComponent("Stall.key", isDirectory: true)
        let zip = try #require(ZipFile(data: try data(Made.key)))
        for entry in zip.entries where entry.name.hasPrefix("Index/") {
            let target = package.appendingPathComponent(entry.name)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try #require(zip.contents(of: entry)).write(to: target)
        }
        #expect(IWorkText.text(of: package)?.contains("Ten new tables set up") == true)
        // A file called .key that is something else (somebody's private key) is no Keynote file.
        let other = folder.appendingPathComponent("home.key")
        try Data([0x30, 0x82, 0x04, 0xBD, 0x02, 0x01, 0x00]).write(to: other)
        #expect(IWorkText.text(of: other) == nil)
        #expect(IWorkText.tidy("x\u{FFFC}y\u{2029}z\u{4}") == "x y\nz")
    }

    @Test func powerPointExcelAndWordFilesGiveTheirText() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        func text(_ name: String, _ made: String) throws -> String? {
            let file = folder.appendingPathComponent(name)
            try data(made).write(to: file)
            return OfficeText.text(of: file)
        }
        // Slides in their order (1, 2, 10), a paragraph a line, the runs of a paragraph joined; then the notes.
        #expect(try text("Fair stalls.pptx", Made.pptx) == "School fair\nCakes on trays\nStall two: jam & honey\nStall ten: napkins\nRemind parents to stay")
        // The sheets' names, the texts cells share, the texts written into cells; numbers are not text.
        #expect(try text("Chess ladder.xlsx", Made.xlsx) == "Moves & clocks\nStandings\nPlayer\nOpening moves\nBoard\nRound played")
        #expect(try text("Rye loaf.docx", Made.docx) == "Knead the dough for ten minutes\nthen let it rise overnight.")
        #expect(try text("Bundle.zip", Made.plain) == nil)
        #expect(DocumentText.text(of: folder.appendingPathComponent("Fair stalls.pptx"))?.contains("Stall ten: napkins") == true)
        #expect(OfficeText.unescaped("x &lt;y&gt; &amp;amp; &quot;z&quot;") == "x <y> &amp; \"z\"")
    }

    /// A compound file made here by hand: 512-byte sectors, their table in sector 0, the directory next,
    /// the streams shorter than 4,096 bytes in 64-byte pieces of one stream, the longer ones in sectors.
    private func compoundFile(_ streams: [(name: String, data: Data)]) -> Data {
        let end: UInt32 = 0xFFFF_FFFE, free: UInt32 = 0xFFFF_FFFF
        func bytes(_ numbers: [UInt32], padTo count: Int) -> Data {
            var data = Data()
            for number in numbers + [UInt32](repeating: free, count: count - numbers.count) { withUnsafeBytes(of: number.littleEndian) { data.append(contentsOf: $0) } }
            return data
        }
        func padded(_ data: Data, to size: Int) -> Data { data + Data(count: (size - data.count % size) % size) }
        var mini = Data()
        var miniTable: [UInt32] = []
        var starts: [String: Int] = [:]
        for stream in streams where stream.data.count < 4096 {
            let first = mini.count / 64
            let pieces = max(1, (stream.data.count + 63) / 64)
            starts[stream.name] = first
            mini.append(padded(stream.data, to: 64))
            if stream.data.isEmpty { mini.append(Data(count: 64)) }
            for piece in 0..<pieces { miniTable.append(piece < pieces - 1 ? UInt32(first + piece + 1) : end) }
        }
        var table: [UInt32] = [0xFFFF_FFFD]
        var sectors: [Data] = [Data()]
        func add(_ data: Data) -> Int {
            let whole = padded(data, to: 512)
            let first = sectors.count
            let count = max(1, whole.count / 512)
            for index in 0..<count {
                table.append(index < count - 1 ? UInt32(first + index + 1) : end)
                sectors.append(whole.isEmpty ? Data(count: 512) : whole.subdata(in: (index * 512)..<((index + 1) * 512)))
            }
            return first
        }
        let directoryStart = add(Data(count: (1 + streams.count) * 128))
        let miniTableStart = add(bytes(miniTable, padTo: 128))
        let miniStart = add(mini)
        for stream in streams where stream.data.count >= 4096 { starts[stream.name] = add(stream.data) }
        func entry(_ name: String, kind: UInt8, start: Int, size: Int) -> Data {
            var made = Data(count: 128)
            let units = Array(name.utf16) + [0]
            for (index, unit) in units.enumerated() {
                made[index * 2] = UInt8(unit & 0xFF)
                made[index * 2 + 1] = UInt8(unit >> 8)
            }
            made[64] = UInt8(units.count * 2)
            made[66] = kind
            for (offset, value) in [(116, start), (120, size)] {
                for byte in 0..<4 { made[offset + byte] = UInt8((value >> (8 * byte)) & 0xFF) }
            }
            return made
        }
        var directory = entry("Root Entry", kind: 5, start: miniStart, size: mini.count)
        for stream in streams { directory.append(entry(stream.name, kind: 2, start: starts[stream.name] ?? 0, size: stream.data.count)) }
        let directoryPieces = padded(directory, to: 512)
        for index in 0..<(directoryPieces.count / 512) { sectors[directoryStart + index] = directoryPieces.subdata(in: (index * 512)..<((index + 1) * 512)) }
        sectors[0] = bytes(table, padTo: 128)
        var header = Data(count: 512)
        header.replaceSubrange(0..<8, with: [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
        func put(_ value: UInt32, at offset: Int) { for byte in 0..<4 { header[offset + byte] = UInt8((value >> (8 * UInt32(byte))) & 0xFF) } }
        header[30] = 9
        header[32] = 6
        put(1, at: 44)
        put(UInt32(directoryStart), at: 48)
        put(4096, at: 56)
        put(UInt32(miniTableStart), at: 60)
        put(1, at: 64)
        put(end, at: 68)
        put(0, at: 76)
        for index in 1..<109 { put(free, at: 76 + 4 * index) }
        return header + sectors.reduce(Data(), +)
    }

    /// A message Outlook saved: who, what about, what is attached, and what it says.
    @Test func anOutlookMessageGivesItsSubjectPeopleAndText() throws {
        func unicode(_ text: String) -> Data { text.data(using: .utf16LittleEndian) ?? Data() }
        let long = (1...140).map { "Leg \($0) of the hiking group's route, walked in October." }.joined(separator: " ")
        let message = compoundFile([
            ("__substg1.0_0037001F", unicode("Hiking trip in October")),
            ("__substg1.0_0C1A001F", unicode("Ramblers Secretary")),
            ("__substg1.0_0E04001F", unicode("Members; Hill walkers")),
            ("__substg1.0_3707001F", unicode("route-map.pdf")),
            ("__substg1.0_1000001F", unicode(long)),
            ("__substg1.0_0FFF0102", Data([1, 2, 3])),
            ("__properties_version1.0", Data(count: 32)),
        ])
        #expect(message.count % 512 == 0)
        let file = try #require(CompoundFile(data: message))
        #expect(file.entries.count == 7)
        let subject = try #require(file.entries.first { $0.name == "__substg1.0_0037001F" })
        #expect(file.contents(of: subject) == unicode("Hiking trip in October"))
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Hiking trip.msg")
        try message.write(to: url)
        let lines = try #require(DocumentText.text(of: url)).components(separatedBy: "\n")
        #expect(lines == ["Subject: Hiking trip in October", "From: Ramblers Secretary", "To: Members; Hill walkers", "Attached: route-map.pdf", long])
        // A message with a web page and no plain text gives the page's words; a file that is no compound
        // file gives nothing.
        let page = compoundFile([("__substg1.0_0037001F", unicode("Hi all")), ("__substg1.0_10130102", Data("<html><body><p>The map is <b>enclosed</b> below</p></body></html>".utf8))])
        try page.write(to: url)
        #expect(DocumentText.text(of: url)?.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") == "Subject: Hi all The map is enclosed below")
        try Data("plain words only".utf8).write(to: url)
        #expect(DocumentText.text(of: url) == nil)
    }

    @Test func aDrawingGivesTheWordsWrittenInIt() {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg"><title>Kite</title><style>text { fill: blue }</style>
        <script>var unseen = "out of sight"</script><!-- an aside -->
        <rect width="10" height="10"/><text x="1" y="2">Tail &amp; <tspan>string</tspan></text><desc>Bridle and spars</desc></svg>
        """
        #expect(DocumentText.words(inDrawing: svg) == "Kite Tail & string Bridle and spars")
    }

    /// A picture with writing in it, drawn here and read by Vision on this Mac.
    @Test func thePictureReaderReadsTheWordsInAPicture() throws {
        let width = 1400, height = 300
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 80, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Chess club 2031 at noon", attributes: [.font: font]))
        context.textPosition = CGPoint(x: 40, y: 110)
        CTLineDraw(line, context)
        let image = try #require(context.makeImage())
        let read = ImageText.text(in: image, describing: false).lowercased()
        #expect(read.contains("chess club") && read.contains("2031") && read.contains("at noon"))
        // The same picture as a file is read as a picture; a tiny one is not read at all.
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Poster.png")
        let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        #expect(DocumentText.text(of: file)?.lowercased().contains("chess") == true)
        let small = try #require(image.cropping(to: CGRect(x: 0, y: 0, width: 20, height: 20)))
        #expect(ImageText.text(in: small, describing: true) == "")
    }

    @Test func eachKindOfFileHasItsReaderAndItsShare() throws {
        func kind(_ name: String) -> DocumentText.Kind? { DocumentText.kind(of: URL(fileURLWithPath: "/fixtures/" + name)) }
        #expect(kind("puddles.TXT") == .plain && kind("sprinkler.py") == .plain)
        #expect(kind("tides.csv") == .data && kind("sightings.jsonl") == .data)
        #expect(kind("poem.docx") == .rich && kind("songs.doc") == .rich)
        #expect(kind("bake sale.key") == .iWork && kind("scores.numbers") == .iWork)
        #expect(kind("bake sale.pptx") == .office && kind("scores.xlsx") == .office)
        #expect(kind("robin.PNG") == .picture && kind("puppy.heic") == .picture)
        #expect(kind("kite.svg") == .drawing && kind("knots.pdf") == .pdf && kind("club.htm") == .webPage)
        #expect(kind("hymns.ppt") == .preview && kind("picnic.msg") == .message)
        #expect(kind("parade.mov") == .media && kind("lullaby.m4a") == .media)
        #expect(kind("photos.zip") == nil && kind("withoutending") == nil)
        // A file of rows gives its beginning; writing gives as much as there is.
        func most(_ name: String) -> Int {
            let url = URL(fileURLWithPath: "/fixtures/" + name)
            return DocumentText.kind(of: url).map { DocumentText.mostPassages(for: $0, url: url) } ?? 0
        }
        #expect(most("tides.csv") == 3 && most("scores.xlsx") == 12 && most("scores.numbers") == 12 && most("bake sale.pptx") == 60 && most("jottings.md") == 60)
        #expect(most("parade.mov") == 200)
        // The kind stands after the name in front of a file's passages, where it says something.
        let root = URL(fileURLWithPath: "/fixtures/Club", isDirectory: true)
        #expect(SemanticIndex.header(for: URL(fileURLWithPath: "/fixtures/Club/slides/Spring_fair.key"), under: [root], namingKind: true)
            == "Club / slides / Spring fair (Keynote presentation, slides)")
        #expect(SemanticIndex.header(for: URL(fileURLWithPath: "/fixtures/Club/snap.png"), under: [root], namingKind: true) == "Club / snap (picture, image)")
        #expect(SemanticIndex.header(for: URL(fileURLWithPath: "/fixtures/Club/jottings.md"), under: [root], namingKind: true) == "Club / jottings")
        // The documents of a folder take in these kinds, films too (since 2026-11-27: what is said in them),
        // and a document kept as a folder.
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["apples.csv", "bees.png", "cows.mov", "ducks.pptx", ".geese.png"] { try Data("o".utf8).write(to: folder.appendingPathComponent(name)) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("eggs.key/Index"), withIntermediateDirectories: true)
        try Data("o".utf8).write(to: folder.appendingPathComponent("eggs.key/Index/yolk.txt"))
        #expect(DocumentText.documents(under: [folder]).map(\.lastPathComponent) == ["apples.csv", "bees.png", "cows.mov", "ducks.pptx", "eggs.key"])
        #expect(!DocumentText.isElsewhere(folder.appendingPathComponent("apples.csv")))
    }

    /// The made-up files, as base64 (a zip; a Keynote-like archive of .iwa files; PowerPoint, Excel and
    /// Word-like archives) and a Snappy block with every kind of piece. They were written by a short
    /// Python script that packs Protocol Buffers messages, Snappy literals and zip entries by hand, so
    /// they check the readers against the formats as described (the readers were also tried on files
    /// saved by Keynote, PowerPoint and Excel).
    private enum Made {
        static let plain = "UEsDBBQAAAAAAAAAIQBF+1dMEwAAABMAAAAKAAAAc293aW5nLnR4dHNvdyBpbiBlYXJseSBzcHJpbmdQSwMEFAAAAAgAAAAhAKraDScUAAAACAIAAA4AAABzaGVkL3Jha2VzLnR4dCtKzE5VSMxLUcjIT1UoGuWMVA4AUEsDBBQAAAAIAAAAIQAAAAAAAgAAAAAAAAAJAAAAYmxhbmsudHh0AwBQSwECFAMUAAAAAAAAACEARftXTBMAAAATAAAACgAAAAAAAAAAAAAAgAEAAAAAc293aW5nLnR4dFBLAQIUAxQAAAAIAAAAIQCq2g0nFAAAAAgCAAAOAAAAAAAAAAAAAACAATsAAABzaGVkL3Jha2VzLnR4dFBLAQIUAxQAAAAIAAAAIQAAAAAAAgAAAAAAAAAJAAAAAAAAAAAAAACAAXsAAABibGFuay50eHRQSwUGAAAAAAMAAwCrAAAApAAAAAAA"
        static let key = "UEsDBBQAAAAAAAAAIQCXJSOBowAAAKMAAAAPAAAASW5kZXgvU2xpZGUuaXdhAJ8AAJoB7BkIZRIJCAUSAwEABRgCEgoI0Q8SAwEABRgXCAcIABoRVmlsbGFnZSBiYWtlIHNhbGVQAQ4IZhIKCNEPEuwDAQAFGFgIABozU2NvbmVzIHNvbGQgb3V0IGJ5IG5vb27igKlUZW4gbmV3IHRhYmxlcyBzZXQgdXAg77+EvBodQnJpbmcgc3BhcmUgYXByb25zIGFuZCBzdHJpbmdQAVBLAwQUAAAACAAAACEAVgERyjEAAAAvAAAAEQAAAEluZGV4L1NsaWRlLTIuaXdhY9BmYNBcwM9xklGIi+MqvxAzIwOrhCQHg5Swb2laWmZesUJ+nkJJRqpCTmpaSQAjAFBLAwQUAAAAAAAAACEAdDxaOy4AAAAuAAAAFwAAAEluZGV4L1RlbXBsYXRlU2xpZGUuaXdhACoAACicDwitAhIKCNEPEgMBAAUYGAgAGhJQbGFjZWhvbGRlciBoZWFkZXJQAVBLAwQUAAAAAAAAACEAlOCgMVAAAABQAAAAGQAAAEluZGV4L1RhYmxlcy9EYXRhTGlzdC5pd2EATAAASewPCJEDEgoI9S4SAwEABRg5CAEQAxoeCAEQARoYRmxvdXIgc2l0cyBpbiBhIHRhbGwgdGluGhMIAhABGg0wQ29vbGluZyByYWNrc1BLAwQUAAAACAAAACEAVXkzSQoAAAAIAAAAGQAAAE1ldGFkYXRhL1Byb3BlcnRpZXMucGxpc3SzKcjJLC7RtwMAUEsDBBQAAAAAAAAAIQBlTTolAwAAAAMAAAALAAAAcHJldmlldy5qcGf/2P9QSwECFAMUAAAAAAAAACEAlyUjgaMAAACjAAAADwAAAAAAAAAAAAAAgAEAAAAASW5kZXgvU2xpZGUuaXdhUEsBAhQDFAAAAAgAAAAhAFYBEcoxAAAALwAAABEAAAAAAAAAAAAAAIAB0AAAAEluZGV4L1NsaWRlLTIuaXdhUEsBAhQDFAAAAAAAAAAhAHQ8WjsuAAAALgAAABcAAAAAAAAAAAAAAIABMAEAAEluZGV4L1RlbXBsYXRlU2xpZGUuaXdhUEsBAhQDFAAAAAAAAAAhAJTgoDFQAAAAUAAAABkAAAAAAAAAAAAAAIABkwEAAEluZGV4L1RhYmxlcy9EYXRhTGlzdC5pd2FQSwECFAMUAAAACAAAACEAVXkzSQoAAAAIAAAAGQAAAAAAAAAAAAAAgAEaAgAATWV0YWRhdGEvUHJvcGVydGllcy5wbGlzdFBLAQIUAxQAAAAAAAAAIQBlTTolAwAAAAMAAAALAAAAAAAAAAAAAACAAVsCAABwcmV2aWV3LmpwZ1BLBQYAAAAABgAGAIgBAACHAgAAAAA="
        static let pptx = "UEsDBBQAAAAIAAAAIQDHHBc8CgAAAAgAAAATAAAAW0NvbnRlbnRfVHlwZXNdLnhtbLMJqSxILda3AwBQSwMEFAAAAAgAAAAhACs64qA6AAAASgAAABUAAABwcHQvc2xpZGVzL3NsaWRlMi54bWyzKbAqzkmxs0m0KgARRSCixC64JDEnR6GkPN9KISsxV0EtMbfAWiEjPy+10kYfJA8ii8AkUJc+xAgAUEsDBBQAAAAIAAAAIQAvqrKkMgAAAEIAAAAWAAAAcHB0L3NsaWRlcy9zbGlkZTEwLnhtbLMpsCrOSbGzSbQqABFFIKLELrgkMSdHoSQ1z0ohL7EgOzOv2EYfJA4ii8AkULU+RCsAUEsDBBQAAAAIAAAAIQDH1neqWQAAAJUAAAAVAAAAcHB0L3NsaWRlcy9zbGlkZTEueG1ssymwKs5JsbNJtCoAEUUgokShIjfHqrggMTnVVqmgKLU4tagsVckuODkjPz9HwUYfqMIORBYhdNilJWYWocjoQ01EMtbOOTE7tVghP0+hpCixshiLcn2IawBQSwMEFAAAAAgAAAAhAILZHNUSAAAAEAAAACAAAABwcHQvc2xpZGVzL19yZWxzL3NsaWRlMS54bWwucmVsc7MJSs1JLMnMzyvOyCwo1rcDAFBLAwQUAAAACAAAACEArml/uDgAAABKAAAAHwAAAHBwdC9ub3Rlc1NsaWRlcy9ub3Rlc1NsaWRlMS54bWyzKbDKyy9JLbazSbQqABFFIKLELig1NzMvRaEgsSg1r6RYoSRfobgksdJGHyQHIovAJFCHPswAAFBLAQIUAxQAAAAIAAAAIQDHHBc8CgAAAAgAAAATAAAAAAAAAAAAAACAAQAAAABbQ29udGVudF9UeXBlc10ueG1sUEsBAhQDFAAAAAgAAAAhACs64qA6AAAASgAAABUAAAAAAAAAAAAAAIABOwAAAHBwdC9zbGlkZXMvc2xpZGUyLnhtbFBLAQIUAxQAAAAIAAAAIQAvqrKkMgAAAEIAAAAWAAAAAAAAAAAAAACAAagAAABwcHQvc2xpZGVzL3NsaWRlMTAueG1sUEsBAhQDFAAAAAgAAAAhAMfWd6pZAAAAlQAAABUAAAAAAAAAAAAAAIABDgEAAHBwdC9zbGlkZXMvc2xpZGUxLnhtbFBLAQIUAxQAAAAIAAAAIQCC2RzVEgAAABAAAAAgAAAAAAAAAAAAAACAAZoBAABwcHQvc2xpZGVzL19yZWxzL3NsaWRlMS54bWwucmVsc1BLAQIUAxQAAAAIAAAAIQCuaX+4OAAAAEoAAAAfAAAAAAAAAAAAAACAAeoBAABwcHQvbm90ZXNTbGlkZXMvbm90ZXNTbGlkZTEueG1sUEsFBgAAAAAGAAYApgEAAF8CAAAAAA=="
        static let xlsx = "UEsDBBQAAAAIAAAAIQDU18czXAAAAJEAAAAPAAAAeGwvd29ya2Jvb2sueG1ssynPL8pOys/PtrMpzkhNLSmG0gp5ibmptkq++WWpxQpqibkF1grJOfnJ2cVKCmB5zxRbJUMlhSKrTCCjyDPFUEkfVWdwSWJeSmZeOrIGIyQNRiAN+jA79eHOAABQSwMEFAAAAAgAAAAhAC42xOA4AAAAUwAAABQAAAB4bC9zaGFyZWRTdHJpbmdzLnhtbLMpLi6xsynOtLMpsQvISaxMLbLRBwrog0RAuAgk4V+QmpeZl64AkSqCiubml6UWw4XAOvRBpgEAUEsDBBQAAAAIAAAAIQCCdBGzYwAAAKQAAAAYAAAAeGwvd29ya3NoZWV0cy9zaGVldDEueG1ssynPL8ouzkhNLbGzAVMuiSWJdjZF+eV2NskKJbZKmXk5mXmpwSVFSnY2mcV2NiV2TvmJRSk2+kAN+iAB/WScKoPyS/NSFApyEitT0TXY2ZTZGZrb6JdB+PpgC/WRXKCPcBgAUEsBAhQDFAAAAAgAAAAhANTXxzNcAAAAkQAAAA8AAAAAAAAAAAAAAIABAAAAAHhsL3dvcmtib29rLnhtbFBLAQIUAxQAAAAIAAAAIQAuNsTgOAAAAFMAAAAUAAAAAAAAAAAAAACAAYkAAAB4bC9zaGFyZWRTdHJpbmdzLnhtbFBLAQIUAxQAAAAIAAAAIQCCdBGzYwAAAKQAAAAYAAAAAAAAAAAAAACAAfMAAAB4bC93b3Jrc2hlZXRzL3NoZWV0MS54bWxQSwUGAAAAAAMAAwDFAAAAjAEAAAAA"
        static let docx = "UEsDBBQAAAAIAAAAIQDSy4oNewAAANEAAAARAAAAd29yZC9kb2N1bWVudC54bWxtj00OwiAQha8y6QFkT5ALeIpani1JGcgwtHp7xUSjxs33NvN+xu025KklsHq323MOt66lQzrUnxhjIF1AIbd5oUsWUjClyE1RnelHnfJk+fHTNa22lnHCcSiCCtkw+Ecc0wqlqPSV8K6VWEF5g3CcFz38qTGvvebjiTtQSwECFAMUAAAACAAAACEA0suKDXsAAADRAAAAEQAAAAAAAAAAAAAAgAEAAAAAd29yZC9kb2N1bWVudC54bWxQSwUGAAAAAAEAAQA/AAAAqgAAAAAA"
        static let snappy: [UInt8] = [102, 36, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 1, 10, 240, 69, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88, 89, 90, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88, 89, 90, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 38, 84, 0, 0, 122, 13, 1]
        static let snappyGives = "01234567890123ABCDEFGHIJKLMNOPQRSTUVWXYZABCDEFGHIJKLMNOPQRSTUVWXYZABCDEFGHIJKLMNOPQR0123456789zzzzzzzz"
    }
}
