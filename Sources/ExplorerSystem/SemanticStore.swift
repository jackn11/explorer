import Accelerate
import Foundation

// How the index of search by meaning is kept (`SemanticIndex`). Everything it holds of a passage, its vector
// and how it starts, lies in files that only grow at their end and is read from there when a search asks:
// nothing of a passage is held in memory. A file that is read again has its new passages added at the end,
// and what the index held of it before simply stops being pointed at; when more than half of a file is
// such leftovers, the files are written anew without them. What belongs to which file is in a small ledger
// (`IndexLedger`), written in one step after what it names is on the disk.

/// A file that only grows at its end; with no place on disk, the same held in memory. What has been written
/// is never changed, so whoever reads what was there when they began reads it whole while more is added, and
/// still reads it after the file has been replaced by another and removed.
final class GrowingFile: @unchecked Sendable {
    /// The open file: closed when the last who reads from it lets go.
    final class Descriptor: Sendable {
        let number: Int32

        init(_ number: Int32) { self.number = number }

        deinit { close(number) }
    }

    /// What was in the file at one moment, to be read from then on.
    struct View: Sendable {
        fileprivate let descriptor: Descriptor?
        fileprivate let memory: Data
        /// How many bytes it holds.
        let count: Int

        /// Reads the bytes of a range into a place with room for them. False when they are not all there.
        func read(_ range: Range<Int>, into target: UnsafeMutableRawPointer) -> Bool {
            guard range.lowerBound >= 0, range.upperBound <= count else { return false }
            guard !range.isEmpty else { return true }
            guard let descriptor else {
                memory.withUnsafeBytes { bytes in
                    guard let base = bytes.baseAddress else { return }
                    target.copyMemory(from: base + range.lowerBound, byteCount: range.count)
                }
                return true
            }
            var done = 0
            while done < range.count {
                let got = pread(descriptor.number, target + done, range.count - done, off_t(range.lowerBound + done))
                if got < 0, errno == EINTR { continue }
                guard got > 0 else { return false }
                done += got
            }
            return true
        }

        /// The bytes of a range; nil when they are not all there.
        func bytes(_ range: Range<Int>) -> [UInt8]? {
            var made = [UInt8](repeating: 0, count: range.count)
            let read = made.withUnsafeMutableBytes { $0.baseAddress.map { self.read(range, into: $0) } ?? range.isEmpty }
            return read ? made : nil
        }
    }

    /// Where it is on disk; nil when it is held in memory.
    let url: URL?
    private let descriptor: Descriptor?
    private var memory = Data()
    /// Where the next bytes go: everything before it counts, and nothing behind it does.
    private(set) var end: Int

    /// Held in memory only.
    init() {
        url = nil
        descriptor = nil
        end = 0
    }

    /// The file at a place, made if it is not there, of which the first `end` bytes count: what lies behind
    /// them was written but never entered in the ledger, and is written over. Nil when the file cannot be
    /// opened or holds fewer bytes than that.
    init?(at url: URL, end: Int = 0) {
        let number = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard number >= 0 else { return nil }
        var info = stat()
        guard end >= 0, fstat(number, &info) == 0, Int(info.st_size) >= end else {
            close(number)
            return nil
        }
        self.url = url
        descriptor = Descriptor(number)
        self.end = end
    }

    /// Adds bytes at the end and says where they begin; nil when they could not be written (the disk is
    /// full), and then nothing counts as added. (One writer at a time: the index calls it with its lock held.)
    func append(_ bytes: UnsafeRawBufferPointer) -> Int? {
        let start = end
        guard let base = bytes.baseAddress, bytes.count > 0 else { return start }
        if let descriptor {
            var done = 0
            while done < bytes.count {
                let put = pwrite(descriptor.number, base + done, bytes.count - done, off_t(start + done))
                if put < 0, errno == EINTR { continue }
                guard put > 0 else { return nil }
                done += put
            }
        } else {
            memory.append(base.assumingMemoryBound(to: UInt8.self), count: bytes.count)
        }
        end += bytes.count
        return start
    }

    func append(_ data: Data) -> Int? {
        data.withUnsafeBytes { append($0) }
    }

    /// What is in it now.
    var view: View { View(descriptor: descriptor, memory: memory, count: end) }

    /// Has what was added written through to the disk itself, so that a ledger written afterwards never
    /// names what a power cut could still take.
    func sync() {
        guard let descriptor else { return }
        if fcntl(descriptor.number, F_FULLFSYNC) != 0 { fsync(descriptor.number) }
    }
}

/// Rows of numbers kept in 16 bits each (`HalfFloats`), read back a block at a time: a search goes through
/// all of them without ever holding more than a block.
enum HalfRows {
    /// 16-bit numbers as ordinary ones.
    static func widen(_ halves: UnsafeRawPointer, into floats: UnsafeMutablePointer<Float>, count: Int) {
        guard count > 0 else { return }
        var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: halves), height: 1, width: vImagePixelCount(count), rowBytes: count * 2)
        var target = vImage_Buffer(data: floats, height: 1, width: vImagePixelCount(count), rowBytes: count * 4)
        vImageConvert_Planar16FtoPlanarF(&source, &target, vImage_Flags(kvImageDoNotTile))
    }

    /// How close each of the first `rows` rows lies to `wanted`, a vector at length 1: the row times it, for
    /// rows kept at length 1. With a `centre`, each row has that taken off and is brought to length 1 first
    /// (a row of which nothing is left is at 0). A row that cannot be read is at 0.
    ///
    /// Many rows are gone through by several workers at once: a hundred thousand passages of 768 numbers
    /// are 150 megabytes to read and widen for one search.
    static func closeness(of view: GrowingFile.View, rows: Int, width: Int, to wanted: [Float], centre: [Float]? = nil) -> [Float] {
        var scores = [Float](repeating: 0, count: max(0, rows))
        guard rows > 0, width > 0, wanted.count == width, centre == nil || centre?.count == width else { return scores }
        // (A block of 65,536 numbers, a quarter of a megabyte once widened: of the sizes tried, from 4,096
        // to a million, the one a search was quickest with.)
        let block = max(1, min(rows, (1 << 16) / width))
        let blocks = (rows + block - 1) / block
        let workers = rows * width >= 1 << 23 ? max(1, min(ProcessInfo.processInfo.activeProcessorCount, blocks)) : 1
        scores.withUnsafeMutableBufferPointer { made in
            nonisolated(unsafe) let out = made
            DispatchQueue.concurrentPerform(iterations: workers) { worker in
                let halves = UnsafeMutableRawPointer.allocate(byteCount: block * width * 2, alignment: 16)
                let floats = UnsafeMutablePointer<Float>.allocate(capacity: block * width)
                let lengths = UnsafeMutablePointer<Float>.allocate(capacity: block)
                defer {
                    halves.deallocate()
                    floats.deallocate()
                    lengths.deallocate()
                }
                var index = worker
                while index < blocks {
                    let first = index * block
                    let count = min(block, rows - first)
                    index += workers
                    guard let target = out.baseAddress, view.read((first * width * 2)..<((first + count) * width * 2), into: halves) else { continue }
                    widen(halves, into: floats, count: count * width)
                    if let centre {
                        for row in 0..<count {
                            let numbers = floats + row * width
                            vDSP_vsub(centre, 1, numbers, 1, numbers, 1, vDSP_Length(width))
                            var squares: Float = 0
                            vDSP_svesq(numbers, 1, &squares, vDSP_Length(width))
                            lengths[row] = squares.squareRoot()
                        }
                    }
                    vDSP_mmul(floats, 1, wanted, 1, target + first, 1, vDSP_Length(count), 1, vDSP_Length(width))
                    if centre != nil {
                        for row in 0..<count { target[first + row] = lengths[row] > 0 ? target[first + row] / lengths[row] : 0 }
                    }
                }
            }
        }
        return scores
    }

    /// One row as ordinary numbers; with a `centre`, with that taken off and at length 1. Nil when it cannot
    /// be read.
    static func row(_ row: Int, of view: GrowingFile.View, width: Int, centre: [Float]? = nil) -> [Float]? {
        guard row >= 0, width > 0, let halves = view.bytes((row * width * 2)..<((row + 1) * width * 2)) else { return nil }
        var made = [Float](repeating: 0, count: width)
        halves.withUnsafeBytes { raw in
            made.withUnsafeMutableBufferPointer { out in
                guard let from = raw.baseAddress, let to = out.baseAddress else { return }
                widen(from, into: to, count: width)
            }
        }
        guard let centre, centre.count == width else { return made }
        return SemanticIndex.unitVector(made, centre: centre)
    }

    /// The rows of a range added up, number by number; nil when they cannot be read.
    static func sum(of view: GrowingFile.View, rows: Range<Int>, width: Int) -> [Double]? {
        var sum = [Double](repeating: 0, count: max(0, width))
        guard width > 0, !rows.isEmpty else { return sum }
        let block = max(1, (1 << 16) / width)
        var floats = [Float](repeating: 0, count: block * width)
        var first = rows.lowerBound
        while first < rows.upperBound {
            let count = min(block, rows.upperBound - first)
            guard let halves = view.bytes((first * width * 2)..<((first + count) * width * 2)) else { return nil }
            halves.withUnsafeBytes { raw in
                floats.withUnsafeMutableBufferPointer { out in
                    guard let from = raw.baseAddress, let to = out.baseAddress else { return }
                    widen(from, into: to, count: count * width)
                }
            }
            for row in 0..<count {
                for column in 0..<width { sum[column] += Double(floats[row * width + column]) }
            }
            first += count
        }
        return sum
    }
}

/// What is kept of the index beside its four files of rows: which model read the passages, the four files'
/// names and how much of each counts, and for every file in the index where its rows lie. A few megabytes
/// for twenty thousand files, written whole and in one step (a new file moved over the old), and only after
/// the rows it names are on the disk: so the ledger and the rows always belong together, whatever happens
/// in between (the disk fills, the program is ended, the power goes).
struct IndexLedger {
    static let fileName = "index.ledger"
    /// The four files of rows, by what they hold, in the order their names and lengths are kept in.
    static let kinds = ["vectors", "starts", "pictures", "words"]
    /// Raised when what is kept changes (7: the first ledger; before it the index was index.json beside three
    /// files of numbers, read whole into memory and written whole at every save).
    static let version: UInt32 = 7
    private static let mark: [UInt8] = Array("EXIX".utf8)

    struct Entry {
        var path: String
        var size: Int64
        var modified: Double
        var passages: Range<Int>
        var starts: Range<Int>
        var pictures: Range<Int>
        var words: Range<Int>
        var owed: Bool
        /// For a film: its size and date when the picture model read it.
        var shown: (size: Int64, modified: Double)?
    }

    var model: String
    var dimension: Int
    /// The picture model the pictures were read with; nil for none.
    var pictureModel: String?
    var pictureDimension: Int
    /// How long reading everything took.
    var seconds: Double
    /// The names of the four files, and how many bytes of each count.
    var names: [String]
    var ends: [Int]
    /// For a model whose vectors have the mean taken off: all the passages' vectors added up.
    var centre: [Double]
    var entries: [Entry]

    func data() -> Data {
        var out = Data(Self.mark)
        func number<Number: FixedWidthInteger>(_ number: Number) {
            withUnsafeBytes(of: number.littleEndian) { out.append(contentsOf: $0) }
        }
        func decimal(_ value: Double) { number(value.bitPattern) }
        func text(_ text: String) {
            let bytes = Array(text.utf8)
            number(UInt32(bytes.count))
            out.append(contentsOf: bytes)
        }
        func range(_ range: Range<Int>) {
            number(UInt64(range.lowerBound))
            number(UInt32(range.count))
        }
        number(Self.version)
        text(model)
        number(UInt32(dimension))
        text(pictureModel ?? "")
        number(UInt32(pictureDimension))
        decimal(seconds)
        for kind in Self.kinds.indices {
            text(kind < names.count ? names[kind] : "")
            number(UInt64(kind < ends.count ? ends[kind] : 0))
        }
        number(UInt32(centre.count))
        for part in centre { decimal(part) }
        number(UInt32(entries.count))
        for entry in entries {
            text(entry.path)
            number(entry.size)
            decimal(entry.modified)
            range(entry.passages)
            range(entry.starts)
            range(entry.pictures)
            range(entry.words)
            number(UInt8((entry.owed ? 1 : 0) | (entry.shown != nil ? 2 : 0)))
            if let shown = entry.shown {
                number(shown.size)
                decimal(shown.modified)
            }
        }
        number(Self.sum(of: out))
        return out
    }

    /// The ledger a file holds; nil when it is not one, is of another version, or is not whole.
    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= Self.mark.count + 12, Array(bytes[0..<Self.mark.count]) == Self.mark else { return nil }
        var at = Self.mark.count
        let last = bytes.count - 8
        func number<Number: FixedWidthInteger>(_: Number.Type) -> Number? {
            let size = MemoryLayout<Number>.size
            guard at + size <= last else { return nil }
            var made: Number = 0
            for place in 0..<size { made |= Number(truncatingIfNeeded: bytes[at + place]) << Number(8 * place) }
            at += size
            return made
        }
        func decimal() -> Double? { number(UInt64.self).map(Double.init(bitPattern:)) }
        func text() -> String? {
            guard let count = number(UInt32.self), at + Int(count) <= last else { return nil }
            defer { at += Int(count) }
            return String(decoding: bytes[at..<(at + Int(count))], as: UTF8.self)
        }
        func range() -> Range<Int>? {
            guard let start = number(UInt64.self), let count = number(UInt32.self), start <= UInt64(Int.max / 2) else { return nil }
            return Int(start)..<(Int(start) + Int(count))
        }
        guard number(UInt32.self) == Self.version, let model = text(), let dimension = number(UInt32.self), let pictureModel = text(),
              let pictureDimension = number(UInt32.self), let seconds = decimal() else { return nil }
        var names: [String] = []
        var ends: [Int] = []
        for _ in Self.kinds {
            guard let name = text(), let end = number(UInt64.self), end <= UInt64(Int.max / 2) else { return nil }
            names.append(name)
            ends.append(Int(end))
        }
        guard let centreCount = number(UInt32.self), Int(centreCount) * 8 <= last - at else { return nil }
        var centre: [Double] = []
        centre.reserveCapacity(Int(centreCount))
        for _ in 0..<centreCount {
            guard let part = decimal() else { return nil }
            centre.append(part)
        }
        guard let count = number(UInt32.self), Int(count) <= last - at else { return nil }
        var entries: [Entry] = []
        entries.reserveCapacity(Int(count))
        for _ in 0..<count {
            guard let path = text(), let size = number(Int64.self), let modified = decimal(), let passages = range(), let starts = range(),
                  let pictures = range(), let words = range(), let flags = number(UInt8.self) else { return nil }
            var shown: (size: Int64, modified: Double)?
            if flags & 2 != 0 {
                guard let size = number(Int64.self), let modified = decimal() else { return nil }
                shown = (size, modified)
            }
            entries.append(Entry(path: path, size: size, modified: modified, passages: passages, starts: starts, pictures: pictures, words: words,
                                 owed: flags & 1 != 0, shown: shown))
        }
        // (Whole: nothing left over, and the sum at its end is the sum of what stands before it.)
        guard at == last else { return nil }
        var kept: UInt64 = 0
        for place in 0..<8 { kept |= UInt64(bytes[last + place]) << UInt64(8 * place) }
        guard kept == Self.sum(of: data.prefix(last)) else { return nil }
        self.model = model
        self.dimension = Int(dimension)
        self.pictureModel = pictureModel.isEmpty ? nil : pictureModel
        self.pictureDimension = Int(pictureDimension)
        self.seconds = seconds
        self.names = names
        self.ends = ends
        self.centre = centre
        self.entries = entries
    }

    init(model: String, dimension: Int, pictureModel: String?, pictureDimension: Int, seconds: Double, names: [String], ends: [Int],
         centre: [Double], entries: [Entry]) {
        self.model = model
        self.dimension = dimension
        self.pictureModel = pictureModel
        self.pictureDimension = pictureDimension
        self.seconds = seconds
        self.names = names
        self.ends = ends
        self.centre = centre
        self.entries = entries
    }

    /// A sum over bytes that changes when any of them does (FNV-1a).
    private static func sum(of data: Data) -> UInt64 {
        var sum: UInt64 = 0xcbf2_9ce4_8422_2325
        data.withUnsafeBytes { bytes in
            for byte in bytes { sum = (sum ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        }
        return sum
    }

    /// Writes the ledger in the folder in one step: under another name first, through to the disk, then
    /// moved over the one that was there. False when it could not be written; the earlier one then stands.
    func write(in folder: URL) -> Bool {
        let made = data()
        let draft = folder.appendingPathComponent(Self.fileName + ".new")
        let number = open(draft.path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o644)
        guard number >= 0 else { return false }
        var whole = made.withUnsafeBytes { bytes -> Bool in
            guard let base = bytes.baseAddress else { return true }
            var done = 0
            while done < bytes.count {
                let put = Darwin.write(number, base + done, bytes.count - done)
                if put < 0, errno == EINTR { continue }
                guard put > 0 else { return false }
                done += put
            }
            return true
        }
        if whole, fcntl(number, F_FULLFSYNC) != 0 { whole = fsync(number) == 0 }
        close(number)
        guard whole, rename(draft.path, folder.appendingPathComponent(Self.fileName).path) == 0 else {
            unlink(draft.path)
            return false
        }
        return true
    }

    static func read(in folder: URL) -> IndexLedger? {
        (try? Data(contentsOf: folder.appendingPathComponent(fileName))).flatMap(IndexLedger.init)
    }
}
