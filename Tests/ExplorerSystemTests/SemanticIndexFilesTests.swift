import Accelerate
import Foundation
import Testing
@testable import ExplorerSystem

/// How the index is kept: in files that only grow at their end (`GrowingFile`), read a block at a time when a
/// search asks (`HalfRows`), with a ledger that says where each file's rows lie (`IndexLedger`). A stand-in
/// for the model over a scratch folder of made-up notes; nothing of the user's is read.
@Suite struct SemanticIndexFilesTests {
    /// A stand-in model: a text's vector counts how often each of a few known words is in it. Centred, it
    /// stands on top of something every text has, as a general model's vectors do.
    private struct Counts: TextEmbedding {
        static let words = ["kettle", "heron", "tulips", "ferry", "lantern", "orchard"]
        var centred = false
        var name: String { centred ? "counts-centred" : "counts" }
        var dimension: Int { Self.words.count }
        var needsCentring: Bool { centred }
        var closeScore: Float? { 0.5 }
        var passageBudget: Int { 40 }
        func cost(of text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }
        func vector(for text: String, isQuery: Bool) -> [Float]? {
            let found = text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
            guard !found.isEmpty else { return nil }
            return Self.words.map { word in (centred ? 5 : 0.25) + Float(found.filter { $0 == word }.count) }
        }
    }

    private func scratch() throws -> URL {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Writes a note, every note the same length (so that each leaves as much behind as any other), dated
    /// `age` days ago.
    private func note(_ text: String, at url: URL, age: Double = 1) throws {
        try text.padding(toLength: 48, withPad: ".", startingAt: 0).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age * 86400)], ofItemAtPath: url.path)
    }

    private func kept(in store: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: store.path)) ?? []).sorted()
    }

    private func size(of kind: String, in store: URL) throws -> Int {
        let name = try #require(kept(in: store).first { $0.hasPrefix(kind + "-") })
        return try Data(contentsOf: store.appendingPathComponent(name)).count
    }

    private static let questions = ["a kettle", "the heron at the ferry", "tulips in an orchard", "a lantern", "ferry"]

    /// What an index finds for a few questions: the files in order, each with how its passage starts and its
    /// score to four places.
    private func found(_ index: SemanticIndex) -> [[String]] {
        Self.questions.map { question in
            index.search(question, holdingBackAlike: nil).map { "\($0.url.lastPathComponent) | \($0.snippet) | \(Int(($0.score * 10000).rounded()))" }
        }
    }

    /// A file read later has its rows added at the end of the four files: nothing that was there is written
    /// again, and no file is replaced.
    @Test func aFileReadLaterIsAddedAtTheEndAndNothingBeforeItIsWrittenAgain() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = folder.appendingPathComponent("shelf", isDirectory: true)
        let store = folder.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        try note("the kettle sings", at: shelf.appendingPathComponent("a.txt"))
        try note("a heron by the ferry", at: shelf.appendingPathComponent("b.txt"))
        let index = SemanticIndex(embedding: Counts(), folder: store)
        #expect(index.build(roots: [shelf]).passages == 2)
        let names = kept(in: store)
        #expect(names.count == 5)
        let before = try Dictionary(uniqueKeysWithValues: names.map { ($0, try Data(contentsOf: store.appendingPathComponent($0))) })
        try note("tulips in the orchard", at: shelf.appendingPathComponent("c.txt"))
        #expect(index.build(roots: [shelf]).passages == 3)
        #expect(kept(in: store) == names)
        for name in names where name.hasSuffix(".bin") {
            let now = try Data(contentsOf: store.appendingPathComponent(name))
            let was = try #require(before[name])
            #expect(now.count >= was.count && now.prefix(was.count) == was, "\(name) only grew")
        }
        // (One passage more: six numbers of two bytes.)
        #expect(try size(of: "vectors", in: store) == 3 * 12)
        #expect(index.search("tulips", holdingBackAlike: nil).first?.url.lastPathComponent == "c.txt")
    }

    /// An index taken up from the disk finds what it found before, to the same scores, and reads nothing again.
    @Test func anIndexTakenUpFromTheDiskFindsWhatItFoundBefore() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = folder.appendingPathComponent("shelf", isDirectory: true)
        let store = folder.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        for (name, text) in [("a.txt", "the kettle sings"), ("b.txt", "a heron by the ferry"), ("c.txt", "tulips in the orchard"), ("d.txt", "a lantern on the ferry")] {
            try note(text, at: shelf.appendingPathComponent(name))
        }
        for centred in [false, true] {
            try? FileManager.default.removeItem(at: store)
            let index = SemanticIndex(embedding: Counts(centred: centred), folder: store)
            #expect(index.build(roots: [shelf]).files == 4)
            let first = found(index)
            #expect(first[0].first?.hasPrefix("a.txt | the kettle sings") == true)
            let again = SemanticIndex(embedding: Counts(centred: centred), folder: store)
            #expect(again.load() && again.status.files == 4 && again.status.passages == 4)
            #expect(found(again) == first)
            #expect(again.build(roots: [shelf]).filesFound == 0)
            // An index made with another model is not taken up.
            #expect(!SemanticIndex(embedding: Counts(centred: !centred), folder: store).load())
        }
    }

    /// Rows that were added and never entered in the ledger (the program was ended first) do not count: the
    /// index is taken up as the ledger has it, and the next look reads the file over what was left there.
    @Test func whatWasAddedAndNeverEnteredInTheLedgerDoesNotCount() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = folder.appendingPathComponent("shelf", isDirectory: true)
        let store = folder.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        try note("the kettle sings", at: shelf.appendingPathComponent("a.txt"))
        try note("a heron by the ferry", at: shelf.appendingPathComponent("b.txt"))
        let index = SemanticIndex(embedding: Counts(), folder: store)
        index.build(roots: [shelf])
        let ledger = try Data(contentsOf: store.appendingPathComponent(IndexLedger.fileName))
        try note("tulips in the orchard", at: shelf.appendingPathComponent("c.txt"))
        #expect(index.build(roots: [shelf]).files == 3)
        #expect(try size(of: "vectors", in: store) == 3 * 12)
        // As if the program had been ended before the ledger was written: the rows are there, the ledger is the earlier one.
        try ledger.write(to: store.appendingPathComponent(IndexLedger.fileName))
        let later = SemanticIndex(embedding: Counts(), folder: store)
        #expect(later.load() && later.status.files == 2 && later.status.passages == 2)
        #expect(!later.search("tulips", holdingBackAlike: nil).contains { $0.url.lastPathComponent == "c.txt" })
        let done = later.build(roots: [shelf])
        #expect(done.files == 3 && done.filesFound == 1)
        #expect(later.search("tulips", holdingBackAlike: nil).first?.url.lastPathComponent == "c.txt")
        #expect(try size(of: "vectors", in: store) == 3 * 12, "written over what was left, not behind it")
        let third = SemanticIndex(embedding: Counts(), folder: store)
        #expect(third.load() && found(third) == found(later))
    }

    /// A file that is read again leaves its earlier rows behind. When such leftovers are more than half of
    /// what a file of rows holds, the four files are written anew without them, and the index finds what
    /// one built from nothing finds.
    @Test func leftoversAreClearedOutWhenTheyAreMoreThanHalfOfAFile() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = folder.appendingPathComponent("shelf", isDirectory: true)
        let store = folder.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        try note("the kettle sings", at: shelf.appendingPathComponent("a.txt"), age: 9)
        try note("a heron by the ferry", at: shelf.appendingPathComponent("b.txt"), age: 9)
        try note("tulips in the orchard", at: shelf.appendingPathComponent("c.txt"), age: 9)
        for centred in [false, true] {
            try? FileManager.default.removeItem(at: store)
            let index = SemanticIndex(embedding: Counts(centred: centred), folder: store)
            index.tidiesFrom = 0
            #expect(index.build(roots: [shelf]).passages == 3)
            let first = kept(in: store)
            // One file changes: one row of four is a leftover, not yet more than half of the three pointed at.
            try note("a lantern by the kettle", at: shelf.appendingPathComponent("a.txt"), age: centred ? 4 : 8)
            #expect(index.build(roots: [shelf]).passages == 3)
            #expect(kept(in: store) == first)
            #expect(try size(of: "vectors", in: store) == 4 * 12)
            // Another changes: two leftovers are more than half of three. The files are written anew.
            try note("the ferry passes an orchard", at: shelf.appendingPathComponent("b.txt"), age: centred ? 3 : 7)
            #expect(index.build(roots: [shelf]).passages == 3)
            let second = kept(in: store)
            #expect(second.count == 5 && Set(second).intersection(first) == [IndexLedger.fileName])
            #expect(try size(of: "vectors", in: store) == 3 * 12)
            let anew = SemanticIndex(embedding: Counts(centred: centred), folder: nil)
            anew.build(roots: [shelf])
            #expect(found(index) == found(anew))
            let again = SemanticIndex(embedding: Counts(centred: centred), folder: store)
            #expect(again.load() && found(again) == found(anew))
            #expect(again.build(roots: [shelf]).filesFound == 0)
        }
    }

    /// For a model whose vectors have the mean taken off, the mean follows the files as they come, change and
    /// go: the index finds what one built from nothing over the same folder finds.
    @Test func theMeanFollowsTheFilesAsTheyComeAndGo() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = folder.appendingPathComponent("shelf", isDirectory: true)
        let store = folder.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        try note("the kettle sings by a kettle", at: shelf.appendingPathComponent("a.txt"), age: 9)
        try note("a heron by the ferry", at: shelf.appendingPathComponent("b.txt"), age: 9)
        try note("tulips in the orchard", at: shelf.appendingPathComponent("c.txt"), age: 9)
        let index = SemanticIndex(embedding: Counts(centred: true), folder: store)
        #expect(index.build(roots: [shelf]).files == 3)
        try FileManager.default.removeItem(at: shelf.appendingPathComponent("b.txt"))
        try note("a lantern, a lantern and tulips", at: shelf.appendingPathComponent("c.txt"), age: 2)
        try note("the ferry and the heron and the heron", at: shelf.appendingPathComponent("d.txt"), age: 2)
        #expect(index.build(roots: [shelf]).files == 3)
        let anew = SemanticIndex(embedding: Counts(centred: true), folder: nil)
        anew.build(roots: [shelf])
        #expect(found(index) == found(anew))
        #expect(found(index)[1].first?.hasPrefix("d.txt") == true)
        let again = SemanticIndex(embedding: Counts(centred: true), folder: store)
        #expect(again.load() && found(again) == found(anew))
    }

    /// An index kept the earlier way (index.json beside three files of numbers) is taken up once, kept the
    /// new way from then on, finds what it found, and has nothing read again.
    @Test func anIndexKeptTheEarlierWayIsTakenUpOnceAndKeptTheNewWay() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = folder.appendingPathComponent("shelf", isDirectory: true)
        let store = folder.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        for (name, text) in [("a.txt", "the kettle sings"), ("b.txt", "a heron by the ferry"), ("c.txt", "tulips in the orchard")] {
            try note(text, at: shelf.appendingPathComponent(name))
        }
        for centred in [false, true] {
            try? FileManager.default.removeItem(at: store)
            let index = SemanticIndex(embedding: Counts(centred: centred), folder: store)
            index.build(roots: [shelf])
            let first = found(index)
            let set = try EarlierIndex.keep(in: store)
            #expect(kept(in: store) == ["index.json", "pictures-\(set).bin", "vectors-\(set).bin", "words-\(set).bin"])
            let later = SemanticIndex(embedding: Counts(centred: centred), folder: store)
            #expect(later.load() && later.status.files == 3 && later.status.passages == 3)
            let now = kept(in: store)
            #expect(now.count == 5 && now.contains(IndexLedger.fileName) && !now.contains("index.json") && !now.contains { $0.contains(set) })
            #expect(found(later) == first)
            #expect(later.build(roots: [shelf]).filesFound == 0)
            let again = SemanticIndex(embedding: Counts(centred: centred), folder: store)
            #expect(again.load() && found(again) == first)
        }
    }

    /// A ledger whose files are gone (an earlier Explorer, run in between, cleared them away and kept the
    /// index its own way) does not stand in the way of the index kept the earlier way.
    @Test func aLedgerWhoseFilesAreGoneGivesWayToAnIndexKeptTheEarlierWay() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = folder.appendingPathComponent("shelf", isDirectory: true)
        let store = folder.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        for (name, text) in [("a.txt", "the kettle sings"), ("b.txt", "a heron by the ferry"), ("c.txt", "tulips in the orchard")] {
            try note(text, at: shelf.appendingPathComponent(name))
        }
        let index = SemanticIndex(embedding: Counts(), folder: store)
        index.build(roots: [shelf])
        let first = found(index)
        let ledger = try Data(contentsOf: store.appendingPathComponent(IndexLedger.fileName))
        try EarlierIndex.keep(in: store)
        try ledger.write(to: store.appendingPathComponent(IndexLedger.fileName))
        let later = SemanticIndex(embedding: Counts(), folder: store)
        #expect(later.load() && later.status.files == 3 && found(later) == first)
        #expect(later.build(roots: [shelf]).filesFound == 0)
        let again = SemanticIndex(embedding: Counts(), folder: store)
        #expect(again.load() && found(again) == first && !kept(in: store).contains("index.json"))
    }

    /// The ledger reads back as it was written, and one that is not whole (cut short, or with a byte
    /// changed) is not taken for a ledger.
    @Test func aLedgerThatIsNotWholeIsNotTaken() throws {
        let entries = [IndexLedger.Entry(path: "/made-up/shelf/a.txt", size: 48, modified: 123_456.25, passages: 0..<2, starts: 0..<31, pictures: 0..<0, words: 0..<3,
                                         owed: false, shown: nil),
                       IndexLedger.Entry(path: "/made-up/shelf/reel.mov", size: 9000, modified: 99.5, passages: 2..<3, starts: 31..<40, pictures: 0..<4, words: 3..<3,
                                         owed: true, shown: (9000, 99.5))]
        let ledger = IndexLedger(model: "counts", dimension: 6, pictureModel: "shown", pictureDimension: 4, seconds: 12.5,
                                 names: ["vectors-1.bin", "starts-1.bin", "pictures-1.bin", "words-1.bin"], ends: [36, 40, 32, 24], centre: [1.5, -2, 0, 0, 0, 3], entries: entries)
        let data = ledger.data()
        let back = try #require(IndexLedger(data))
        #expect(back.model == "counts" && back.dimension == 6 && back.pictureModel == "shown" && back.pictureDimension == 4 && back.seconds == 12.5)
        #expect(back.names == ledger.names && back.ends == ledger.ends && back.centre == ledger.centre && back.entries.count == 2)
        #expect(back.entries[0].path == "/made-up/shelf/a.txt" && back.entries[0].passages == 0..<2 && back.entries[0].words == 0..<3 && back.entries[0].shown == nil)
        #expect(back.entries[1].owed && back.entries[1].pictures == 0..<4 && back.entries[1].shown?.size == 9000 && back.entries[1].modified == 99.5)
        #expect(IndexLedger(data.prefix(data.count - 1)) == nil)
        #expect(IndexLedger(Data()) == nil && IndexLedger(Data("not a ledger at all".utf8)) == nil)
        for place in stride(from: 0, to: data.count, by: 7) {
            var changed = data
            changed[place] ^= 0x10
            #expect(IndexLedger(changed) == nil, "byte \(place) changed")
        }
    }

    /// A growing file: what is added lies behind what was there, a view reads what was there when it was
    /// taken (also after the file has been removed), and of a file opened with less counted than it holds,
    /// the rest is written over.
    @Test func aGrowingFileOnlyGrowsAndIsReadAsItWas() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("rows.bin")
        for onDisk in [true, false] {
            let file = try #require(onDisk ? GrowingFile(at: url) : GrowingFile())
            #expect(file.append(Data([1, 2, 3, 4])) == 0 && file.append(Data([5, 6])) == 4 && file.end == 6)
            let view = file.view
            #expect(file.append(Data([7, 8, 9])) == 6)
            #expect(view.count == 6 && view.bytes(0..<6) == [1, 2, 3, 4, 5, 6] && view.bytes(4..<7) == nil)
            #expect(file.view.bytes(5..<9) == [6, 7, 8, 9] && file.view.bytes(9..<9) == [])
            if onDisk {
                file.sync()
                try FileManager.default.removeItem(at: url)
                #expect(view.bytes(2..<5) == [3, 4, 5], "still read after the file was removed")
            }
        }
        // Six bytes written, four of them counted: the next ones go where the other two were.
        try Data([1, 2, 3, 4, 5, 6]).write(to: url)
        let again = try #require(GrowingFile(at: url, end: 4))
        #expect(again.append(Data([9])) == 4 && again.view.bytes(0..<5) == [1, 2, 3, 4, 9])
        #expect(try Data(contentsOf: url) == Data([1, 2, 3, 4, 9, 6]))
        #expect(GrowingFile(at: url, end: 7) == nil, "fewer bytes than are counted")
    }

    /// Rows kept in 16 bits a number are compared a block at a time, by one worker or by several, and come
    /// to what comparing them one by one comes to; with a mean, each row has it taken off and is brought to
    /// length 1 first.
    @Test func rowsAreComparedABlockAtATime() throws {
        // Made-up numbers, the same every time.
        var seed: UInt64 = 0x2545_f491_4f6c_dd1d
        func next() -> Float {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(Int64(bitPattern: seed >> 40) % 2000) / 1000 - 1
        }
        // (Few rows: one worker and several blocks. Many: more than eight million numbers, several workers.)
        for (rows, width) in [(3000, 96), (600_000, 16)] {
            let numbers = (0..<(rows * width)).map { _ in next() }
            let kept = HalfFloats.data(numbers)
            let back = HalfFloats.floats(kept)
            let file = GrowingFile()
            #expect(file.append(kept) == 0)
            let wanted = SemanticIndex.unitVector((0..<width).map { _ in next() }, centre: [])
            var plain = [Float](repeating: 0, count: rows)
            vDSP_mmul(back, 1, wanted, 1, &plain, 1, vDSP_Length(rows), 1, vDSP_Length(width))
            let made = HalfRows.closeness(of: file.view, rows: rows, width: width, to: wanted)
            #expect(made.count == rows && zip(made, plain).allSatisfy { abs($0 - $1) < 0.0001 })
            #expect(HalfRows.row(rows - 1, of: file.view, width: width) == Array(back[((rows - 1) * width)...]))
            guard rows < 10_000 else { continue }
            let centre = (0..<width).map { _ in next() / 4 }
            let centred = HalfRows.closeness(of: file.view, rows: rows, width: width, to: wanted, centre: centre)
            for row in stride(from: 0, to: rows, by: 37) {
                let unit = SemanticIndex.unitVector(Array(back[(row * width)..<((row + 1) * width)]), centre: centre)
                var one: Float = 0
                vDSP_dotpr(unit, 1, wanted, 1, &one, vDSP_Length(width))
                #expect(abs(centred[row] - one) < 0.0001)
                #expect(HalfRows.row(row, of: file.view, width: width, centre: centre) == unit)
            }
            let sum = try #require(HalfRows.sum(of: file.view, rows: 10..<2010, width: width))
            let first = (10..<2010).reduce(0.0) { $0 + Double(back[$1 * width]) }
            #expect(abs(sum[0] - first) < 0.000001)
        }
    }
}
