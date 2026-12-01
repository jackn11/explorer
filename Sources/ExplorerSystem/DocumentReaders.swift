import AppKit
import Compression
import Foundation
import ImageIO
import PDFKit
import QuickLookThumbnailing
import Vision

// Readers for the kinds of document the search by meaning takes in beyond plain text. Everything here is
// Explorer's own code on Apple's frameworks: zip archives are read here (Keynote, Pages, Numbers, PowerPoint,
// Excel and Word files are zip archives), Apple's Compression unpacks them, Vision reads the words in
// pictures, and nothing is sent anywhere. Each reader gives nil for a file that is not what its name says (a
// ".key" that is somebody's private key is no Keynote file), and none of them runs anything a file holds.

// MARK: Zip archives

/// The files inside a zip archive. Read-only; archives over 4 GB (Zip64) and encrypted ones are not read.
struct ZipFile {
    struct Entry {
        var name: String
        /// 0: kept as it is; 8: deflated.
        var method: Int
        var packedSize: Int
        var size: Int
        /// Where the entry's own header starts.
        var offset: Int
    }

    let data: Data
    let entries: [Entry]

    init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        self.init(data: data)
    }

    init?(data given: Data) {
        // Offsets below count from 0.
        let data = given.startIndex == 0 ? given : Data(given)
        let count = data.count
        guard count >= 22 else { return nil }
        func u16(_ at: Int) -> Int { Int(data[at]) | Int(data[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        // The directory's own record is at the very end, before at most 65,535 bytes of comment.
        var end = count - 22
        let lowest = max(0, count - 22 - 65_535)
        while end >= lowest, !(data[end] == 0x50 && data[end + 1] == 0x4B && data[end + 2] == 0x05 && data[end + 3] == 0x06) { end -= 1 }
        guard end >= lowest else { return nil }
        let directorySize = u32(end + 12)
        var at = u32(end + 16)
        guard at + directorySize <= count else { return nil }
        var entries: [Entry] = []
        while at + 46 <= count, u32(at) == 0x0201_4B50, entries.count < 50_000 {
            let nameLength = u16(at + 28)
            guard at + 46 + nameLength <= count else { break }
            let name = String(decoding: data[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self)
            entries.append(Entry(name: name, method: u16(at + 10), packedSize: u32(at + 20), size: u32(at + 24), offset: u32(at + 42)))
            at += 46 + nameLength + u16(at + 30) + u16(at + 32)
        }
        guard !entries.isEmpty else { return nil }
        self.data = data
        self.entries = entries
    }

    /// One file of the archive, unpacked. Nil when it is larger than `most`, packed in a way that is not
    /// read here, or damaged.
    func contents(of entry: Entry, most: Int = 64_000_000) -> Data? {
        let count = data.count
        let at = entry.offset
        guard entry.size <= most, at + 30 <= count, data[at] == 0x50, data[at + 1] == 0x4B, data[at + 2] == 0x03, data[at + 3] == 0x04 else { return nil }
        let start = at + 30 + (Int(data[at + 26]) | Int(data[at + 27]) << 8) + (Int(data[at + 28]) | Int(data[at + 29]) << 8)
        guard start + entry.packedSize <= count else { return nil }
        if entry.method == 0 { return Data(data[start..<(start + entry.packedSize)]) }
        guard entry.method == 8 else { return nil }
        guard entry.size > 0 else { return Data() }
        var output = Data(count: entry.size)
        let written = output.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (packed: UnsafeRawBufferPointer) -> Int in
                guard let destination = out.bindMemory(to: UInt8.self).baseAddress, let source = packed.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                // Apple's "zlib" here is the bare deflate stream, which is what a zip entry holds.
                return compression_decode_buffer(destination, entry.size, source + start, entry.packedSize, nil, COMPRESSION_ZLIB)
            }
        }
        return written == entry.size ? output : nil
    }

    func contents(named name: String, most: Int = 64_000_000) -> Data? {
        entries.first { $0.name == name }.flatMap { contents(of: $0, most: most) }
    }
}

// MARK: Keynote, Pages and Numbers

/// The text of a Keynote, Pages or Numbers document (the format the three share since 2013): a zip archive,
/// or a folder, of "Index/….iwa" files, each a run of Snappy-packed chunks that unpack to a row of
/// Protocol Buffers messages. The text of slides, pages, notes and text boxes is in the messages of the
/// kind 2001 (a text storage: its field 3), and what the cells of tables say in those of the kind 6005 (a
/// table's list of values: field 3 of each of its entries).
enum IWorkText {
    static func text(of url: URL) -> String? {
        var files: [(name: String, data: Data)] = []
        // No more than this much is taken out of one document (a file made to unpack without end).
        var room = 256_000_000
        func take(_ zip: ZipFile) {
            for entry in zip.entries where entry.name.hasSuffix(".iwa") && entry.size <= room {
                if let data = zip.contents(of: entry) {
                    files.append((entry.name, data))
                    room -= data.count
                }
            }
        }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { return nil }
        if isFolder.boolValue {
            if let zip = ZipFile(url: url.appendingPathComponent("Index.zip")) {
                take(zip)
            } else if let walker = FileManager.default.enumerator(at: url.appendingPathComponent("Index", isDirectory: true), includingPropertiesForKeys: nil) {
                for case let file as URL in walker where file.pathExtension == "iwa" {
                    if let data = try? Data(contentsOf: file, options: .mappedIfSafe) { files.append((file.lastPathComponent, data)) }
                }
            }
        } else if let zip = ZipFile(url: url) {
            // The first versions kept the index as a zip inside the zip.
            if let inner = zip.contents(named: "Index.zip").flatMap({ ZipFile(data: $0) }) { take(inner) } else { take(zip) }
        }
        guard !files.isEmpty else { return nil }
        var said: [String] = []
        var seen = Set<String>()
        // By name without the ending, so that "Slide" comes before "Slide-2". (The order of a document's
        // slides is kept elsewhere in it and is not followed: for finding a document it does not matter.)
        func stem(_ name: String) -> String { String(name.dropLast(4)) }
        for file in files.sorted(by: { stem($0.name).localizedStandardCompare(stem($1.name)) == .orderedAscending }) {
            // A theme's own slides hold only "Presentation Title" and the like.
            if file.name.contains("TemplateSlide") || file.name.contains("MasterSlide") { continue }
            guard let stream = unpacked(file.data) else { continue }
            for text in texts(inStream: stream) {
                let clean = tidy(text)
                if !clean.isEmpty, seen.insert(clean).inserted { said.append(clean) }
            }
        }
        return said.joined(separator: "\n")
    }

    /// A text as it is kept, made plain: the marks that stand for a picture or a note in the text and the
    /// control characters become spaces, the paragraph and line marks become line ends.
    static func tidy(_ text: String) -> String {
        var view = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x2028, 0x2029, 0x0A, 0x0B, 0x0D: view.append("\n")
            case 0xFFFC, 0..<0x20: view.append(" ")
            default: view.append(scalar)
            }
        }
        return String(view).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// An .iwa file unpacked: chunks, each a zero byte, three bytes of length and one Snappy block (without
    /// the stream header and the checksums that Snappy's usual framing has).
    /// The most one .iwa file is unpacked to: each block may claim no more than 16 MB, but a file of many
    /// small blocks that each repeat a byte could otherwise unpack to gigabytes (found in review,
    /// 2026-11-27). What is unpacked up to this is read.
    static let mostUnpacked = 128_000_000

    static func unpacked(_ file: Data, most: Int = mostUnpacked) -> [UInt8]? {
        let bytes = [UInt8](file)
        var output: [UInt8] = []
        var index = 0
        while index + 4 <= bytes.count, output.count < most {
            guard bytes[index] == 0 else { return nil }
            let length = Int(bytes[index + 1]) | Int(bytes[index + 2]) << 8 | Int(bytes[index + 3]) << 16
            index += 4
            guard index + length <= bytes.count, Snappy.unpack(bytes[index..<(index + length)], appendingTo: &output) else { return nil }
            index += length
        }
        return output.isEmpty ? nil : output
    }

    /// The texts in an unpacked .iwa file: a row of archives, each the length of its description, the
    /// description (which says the kind and the length of every message that follows) and the messages.
    static func texts(inStream stream: [UInt8]) -> [String] {
        var found: [String] = []
        var index = 0
        func string(_ bytes: ArraySlice<UInt8>) { if let text = String(bytes: bytes, encoding: .utf8) { found.append(text) } }
        while index < stream.count {
            var length = 0
            var shift = 0
            while true {
                guard index < stream.count, shift <= 28 else { return found }
                let byte = stream[index]
                index += 1
                length |= Int(byte & 0x7F) << shift
                if byte & 0x80 == 0 { break }
                shift += 7
            }
            guard index + length <= stream.count else { return found }
            var messages: [(kind: Int, length: Int)] = []
            let whole = ProtocolBuffer.fields(of: stream[index..<(index + length)]) { field, value in
                guard field == 2, case .bytes(let description) = value else { return }
                var kind = 0
                var size = 0
                ProtocolBuffer.fields(of: description) { field, value in
                    guard case .number(let number) = value, number <= UInt64(Int32.max) else { return }
                    if field == 1 { kind = Int(number) } else if field == 3 { size = Int(number) }
                }
                messages.append((kind, size))
            }
            guard whole else { return found }
            index += length
            for message in messages {
                guard index + message.length <= stream.count else { return found }
                let payload = stream[index..<(index + message.length)]
                index += message.length
                switch message.kind {
                case 2001, 2005:
                    ProtocolBuffer.fields(of: payload) { field, value in
                        if field == 3, case .bytes(let text) = value { string(text) }
                    }
                case 6005:
                    ProtocolBuffer.fields(of: payload) { field, value in
                        guard field == 3, case .bytes(let entry) = value else { return }
                        ProtocolBuffer.fields(of: entry) { field, value in
                            if field == 3, case .bytes(let text) = value { string(text) }
                        }
                    }
                default:
                    break
                }
            }
        }
        return found
    }
}

/// Snappy, the packing Keynote, Pages and Numbers use inside their files: one block is the length it
/// unpacks to, then pieces that are either bytes to take as they are or a stretch of what was already
/// unpacked to repeat.
enum Snappy {
    /// The most one block may unpack to.
    static let mostUnpacked = 16_000_000

    /// Unpacks one block onto the end of `output`. False when the block is damaged.
    static func unpack(_ block: ArraySlice<UInt8>, appendingTo output: inout [UInt8]) -> Bool {
        var index = block.startIndex
        let end = block.endIndex
        var length = 0
        var shift = 0
        while true {
            guard index < end, shift <= 28 else { return false }
            let byte = block[index]
            index += 1
            length |= Int(byte & 0x7F) << shift
            if byte & 0x80 == 0 { break }
            shift += 7
        }
        // A block unpacks to 64 KB in an .iwa file; one that claims gigabytes is damaged, and room for it
        // must not be asked for.
        guard length <= Self.mostUnpacked else { return false }
        let base = output.count
        output.reserveCapacity(base + length)
        func littleEndian(_ count: Int) -> Int? {
            guard index + count <= end else { return nil }
            var value = 0
            for offset in 0..<count { value |= Int(block[index + offset]) << (8 * offset) }
            index += count
            return value
        }
        while index < end {
            let tag = block[index]
            index += 1
            var count = Int(tag >> 2)
            var distance = 0
            switch tag & 3 {
            case 0:
                if count >= 60 {
                    guard let longer = littleEndian(count - 59) else { return false }
                    count = longer
                }
                count += 1
                guard index + count <= end else { return false }
                output.append(contentsOf: block[index..<(index + count)])
                index += count
                continue
            case 1:
                guard let low = littleEndian(1) else { return false }
                count = Int((tag >> 2) & 7) + 4
                distance = Int(tag >> 5) << 8 | low
            case 2:
                guard let far = littleEndian(2) else { return false }
                count += 1
                distance = far
            default:
                guard let far = littleEndian(4) else { return false }
                count += 1
                distance = far
            }
            // A stretch may reach into itself (a run of one byte is "repeat the last byte"), so byte by byte.
            guard distance > 0, distance <= output.count - base else { return false }
            for _ in 0..<count { output.append(output[output.count - distance]) }
        }
        return output.count - base == length
    }
}

/// Protocol Buffers, read without knowing what a message is for: its fields by number.
enum ProtocolBuffer {
    enum Value {
        case number(UInt64)
        case bytes(ArraySlice<UInt8>)
    }

    /// Calls `body` with each field of a message that is a number or a run of bytes (a text, or a message
    /// inside it). False when the bytes are not a message.
    @discardableResult
    static func fields(of message: ArraySlice<UInt8>, _ body: (Int, Value) -> Void) -> Bool {
        var index = message.startIndex
        let end = message.endIndex
        func number() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while index < end, shift < 64 {
                let byte = message[index]
                index += 1
                value |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }
        while index < end {
            guard let key = number() else { return false }
            let field = Int(truncatingIfNeeded: key >> 3)
            switch key & 7 {
            case 0:
                guard let value = number() else { return false }
                body(field, .number(value))
            case 1:
                guard index + 8 <= end else { return false }
                index += 8
            case 2:
                guard let length = number(), length <= UInt64(end - index) else { return false }
                body(field, .bytes(message[index..<(index + Int(length))]))
                index += Int(length)
            case 5:
                guard index + 4 <= end else { return false }
                index += 4
            default:
                return false
            }
        }
        return true
    }
}

// MARK: PowerPoint, Excel and Word

/// The text of a PowerPoint, Excel or Word file of the kind in use since 2007: a zip archive of XML files.
enum OfficeText {
    static func text(of url: URL) -> String? {
        guard let zip = ZipFile(url: url) else { return nil }
        func numbered(_ prefix: String) -> [ZipFile.Entry] {
            zip.entries.filter { $0.name.hasPrefix(prefix) && $0.name.hasSuffix(".xml") && !$0.name.contains("/_rels/") }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        // A sheet of a million rows is tens of megabytes of XML: no more than this is read of one part, and
        // no more text than is ever read of one file is taken in all.
        var taken = 0
        func xml(_ entry: ZipFile.Entry) -> String {
            guard taken < DocumentText.mostCharacters else { return "" }
            return zip.contents(of: entry, most: 24_000_000).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        var parts: [String] = [] {
            didSet { taken += parts.last?.utf8.count ?? 0 }
        }
        if zip.entries.contains(where: { $0.name.hasPrefix("ppt/slides/") }) {
            // Slides in their order, then the presenter's notes.
            for entry in numbered("ppt/slides/slide") + numbered("ppt/notesSlides/notesSlide") {
                parts.append(text(inXML: xml(entry), text: "a:t", paragraph: "a:p"))
            }
        } else if zip.entries.contains(where: { $0.name.hasPrefix("xl/") }) {
            // The names of the sheets, the texts the cells share, then texts written into cells directly.
            if let workbook = zip.contents(named: "xl/workbook.xml").map({ String(decoding: $0, as: UTF8.self) }),
               let names = try? NSRegularExpression(pattern: "<sheet\\b[^>]*\\bname=\"([^\"]*)\"") {
                let whole = workbook as NSString
                parts.append(names.matches(in: workbook, range: NSRange(location: 0, length: whole.length))
                    .map { unescaped(whole.substring(with: $0.range(at: 1))) }.joined(separator: "\n"))
            }
            if let shared = zip.entries.first(where: { $0.name == "xl/sharedStrings.xml" }) { parts.append(text(inXML: xml(shared), text: "t", paragraph: "si")) }
            // A cell is a line of its own: the texts of a row's cells would otherwise run into one another.
            for entry in numbered("xl/worksheets/sheet") { parts.append(text(inXML: xml(entry), text: "t", paragraph: "c")) }
        } else if let document = zip.entries.first(where: { $0.name == "word/document.xml" }) {
            parts.append(text(inXML: xml(document), text: "w:t", paragraph: "w:p"))
        } else {
            return nil
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// What the elements named `text` hold, with a line end where an element named `paragraph` closes.
    static func text(inXML xml: String, text: String, paragraph: String) -> String {
        guard let pattern = try? NSRegularExpression(pattern: "<\(text)(?:\\s[^>]*)?>([^<]*)</\(text)>|</\(paragraph)>") else { return "" }
        let whole = xml as NSString
        var said = ""
        pattern.enumerateMatches(in: xml, range: NSRange(location: 0, length: whole.length)) { match, _, stop in
            guard let match else { return }
            if match.range(at: 1).location == NSNotFound {
                if !said.hasSuffix("\n") && !said.isEmpty { said += "\n" }
            } else {
                said += unescaped(whole.substring(with: match.range(at: 1)))
            }
            if said.utf8.count > DocumentText.mostCharacters { stop.pointee = true }
        }
        return said.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// XML's character names put back as characters.
    static func unescaped(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var made = text
        for (name, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&#10;", "\n"), ("&#13;", "\n"), ("&#9;", " "), ("&amp;", "&")] {
            made = made.replacingOccurrences(of: name, with: character)
        }
        return made
    }
}

// MARK: Outlook messages

/// The text of a message Outlook saved (.msg): who it is from and to, its subject, the names of what is
/// attached, and what it says. Such a file is a "compound file" (a small file system in a file: sectors,
/// a table saying which sector follows which, and a directory of streams); a message keeps each of its
/// properties in a stream named for the property's number and kind.
enum OutlookMessageText {
    static func text(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), let file = CompoundFile(data: data) else { return nil }
        // The properties read, by number: subject, sender, shown "to" and "cc", an attachment's file name.
        var said: [String: [String]] = [:]
        var body: String?
        var page: String?
        for entry in file.entries where entry.name.hasPrefix("__substg1.0_") && entry.name.count == 20 {
            let property = String(entry.name.dropFirst(12).prefix(4))
            let kind = String(entry.name.suffix(4))
            guard ["0037", "0C1A", "0E04", "0E03", "3707", "1000", "1013"].contains(property), entry.size <= 4_000_000, let bytes = file.contents(of: entry) else { continue }
            let text: String
            switch kind {
            case "001F": text = String(decoding: bytes.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }, as: UTF16.self)
            case "001E", "0102": text = String(decoding: bytes, as: UTF8.self)
            default: continue
            }
            let clean = text.replacingOccurrences(of: "\0", with: "")
            switch property {
            case "1000": body = clean
            case "1013": page = clean
            default: if !clean.isEmpty, said[property]?.contains(clean) != true { said[property, default: []].append(clean) }
            }
        }
        var lines: [String] = []
        for (property, label) in [("0037", "Subject"), ("0C1A", "From"), ("0E04", "To"), ("0E03", "Cc"), ("3707", "Attached")] {
            if let values = said[property] { lines.append(label + ": " + values.joined(separator: ", ")) }
        }
        // What it says: the plain text when the message has one, else its web page without the tags.
        if let body, body.contains(where: { !$0.isWhitespace }) { lines.append(body) } else if let page { lines.append(DocumentText.plainText(fromHTML: page)) }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

/// A compound file (what Outlook's .msg and the Office files before 2007 are): its streams by name.
struct CompoundFile {
    struct Entry {
        var name: String
        var start: Int
        var size: Int
    }

    let entries: [Entry]
    private let data: Data
    private let sectorSize: Int
    private let table: [UInt32]
    private let miniTable: [UInt32]
    /// The stream that holds every stream shorter than 4,096 bytes, in pieces of 64 bytes.
    private let miniStream: Data
    private static let endOfChain: UInt32 = 0xFFFF_FFFE

    init?(data given: Data) {
        let data = given.startIndex == 0 ? given : Data(given)
        guard data.count >= 512, data.prefix(8).elementsEqual([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) else { return nil }
        func u16(_ at: Int) -> Int { Int(data[at]) | Int(data[at + 1]) << 8 }
        func u32(_ at: Int) -> UInt32 { UInt32(data[at]) | UInt32(data[at + 1]) << 8 | UInt32(data[at + 2]) << 16 | UInt32(data[at + 3]) << 24 }
        let sectorSize = 1 << u16(30)
        guard sectorSize == 512 || sectorSize == 4096 else { return nil }
        func sector(_ number: UInt32) -> Data? {
            let start = (Int(number) + 1) * sectorSize
            return start + sectorSize <= data.count ? data[start..<(start + sectorSize)] : nil
        }
        func numbers(_ piece: Data) -> [UInt32] {
            stride(from: piece.startIndex, to: piece.endIndex - 3, by: 4).map {
                UInt32(piece[$0]) | UInt32(piece[$0 + 1]) << 8 | UInt32(piece[$0 + 2]) << 16 | UInt32(piece[$0 + 3]) << 24
            }
        }
        // Which sectors hold the table: 109 named in the header, the rest in a chain of their own.
        var tableSectors = (0..<109).map { u32(76 + 4 * $0) }.filter { $0 < 0xFFFF_FFFC }
        var next = u32(68)
        var guardCount = 0
        while next < 0xFFFF_FFFC, guardCount < 10_000, let piece = sector(next) {
            let listed = numbers(piece)
            tableSectors.append(contentsOf: listed.dropLast().filter { $0 < 0xFFFF_FFFC })
            next = listed.last ?? Self.endOfChain
            guardCount += 1
        }
        var table: [UInt32] = []
        for number in tableSectors { if let piece = sector(number) { table.append(contentsOf: numbers(piece)) } }
        func chain(from first: UInt32, most: Int) -> Data {
            var made = Data()
            var number = first
            var steps = 0
            while number < 0xFFFF_FFFC, Int(number) < table.count, made.count < most, steps < 1_000_000, let piece = sector(number) {
                made.append(piece)
                number = table[Int(number)]
                steps += 1
            }
            return made
        }
        let directory = chain(from: u32(48), most: 16_000_000)
        var entries: [Entry] = []
        var root: Entry?
        for at in stride(from: 0, to: directory.count - 127, by: 128) {
            let base = directory.startIndex + at
            let nameBytes = Int(directory[base + 64]) | Int(directory[base + 65]) << 8
            let kind = directory[base + 66]
            guard nameBytes >= 2, nameBytes <= 64, kind == 1 || kind == 2 || kind == 5 else { continue }
            let units = stride(from: 0, to: nameBytes - 2, by: 2).map { UInt16(directory[base + $0]) | UInt16(directory[base + $0 + 1]) << 8 }
            func value(_ offset: Int) -> Int {
                Int(directory[base + offset]) | Int(directory[base + offset + 1]) << 8 | Int(directory[base + offset + 2]) << 16 | Int(directory[base + offset + 3]) << 24
            }
            let entry = Entry(name: String(decoding: units, as: UTF16.self), start: value(116), size: value(120))
            if kind == 5 { root = entry } else if kind == 2 { entries.append(entry) }
        }
        guard let root else { return nil }
        self.data = data
        self.sectorSize = sectorSize
        self.table = table
        self.entries = entries
        miniStream = chain(from: UInt32(truncatingIfNeeded: root.start), most: min(root.size + sectorSize, 64_000_000))
        miniTable = numbers(chain(from: u32(60), most: 16_000_000))
    }

    /// One stream's bytes: from the 64-byte pieces when it is shorter than 4,096 bytes, else from sectors.
    func contents(of entry: Entry) -> Data? {
        guard entry.size > 0 else { return Data() }
        var made = Data()
        var number = UInt32(truncatingIfNeeded: entry.start)
        var steps = 0
        if entry.size < 4096 {
            while number < 0xFFFF_FFFC, made.count < entry.size, steps < 100_000 {
                let start = miniStream.startIndex + Int(number) * 64
                guard start + 64 <= miniStream.endIndex, Int(number) < miniTable.count else { return nil }
                made.append(miniStream[start..<(start + 64)])
                number = miniTable[Int(number)]
                steps += 1
            }
        } else {
            while number < 0xFFFF_FFFC, made.count < entry.size, steps < 1_000_000 {
                let start = (Int(number) + 1) * sectorSize
                guard start + sectorSize <= data.count, Int(number) < table.count else { return nil }
                made.append(data[start..<(start + sectorSize)])
                number = table[Int(number)]
                steps += 1
            }
        }
        return made.count >= entry.size ? made.prefix(entry.size) : nil
    }
}

// MARK: Pictures

/// What a picture says and shows: the words in it (a screenshot, a photo of a page, a slide saved as a
/// picture), read by Apple's Vision on this Mac, and a line naming what Vision takes the picture to be of.
enum ImageText {
    /// A picture smaller than this on either side is an icon or a rule: not read.
    static let smallest = 48

    static func text(of url: URL, describing: Bool = true) -> String? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 4096]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return text(in: image, describing: describing)
    }

    /// The words in a picture, top to bottom, and (when asked) what it is a picture of.
    static func text(in image: CGImage, describing: Bool) -> String {
        guard image.width >= smallest, image.height >= smallest else { return "" }
        let words = VNRecognizeTextRequest()
        words.recognitionLevel = .accurate
        words.usesLanguageCorrection = true
        words.automaticallyDetectsLanguage = true
        let kinds = VNClassifyImageRequest()
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform(describing ? [words, kinds] : [words])
        var lines = (words.results ?? []).compactMap { $0.topCandidates(1).first }.filter { $0.confidence >= 0.3 }.map(\.string)
        if describing {
            let shown = (kinds.results ?? []).filter { $0.confidence >= 0.4 }.prefix(6).map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
            if !shown.isEmpty { lines.append("A picture of: " + shown.joined(separator: ", ") + ".") }
        }
        return lines.joined(separator: "\n")
    }

    /// A page of a PDF as a picture, about `longSide` points on its longer side: for a page that is a scan.
    static func picture(of page: PDFPage, longSide: CGFloat = 2200) -> CGImage? {
        let box = page.bounds(for: .mediaBox)
        guard box.width > 1, box.height > 1 else { return nil }
        let turned = page.rotation % 180 != 0
        let width = turned ? box.height : box.width
        let height = turned ? box.width : box.height
        let scale = longSide / max(width, height)
        let image = page.thumbnail(of: CGSize(width: (width * scale).rounded(), height: (height * scale).rounded()), for: .mediaBox)
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    /// What Quick Look draws for a file (the first page or slide of a document it knows how to show), read
    /// as a picture: for kinds of document Explorer has no reader of its own for. Blocks until Quick Look
    /// answers, for at most ten seconds: call it off the main thread.
    static func textOfPreview(of url: URL) -> String? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 2048, height: 2048), scale: 1, representationTypes: .thumbnail)
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var drawn: CGImage?
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
            drawn = representation?.cgImage
            done.signal()
        }
        guard done.wait(timeout: .now() + 10) == .success, let drawn else {
            QLThumbnailGenerator.shared.cancel(request)
            return nil
        }
        return text(in: drawn, describing: false)
    }
}
