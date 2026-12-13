import Foundation
import Testing
@testable import ExplorerSystem

/// How the index reads at all: how text is cut where few words fit a passage, what a packed file and a file
/// of source code give, how hard it reads while the Mac saves power or has to cool down, what happens to a
/// file a build did not get to, and that what is read is kept on the disk while a build still runs. A
/// stand-in for the text model over a scratch folder of made-up notes.
@Suite struct SemanticIndexReadingTests {
    /// A text model whose vector says which of three words a passage holds. It notes each passage it reads
    /// and how many it was reading at once, can take its time over each, and can be made to wait at a
    /// passage that holds the word "hold".
    private final class Counting: TextEmbedding, @unchecked Sendable {
        static let words = ["heron", "kettle", "tulips"]
        let name = "counting"
        let dimension = 4
        let needsCentring = false
        let closeScore: Float? = 0.5
        let passageBudget: Int
        private let takes: TimeInterval
        private let condition = NSCondition()
        private var texts: [String] = []
        private var atOnce = 0
        private var mostAtOnce = 0
        private var held = true

        init(passageBudget: Int = 40, takes: TimeInterval = 0) {
            self.passageBudget = passageBudget
            self.takes = takes
        }

        var read: [String] { condition.withLock { texts } }
        var most: Int { condition.withLock { mostAtOnce } }

        /// Lets the passages that hold "hold" through.
        func release() {
            condition.withLock { held = false }
            condition.broadcast()
        }

        func cost(of text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }

        func vector(for text: String, isQuery: Bool) -> [Float]? {
            let has = Set(text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
            if !isQuery {
                condition.lock()
                texts.append(text)
                atOnce += 1
                mostAtOnce = max(mostAtOnce, atOnce)
                while held, has.contains("hold") { condition.wait() }
                condition.unlock()
                if takes > 0 { Thread.sleep(forTimeInterval: takes) }
                condition.withLock { atOnce -= 1 }
            }
            var made = Self.words.map { has.contains($0) ? Float(1) : 0 }
            made.append(made.contains(1) ? 0 : 1)
            return made
        }
    }

    /// A switch a test turns, read from any thread.
    private final class Paced: @unchecked Sendable {
        private let lock = NSLock()
        private var now = SemanticIndex.Pace.full
        var pace: SemanticIndex.Pace {
            get { lock.withLock { now } }
            set { lock.withLock { now = newValue } }
        }
    }

    private func scratch() throws -> URL {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func write(_ text: String, _ name: String, in folder: URL, daysOld: Double = 0) throws {
        let file = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        if daysOld > 0 {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -daysOld * 86400)], ofItemAtPath: file.path)
        }
    }

    private func names(_ matches: [SemanticMatch]) -> [String] { matches.map(\.url.lastPathComponent) }

    // MARK: Cutting

    /// Where few words fit a passage (each is cut into many of the model's pieces), fewer fit than a passage
    /// repeats of the one before it, and the next passage began one word on: sixty passages, each all but
    /// the same as the last. No more than a quarter of a passage is repeated now. Writing, of which 350
    /// words fit, is cut as it was.
    @Test func whereFewWordsFitAPassageTheNextBeginsWellOn() {
        // Eighty "words" of forty pieces each: eleven or twelve fit.
        let dense = (0..<80).map { "w\($0)" }
        let passages = TextChunker.passages(of: dense.joined(separator: " "), budget: 490, mostWords: 350, overlap: 60, limit: 60) {
            $0.split(separator: " ").count * 40
        }
        #expect(passages.count >= 7 && passages.count <= 10)
        for (one, next) in zip(passages, passages.dropFirst()) {
            let first = one.split(separator: " "), second = next.split(separator: " ")
            let begins = first.firstIndex(of: second[0]) ?? first.count
            #expect(begins >= first.count * 3 / 4)
        }
        // (Up to the end, but for a tail of a few words.)
        let reached = Set(passages.flatMap { $0.split(separator: " ").map(String.init) })
        #expect(reached.contains("w0") && reached.contains("w74"))

        let prose = (0..<1000).map { "p\($0)" }.joined(separator: " ")
        let cut = TextChunker.passages(of: prose, budget: 500, mostWords: 350, overlap: 60, limit: 60) { $0.split(separator: " ").count }
        #expect(cut.map { String($0.prefix(while: { $0 != " " })) } == ["p0", "p290", "p580", "p870"])
        // What is said in a film, in passages of 120 words with 30 repeated, likewise.
        let spoken = TextChunker.passages(of: prose, budget: 500, mostWords: 120, overlap: 30, limit: 4) { $0.split(separator: " ").count }
        #expect(spoken.map { String($0.prefix(while: { $0 != " " })) } == ["p0", "p90", "p180", "p270"])
    }

    /// Code packed by a tool (hardly a space in it) gives one passage, its beginning; code as it is written,
    /// and writing, are no such thing, nor is writing in a script that has no spaces.
    @Test func aPackedFileGivesItsBeginningAlone() throws {
        let packed = String(repeating: "!function(e,t){\"use strict\";var n=t(e),r=n.map(function(e){return e+n.length*7}).filter(Boolean);e.exports=r}(this,function(e){return[e]});", count: 60)
        #expect(DocumentText.isPacked(packed))
        let written = String(repeating: "    func mean(of values: [Double]) -> Double {\n        return values.reduce(0, +) / Double(values.count)\n    }\n\n", count: 40)
        #expect(!DocumentText.isPacked(written))
        let prose = String(repeating: "The heron stood in the shallows for most of the morning and did not move until the tide turned. ", count: 40)
        #expect(!DocumentText.isPacked(prose))
        #expect(!DocumentText.isPacked(String(repeating: "鷺は朝のあいだ浅瀬に立っていた。", count: 200)))
        #expect(!DocumentText.isPacked("a=b(c);"))

        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write(packed, "bundle.js", in: folder)
        try write(prose, "morning.txt", in: folder)
        let model = Counting()
        let index = SemanticIndex(embedding: model, folder: nil)
        #expect(index.build(roots: [folder]).files == 2)
        #expect(model.read.filter { $0.contains("bundle") }.count == 1)
        #expect(model.read.filter { $0.contains("morning") }.count > 5)
        #expect(names(index.search("the heron")).first == "morning.txt")
    }

    /// A file of source code gives twenty passages at most; writing gives sixty as before, a saved web page
    /// too, a file of rows three.
    @Test func sourceCodeGivesFewerPassagesThanWriting() throws {
        func most(_ name: String) throws -> Int {
            let url = URL(fileURLWithPath: "/shelf/" + name)
            return DocumentText.mostPassages(for: try #require(DocumentText.kind(of: url)), url: url)
        }
        #expect(try ["reader.swift", "page.css", "tool.py"].map(most) == [20, 20, 20])
        #expect(try ["notes.md", "letter.txt", "article.html", "thesis.pdf"].map(most) == [60, 60, 60, 60])
        #expect(try most("rows.csv") == 3)
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let long = (0..<4000).map { "line\($0)" }.joined(separator: " ")
        try write(long, "code/long.swift", in: folder)
        try write(long, "writing/long.txt", in: folder)
        #expect(SemanticIndex(embedding: Counting(), folder: nil).build(roots: [folder.appendingPathComponent("code")]).passages == 20)
        #expect(SemanticIndex(embedding: Counting(), folder: nil).build(roots: [folder.appendingPathComponent("writing")]).passages == 60)
    }

    // MARK: How hard it reads

    /// While the Mac saves power or runs hot, one worker reads and rests as long as it worked; the documents
    /// are read all the same. Otherwise several read at once.
    @Test func gentlyOneWorkerReads() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        for number in 0..<12 { try write("a note about the heron, number \(number)", "note \(number).txt", in: folder) }
        let gentle = Counting(takes: 0.02)
        let index = SemanticIndex(embedding: gentle, folder: nil)
        index.pace = { .gentle }
        let started = Date()
        let built = index.build(roots: [folder], workers: 4)
        #expect(built.files == 12 && gentle.most == 1)
        // (Twelve passages of a fiftieth of a second each, and as long again resting.)
        #expect(Date().timeIntervalSince(started) >= 0.4)
        // At the full pace several workers are in the model at once: each of these passages waits there
        // until it is let go, and it is let go once a second one has come in.
        let held = try scratch()
        defer { try? FileManager.default.removeItem(at: held) }
        for number in 0..<4 { try write("hold this note about the kettle, number \(number)", "held \(number).txt", in: held) }
        let full = Counting()
        let other = SemanticIndex(embedding: full, folder: nil)
        other.pace = { .full }
        let done = DispatchSemaphore(value: 0)
        let files = Counted()
        DispatchQueue.global().async {
            files.set(other.build(roots: [held], workers: 4).files)
            done.signal()
        }
        let patience = Date().addingTimeInterval(30)
        while full.most < 2, Date() < patience { Thread.sleep(forTimeInterval: 0.01) }
        full.release()
        done.wait()
        #expect(full.most > 1 && files.value == 4)
    }

    /// Nothing is read while Explorer holds more memory than a quarter of the Mac's, between four gigabytes
    /// and twelve.
    @Test func readingStopsWhereExplorerHoldsTooMuchMemory() {
        let gigabyte: UInt64 = 1 << 30
        #expect(SemanticIndex.mostHeld(ofMemory: 8 * gigabyte) == 4 * gigabyte)
        #expect(SemanticIndex.mostHeld(ofMemory: 16 * gigabyte) == 4 * gigabyte)
        #expect(SemanticIndex.mostHeld(ofMemory: 32 * gigabyte) == 8 * gigabyte)
        #expect(SemanticIndex.mostHeld(ofMemory: 128 * gigabyte) == 12 * gigabyte)
        // The program these tests run in holds far less, and the system says how much.
        #expect((SemanticIndex.held ?? 0) > 1_000_000 && !SemanticIndex.holdsTooMuch)
        #expect(SemanticIndex.paceNow != .wait || ProcessInfo.processInfo.thermalState == .critical)
    }

    /// A part of a model that would not load is left alone for a while, not asked for again at once.
    @Test func aPartThatWouldNotLoadRestsBeforeItIsAskedForAgain() {
        var failed = FailedLoads()
        #expect(!failed.rests("vision_280", at: 100))
        failed.note("vision_280", at: 100)
        #expect(failed.rests("vision_280", at: 101) && failed.rests("vision_280", at: 100 + failed.rest - 1))
        #expect(!failed.rests("vision_280", at: 100 + failed.rest) && !failed.rests("embed_64", at: 101))
        failed.forget("vision_280")
        #expect(!failed.rests("vision_280", at: 101))
    }

    /// A number set on one thread and read on another.
    private final class Counted: @unchecked Sendable {
        private let lock = NSLock()
        private var number = 0
        var value: Int { lock.withLock { number } }
        func set(_ value: Int) { lock.withLock { number = value } }
    }

    /// The search service reads with every worker while someone waits for a build they asked for (their
    /// window shows how far it is), and with one when it brings itself up to date behind everything else.
    @Test func byItselfTheServiceReadsQuietly() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        func service(over name: String, _ model: Counting, saying words: String = "a note about the heron") throws -> LiveSemanticSearch {
            let docs = folder.appendingPathComponent(name, isDirectory: true)
            for number in 0..<12 { try write("\(words), number \(number)", "note \(number).txt", in: docs) }
            return LiveSemanticSearch(folders: [docs], store: folder.appendingPathComponent(name + "-store", isDirectory: true), models: nil, download: nil,
                                      modelIn: { _ in nil }, fallback: { model }, transcriber: nil)
        }
        let alone = Counting(takes: 0.03)
        let quiet = try service(over: "alone", alone)
        await quiet.update()
        let byItself = await quiet.status()
        #expect(byItself.files == 12 && alone.most == 1)
        // A build someone asked for is read by several workers at once: each passage waits in the model
        // until it is let go, and it is let go once a second one has come in. (Unless this Mac is saving
        // power or running hot right now: then one worker reads whoever waits.)
        let watched = Counting()
        let asked = try service(over: "watched", watched, saying: "hold this note about the heron")
        async let askedFor = asked.build(fresh: false) { _ in }
        let hurried = SemanticIndex.paceNow == .full
        let patience = Date().addingTimeInterval(30)
        while hurried, watched.most < 2, Date() < patience { try await Task.sleep(for: .milliseconds(10)) }
        watched.release()
        #expect(await askedFor.files == 12)
        if hurried { #expect(watched.most > 1) }
    }

    /// When the Mac has to cool down nothing is read, and nothing is lost: a file that has changed is still
    /// found by what was read of it before, a new one waits, and the next look that may read reads both.
    /// (A changed file that a build did not get to used to go from the index until a later build read it.)
    @Test func whatABuildDidNotGetToStaysAsItWas() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = folder.appendingPathComponent("store", isDirectory: true)
        let shelf = folder.appendingPathComponent("shelf", isDirectory: true)
        try write("the heron on the marsh", "bird.txt", in: shelf, daysOld: 3)
        try write("the kettle on the stove", "kitchen.txt", in: shelf, daysOld: 2)
        let model = Counting()
        let paced = Paced()
        let index = SemanticIndex(embedding: model, folder: store)
        index.pace = { paced.pace }
        #expect(index.build(roots: [shelf]).files == 2)
        let before = model.read.count
        // The bird's note is written anew and a third note arrives, while the Mac has to cool down.
        paced.pace = .wait
        try write("the tulips in the garden", "bird.txt", in: shelf)
        try write("a new note about the kettle", "new.txt", in: shelf)
        let waited = index.build(roots: [shelf])
        #expect(waited.files == 2 && waited.filesFound == 2 && waited.filesRead == 0 && model.read.count == before)
        #expect(names(index.search("the heron")).first == "bird.txt")
        // As it was kept, too: taken up anew, the note is still there, and still to be read.
        let later = SemanticIndex(embedding: Counting(), folder: store)
        #expect(later.load() && later.status.files == 2)
        #expect(names(later.search("the heron")).first == "bird.txt")
        // It may read again.
        paced.pace = .full
        let read = index.build(roots: [shelf])
        #expect(read.files == 3 && read.filesRead == 2)
        #expect(names(index.search("the tulips")).first == "bird.txt")
        #expect((index.search("the heron").first?.score ?? 1) < 0.01)
        #expect(index.build(roots: [shelf]).filesFound == 0)
    }

    // MARK: Keeping as it goes

    /// What a build has read is kept on the disk while it still runs: a program ended in the middle of a
    /// long build takes up from there, and does not start again from nothing.
    @Test func whatIsReadIsKeptWhileTheBuildRuns() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = folder.appendingPathComponent("store", isDirectory: true)
        let shelf = folder.appendingPathComponent("shelf", isDirectory: true)
        try write("the heron on the marsh", "first.txt", in: shelf)
        try write("hold the kettle", "second.txt", in: shelf, daysOld: 2)
        let model = Counting()
        let index = SemanticIndex(embedding: model, folder: store)
        index.keepsEvery = 0
        index.pace = { .full }
        index.lastOpened = { _ in [:] }
        async let done = offTheTaskThreads { index.build(roots: [shelf], workers: 1, searchableAfter: 0) }
        // The second note is held at the model; the first is read, and kept.
        let kept = await waitUntil { FileManager.default.fileExists(atPath: store.appendingPathComponent(IndexLedger.fileName).path) }
        #expect(kept && index.status.isBuilding)
        let other = SemanticIndex(embedding: Counting(), folder: store)
        #expect(other.load() && other.status.files == 1)
        #expect(names(other.search("the heron")).first == "first.txt")
        model.release()
        #expect(await done.files == 2)
        // Taken up from what was kept at the end, nothing is read again.
        let last = SemanticIndex(embedding: Counting(), folder: store)
        #expect(last.load() && last.status.files == 2 && last.build(roots: [shelf]).filesFound == 0)
    }

    /// With more documents than the index takes, a look that finds every chosen document as it was ends
    /// there, as it does when there are fewer: nothing is read and what the index holds is not made anew.
    @Test func aLookOverMoreDocumentsThanTheIndexTakesEndsWhenNothingChanged() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        for (number, age) in [(1, 1.0), (2, 2.0), (3, 3.0)] { try write("a note about the heron, number \(number)", "note \(number).txt", in: folder, daysOld: age) }
        let model = Counting()
        let index = SemanticIndex(embedding: model, folder: nil)
        index.lastOpened = { _ in [:] }
        let first = index.build(roots: [folder], maxDocuments: 2)
        #expect(first.files == 2 && first.filesLeftOut == 1)
        let read = model.read.count
        let again = index.build(roots: [folder], maxDocuments: 2)
        #expect(again.files == 2 && again.filesFound == 0 && again.filesLeftOut == 1 && again.revision == first.revision && model.read.count == read)
        #expect(Set(names(index.search("the heron", holdingBackAlike: nil))) == ["note 1.txt", "note 2.txt"])
    }

    /// With more files than the index takes, what people write is chosen before source code and files of
    /// rows, however recently those were changed; with room for everything, the most recent is read first
    /// whatever it is.
    @Test func whereThereIsNoRoomForEverythingCodeGivesWayToWriting() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write("func heron() {}", "repo/reader.swift", in: folder, daysOld: 0.01)
        try write("let kettle = 1", "repo/tool.py", in: folder, daysOld: 0.02)
        try write("tulips,7", "repo/rows.csv", in: folder, daysOld: 0.03)
        try write("a letter about the heron", "letter.txt", in: folder, daysOld: 40)
        try write("a note about the kettle", "note.md", in: folder, daysOld: 50)
        func held(_ index: SemanticIndex) -> [String] { names(index.search("anything", limit: 10, holdingBackAlike: nil)).sorted() }
        let tight = SemanticIndex(embedding: Counting(), folder: nil)
        tight.lastOpened = { _ in [:] }
        let built = tight.build(roots: [folder], maxDocuments: 3)
        #expect(built.files == 3 && built.filesLeftOut == 2 && held(tight) == ["letter.txt", "note.md", "reader.swift"])
        // Another look chooses the same, and reads nothing.
        #expect(tight.build(roots: [folder], maxDocuments: 3).filesFound == 0)
        // Room for all: the most recent first.
        let model = Counting()
        let roomy = SemanticIndex(embedding: model, folder: nil)
        roomy.lastOpened = { _ in [:] }
        #expect(roomy.build(roots: [folder], workers: 1).files == 5)
        #expect(model.read.first?.contains("reader") == true && model.read.last?.contains("note") == true)
    }

    // MARK: What is worth a look

    /// A change is worth looking at the folders again when the index could read what changed: not inside a
    /// folder it passes over, and not a file of a kind it does not read.
    @Test func onlyWhatTheIndexCouldReadIsWorthALook() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        func matters(_ path: String) -> Bool { TreeWatcher.matters(folder.appendingPathComponent(path).path, under: [folder]) }
        try write("made by a compiler", "tool/main.o", in: folder)
        try write("a note", "Trip.2025/plan.txt", in: folder)
        #expect(matters("notes.md") && matters("Taxes/2026/return.pdf") && matters("Taxes") && matters("tool/reader.swift"))
        #expect(!matters(".DS_Store") && !matters(".git/HEAD") && !matters("site/node_modules/pkg/index.js") && !matters("app/build/notes.txt"))
        // A file of no kind that is read; a folder with a dot in its name is no such file; and what is gone
        // may have been a folder.
        #expect(!matters("tool/main.o"))
        #expect(matters("Trip.2025") && matters("Trip.2025/plan.txt"))
        #expect(matters("gone.xyz"))
    }
}
