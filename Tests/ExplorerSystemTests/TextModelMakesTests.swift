import Foundation
import Testing
@testable import ExplorerSystem

/// The search model in its two makes: one function to a length (read on the neural engine) and one function
/// for all lengths (read on the processor), and how a Mac that holds the first gets the second.
@Suite struct TextModelMakesTests {
    // MARK: A Mac that holds the earlier make

    /// A stand-in for the model in one of its makes: the same name and the same vectors either way.
    private final class Make: TextEmbedding, @unchecked Sendable {
        let name = "one-model"
        let dimension = 3
        let needsCentring = false
        let closeScore: Float? = 0.5
        let passageBudget = 40
        let better: Bool
        private let lock = NSLock()
        private var counted = (passages: 0, questions: 0)

        init(better: Bool) { self.better = better }

        var passages: Int { lock.withLock { counted.passages } }
        var questions: Int { lock.withLock { counted.questions } }

        func cost(of text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }

        func vector(for text: String, isQuery: Bool) -> [Float]? {
            lock.withLock { if isQuery { counted.questions += 1 } else { counted.passages += 1 } }
            let words = Set(text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
            return [words.contains("heron") ? 1 : 0, words.contains("kettle") ? 1 : 0, 0.1]
        }
    }

    /// A stand-in for the fetch: brings the better make, or fails (the connection, or what came is no model).
    private final class Fetch: SemanticModelFetching, @unchecked Sendable {
        private let lock = NSLock()
        private var state = (tries: 0, came: false, fails: false)
        private let failure: SemanticModelDownload.Failure

        init(fails: Bool, with failure: SemanticModelDownload.Failure = .download("no connection")) {
            state.fails = fails
            self.failure = failure
        }

        var tries: Int { lock.withLock { state.tries } }
        var came: Bool { lock.withLock { state.came } }
        func mend() { lock.withLock { state.fails = false } }

        func install(into models: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
            let fails = lock.withLock { () -> Bool in
                state.tries += 1
                return state.fails
            }
            if fails { throw failure }
            lock.withLock { state.came = true }
        }

        func betters(_ model: any TextEmbedding) -> Bool { (model as? Make)?.better == false }
    }

    private func scratch() throws -> URL {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func service(in folder: URL, _ fetch: Fetch, earlier: Make, better: Make) throws -> LiveSemanticSearch {
        let docs = folder.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        for number in 0..<6 {
            try "a note about the heron by the river, number \(number)".write(to: docs.appendingPathComponent("note \(number).txt"), atomically: true, encoding: .utf8)
        }
        return LiveSemanticSearch(folders: [docs], store: folder.appendingPathComponent("store", isDirectory: true),
                                  models: folder.appendingPathComponent("models", isDirectory: true), download: fetch,
                                  modelIn: { _ in fetch.came ? better : earlier }, fallback: { nil }, transcriber: nil)
    }

    /// Before a test's folder is taken away: the service's own next look is called off (taking the better
    /// make up schedules one a second later), and whatever is on its way is let end. A look that came after
    /// the folder had gone found every document gone, and wrote the emptied index into a folder made anew.
    private func settle(_ service: LiveSemanticSearch) async {
        service.stopWatching()
        _ = await service.build(fresh: false) { _ in }
        service.stopWatching()
    }

    private func wait(upTo seconds: TimeInterval, until met: () async -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if await met() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return await met()
    }

    @Test func aMacWithTheEarlierMakeGetsTheBetterOneAndKeepsItsIndex() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let earlier = Make(better: false), better = Make(better: true), fetch = Fetch(fails: false)
        let service = try service(in: folder, fetch, earlier: earlier, better: better)
        let first = await service.build(fresh: false) { _ in }
        #expect(first.files == 6 && earlier.passages == 6)
        // The better make is fetched behind the build, and searches then go to it.
        let taken = await wait(upTo: 10) {
            _ = await service.search("the heron", limit: 3)
            return better.questions > 0
        }
        #expect(taken && fetch.tries == 1)
        // Nothing was read again for it, and the index is what it was.
        let after = await service.build(fresh: false) { _ in }
        #expect(after.files == 6 && better.passages == 0 && earlier.passages == 6)
        #expect(await service.search("the heron", limit: 3).count == 3)
        // It is not fetched again.
        await service.update()
        #expect(fetch.tries == 1)
        await settle(service)
    }

    @Test func aFetchOfTheBetterMakeThatFailedIsTriedAgainLater() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let earlier = Make(better: false), better = Make(better: true), fetch = Fetch(fails: true)
        let service = try service(in: folder, fetch, earlier: earlier, better: better)
        let first = await service.build(fresh: false) { _ in }
        #expect(first.files == 6)
        #expect(await wait(upTo: 10) { fetch.tries == 1 })
        // Searches go on with the make that is there, and the fetch is left alone for a while.
        #expect(await service.search("the heron", limit: 3).count == 3)
        await service.update()
        #expect(fetch.tries == 1 && better.questions == 0)
        // When that while has passed, the next update by itself tries again.
        service.betterMakeRetry = 0
        fetch.mend()
        await service.update()
        let taken = await wait(upTo: 10) {
            _ = await service.search("the heron", limit: 3)
            return better.questions > 0
        }
        #expect(taken && fetch.tries == 2 && better.passages == 0)
        await settle(service)
    }

    @Test func aBetterMakeThisMacWouldNotTakeIsNotFetchedAgain() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let earlier = Make(better: false), better = Make(better: true), fetch = Fetch(fails: true, with: .unpack)
        let service = try service(in: folder, fetch, earlier: earlier, better: better)
        let first = await service.build(fresh: false) { _ in }
        #expect(first.files == 6)
        #expect(await wait(upTo: 10) { fetch.tries == 1 })
        // What came was no model that loads: however long ago that was, it is not fetched again.
        service.betterMakeRetry = 0
        try await Task.sleep(for: .milliseconds(200))
        await service.update()
        await service.update()
        #expect(fetch.tries == 1 && better.questions == 0)
        #expect(await service.search("the heron", limit: 3).count == 3)
        await settle(service)
    }

    // MARK: The real files

    // These run only when the environment names the files (EXPLORER_TEST_ENGINE_MODEL: the folder of the
    // make for the neural engine; EXPLORER_TEST_PROCESSOR_MODEL: the folder of the make for the processor;
    // EXPLORER_TEST_ENGINE_ZIP: the zip Explorer fetches): the models are not part of the repository.
    private static let engineFolder = ProcessInfo.processInfo.environment["EXPLORER_TEST_ENGINE_MODEL"]
    private static let processorFolder = ProcessInfo.processInfo.environment["EXPLORER_TEST_PROCESSOR_MODEL"]
    private static let engineZip = ProcessInfo.processInfo.environment["EXPLORER_TEST_ENGINE_ZIP"]

    /// Which makes the service was handed, in turn.
    private final class Handed: @unchecked Sendable {
        private let lock = NSLock()
        private var makes: [Bool] = []
        var onEngine: [Bool] { lock.withLock { makes } }
        func note(_ model: CoreMLTextEmbedding?) { lock.withLock { if let model { makes.append(model.runsOnEngine) } } }
    }

    /// A Mac as an earlier Explorer left it: the make for the processor in its models folder and an index
    /// made with it. The zip is fetched (from a folder), its model takes the other's place, searches go on,
    /// and the index is the one that was there.
    @Test(.enabled(if: TextModelMakesTests.engineZip != nil && TextModelMakesTests.processorFolder != nil))
    func theFetchedMakeTakesTheEarlierOnesPlaceAndTheIndexStays() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = FileManager.default
        let zip = URL(fileURLWithPath: try #require(Self.engineZip))
        let earlier = URL(fileURLWithPath: try #require(Self.processorFolder), isDirectory: true)
        let download = SemanticModelDownload.searchModel(url: zip, sha256: try SemanticModelDownload.sha256(of: zip))
        let models = folder.appendingPathComponent("models", isDirectory: true)
        try files.createDirectory(at: models, withIntermediateDirectories: true)
        let place = models.appendingPathComponent(download.name, isDirectory: true)
        try files.copyItem(at: earlier, to: place)
        let docs = folder.appendingPathComponent("docs", isDirectory: true)
        try files.createDirectory(at: docs, withIntermediateDirectories: true)
        let notes = ["trip.txt": "The hotel in Lisbon is booked from the third to the ninth of May.",
                     "boiler.txt": "The boiler was serviced in March and needs a new valve before the winter.",
                     "bread.txt": "Rye flour takes more water than wheat, and the dough is folded, not kneaded.",
                     "society.txt": "The allotment society meets on the first Thursday of the month in the village hall."]
        for (name, text) in notes { try text.write(to: docs.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let handed = Handed()
        let store = folder.appendingPathComponent("store", isDirectory: true)
        let service = LiveSemanticSearch(folders: [docs], store: store, models: models, download: download,
                                         modelIn: { models in
                                             let model = CoreMLTextEmbedding.first(in: models)
                                             handed.note(model)
                                             return model
                                         }, fallback: { nil }, transcriber: nil)
        let first = await service.build(fresh: false) { _ in }
        #expect(first.files == 4 && handed.onEngine == [false])
        #expect(await service.search("where are we staying in Lisbon", limit: 3).first?.url.lastPathComponent == "trip.txt")
        func kept() -> [String: Date] {
            var dates: [String: Date] = [:]
            for name in (try? files.contentsOfDirectory(atPath: store.path)) ?? [] {
                dates[name] = (try? files.attributesOfItem(atPath: store.appendingPathComponent(name).path))?[.modificationDate] as? Date
            }
            return dates
        }
        let before = kept()
        // The zip is fetched behind the build, its model put where the other was, and the service takes it up.
        let started = Date()
        let taken = await wait(upTo: 180) { handed.onEngine.last == true }
        print("the make for the neural engine was in use \(Int(Date().timeIntervalSince(started))) s after the first build")
        #expect(taken)
        #expect(files.fileExists(atPath: place.appendingPathComponent(CoreMLTextEmbedding.compiledForEngine).path))
        #expect(!files.fileExists(atPath: place.appendingPathComponent(CoreMLTextEmbedding.compiledForProcessor).path))
        #expect(((try? files.contentsOfDirectory(atPath: models.path)) ?? []).filter { !$0.hasPrefix(".") } == [download.name])
        let after = await service.build(fresh: false) { _ in }
        #expect(after.files == 4)
        #expect(await service.search("where are we staying in Lisbon", limit: 3).first?.url.lastPathComponent == "trip.txt")
        #expect(await service.search("when is the allotment meeting", limit: 3).first?.url.lastPathComponent == "society.txt")
        // Nothing was read again for it: what is kept of the index is what the first build wrote.
        #expect(kept() == before)
        await settle(service)
    }

    private func closeness(_ a: [Float], _ b: [Float]) -> Float {
        var dot: Float = 0, first: Float = 0, second: Float = 0
        for index in 0..<min(a.count, b.count) {
            dot += a[index] * b[index]
            first += a[index] * a[index]
            second += b[index] * b[index]
        }
        return dot / (first.squareRoot() * second.squareRoot())
    }

    /// What several threads answered, by which asked.
    private final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [Int: [Float]] = [:]
        var all: [Int: [Float]] { lock.withLock { kept } }
        func keep(_ vector: [Float], at index: Int) { lock.withLock { kept[index] = vector } }
    }

    /// Passages of every length the model takes.
    private static let texts: [String] = [
        "The hotel in Lisbon is booked from the third to the ninth of May.",
        String(repeating: "The boiler was serviced in March and needs a new valve before the winter. ", count: 3),
        String(repeating: "Rye flour takes more water than wheat, and the dough is folded, not kneaded. ", count: 6),
        String(repeating: "The allotment society meets on the first Thursday of the month in the village hall. ", count: 12),
        String(repeating: "Minutes of the meeting: the treasurer reported on the summer fair and the roof fund. ", count: 26),
    ]

    @Test(.enabled(if: TextModelMakesTests.engineFolder != nil))
    func theMakeWithAFunctionToALengthReadsPassagesAndQuestions() throws {
        let folder = try #require(Self.engineFolder)
        let model = try #require(CoreMLTextEmbedding(folder: URL(fileURLWithPath: folder, isDirectory: true)))
        #expect(model.runsOnEngine)
        let question = try #require(model.vector(for: "where are we staying in Lisbon", isQuery: true))
        let vectors = try Self.texts.map { try #require(model.vector(for: $0, isQuery: false)) }
        #expect(question.count == model.dimension && vectors.allSatisfy { $0.count == model.dimension })
        // Each passage was of another length, from the shortest function to the longest.
        let sizes = Self.texts.map { model.cost(of: $0) }
        print("pieces in the passages:", sizes)
        #expect(sizes[0] <= 30 && sizes[4] > 256)
        // The passage about the hotel lies closest to the question about it, and clearly so.
        let scores = vectors.map { closeness(question, $0) }
        #expect(scores[0] > 0.5 && scores.dropFirst().allSatisfy { $0 < scores[0] - 0.15 })
        // Asked again, a passage gets the same vector.
        let again = try #require(model.vector(for: Self.texts[2], isQuery: false))
        #expect(closeness(again, vectors[2]) > 0.9999)
        // A longer question takes the next function, which is loaded on the processor when it is first needed.
        let long = "what did the treasurer report about the summer fair and the roof fund at the last meeting of the allotment society in the village hall"
        var started = Date()
        let longer = try #require(model.vector(for: long, isQuery: true))
        let firstTime = Date().timeIntervalSince(started)
        started = Date()
        _ = model.vector(for: long, isQuery: true)
        print(String(format: "a question of about %d pieces: %.0f ms the first time, %.1f ms after", model.cost(of: long) + 12, firstTime * 1000, Date().timeIntervalSince(started) * 1000))
        #expect(closeness(longer, vectors[4]) > closeness(longer, vectors[0]))
        // Passages asked for from several threads at once all get their answers.
        let many = (0..<24).map { Self.texts[$0 % Self.texts.count] }
        let answers = Answers()
        DispatchQueue.concurrentPerform(iterations: many.count) { index in
            if let made = model.vector(for: many[index], isQuery: false) { answers.keep(made, at: index) }
        }
        let got = answers.all
        #expect(got.count == many.count)
        for (index, made) in got { #expect(closeness(made, vectors[index % Self.texts.count]) > 0.9999) }
    }

    /// The two makes are one model: each text gets all but the same vector from both, so an index made
    /// with one is searched with the other as it is, and Explorer's fetch puts the one in the other's place.
    @Test(.enabled(if: TextModelMakesTests.engineFolder != nil && TextModelMakesTests.processorFolder != nil))
    func theTwoMakesGiveTheSameVectors() throws {
        let engineFolder = try #require(Self.engineFolder), processorFolder = try #require(Self.processorFolder)
        let engine = try #require(CoreMLTextEmbedding(folder: URL(fileURLWithPath: engineFolder, isDirectory: true)))
        let processor = try #require(CoreMLTextEmbedding(folder: URL(fileURLWithPath: processorFolder, isDirectory: true)))
        #expect(engine.runsOnEngine && !processor.runsOnEngine)
        #expect(engine.name == processor.name && engine.dimension == processor.dimension && engine.passageBudget == processor.passageBudget)
        #expect(engine.closeScore == processor.closeScore)
        for text in Self.texts {
            let one = try #require(engine.vector(for: text, isQuery: false))
            let other = try #require(processor.vector(for: text, isQuery: false))
            let near = closeness(one, other)
            print(String(format: "the two makes, a passage of %d pieces: %.5f", engine.cost(of: text), near))
            #expect(near > 0.999)
        }
        let one = try #require(engine.vector(for: "where are we staying in Lisbon", isQuery: true))
        let other = try #require(processor.vector(for: "where are we staying in Lisbon", isQuery: true))
        #expect(closeness(one, other) > 0.999)
        #expect(SemanticModelDownload.standard.betters(processor) && !SemanticModelDownload.standard.betters(engine))
    }
}
