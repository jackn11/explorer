import Foundation
import Testing
@testable import ExplorerSystem

/// Search by meaning (the experiment of 2026-11-26): how text is cut up and read, and the index over a
/// scratch folder with a stand-in for Apple's model. Nothing of the user's is read.
@Suite struct SemanticIndexTests {
    /// A stand-in model: a text's vector counts how often each of a few known words is in it, on top of
    /// something every text has (as a general model's vectors have much in common). A passage may cost 40
    /// words.
    private struct WordCounts: TextEmbedding {
        static let words = ["choir", "rehearsal", "sourdough", "oven", "heron", "marsh", "puncture", "tyre", "pencil", "tulips"]
        var name: String { "word-counts" }
        var dimension: Int { Self.words.count }
        var needsCentring: Bool { true }
        var closeScore: Float? { 0.5 }
        var passageBudget: Int { 40 }
        func cost(of text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }
        func vector(for text: String, isQuery: Bool) -> [Float]? {
            let found = text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
            guard !found.isEmpty else { return nil }
            return Self.words.map { word in 5 + Float(found.filter { $0 == word }.count) }
        }
    }

    /// Counts how often something was asked, from any thread.
    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = 0
        var count: Int { lock.withLock { asked } }
        func note() { lock.withLock { asked += 1 } }
    }

    /// With more documents than the index takes, which of them it keeps goes by when each was last opened: a
    /// look that finds nothing changed still asks Spotlight, and keeps the same ones.
    @Test func withMoreDocumentsThanItTakesALookStillAsksWhichWereOpenedLast() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let docs = folder.appendingPathComponent("shelf", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        for name in ["choir.txt", "heron.txt", "oven.txt"] { try "notes on the \(name)".write(to: docs.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let index = SemanticIndex(embedding: WordCounts(), folder: nil)
        let asking = Asked()
        let newest = docs.appendingPathComponent("oven.txt").path
        index.lastOpened = { _ in
            asking.note()
            return [newest: Date().timeIntervalSinceReferenceDate + 1000]
        }
        let first = index.build(roots: [docs], maxDocuments: 2)
        #expect(first.files == 2 && first.filesLeftOut == 1 && asking.count == 1)
        let again = index.build(roots: [docs], maxDocuments: 2)
        #expect(again.files == 2 && again.filesLeftOut == 1 && again.revision == first.revision)
        #expect(asking.count == 2)
    }

    private func scratch() throws -> URL {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func textIsCutIntoPassagesTheModelCanReadWhole() {
        let words = (1...320).map { "bead\($0)" }.joined(separator: " ")
        func count(_ text: String) -> Int { text.split(separator: " ").count }
        let passages = TextChunker.passages(of: words, budget: 150, cost: count)
        #expect(passages.map(count) == [150, 150, 20])
        #expect(passages[0].hasPrefix("bead1 bead2") && passages[1].hasPrefix("bead151"))
        // With an overlap each passage starts with the end of the one before.
        let lapped = TextChunker.passages(of: words, budget: 150, overlap: 30, cost: count)
        #expect(lapped.map(count) == [150, 150, 80])
        #expect(lapped[1].hasPrefix("bead121 ") && lapped[2].hasPrefix("bead241 "))
        // A measure that is not a word each (a model's pieces): a passage is made shorter until it fits.
        let costly = TextChunker.passages(of: words, budget: 150, cost: { count($0) * 2 })
        #expect(costly.allSatisfy { count($0) * 2 <= 150 })
        #expect(costly.count >= 4)
        #expect(costly.joined(separator: " ").split(separator: " ").count == 320)
        // A tail of a few words is dropped; a short text is still one passage; no more than the limit.
        #expect(TextChunker.passages(of: (1...152).map { "b\($0)" }.joined(separator: " "), budget: 150, cost: count).count == 1)
        #expect(TextChunker.passages(of: "red kite overhead", budget: 150, cost: count) == ["red kite overhead"])
        #expect(TextChunker.passages(of: "  \n ", budget: 150, cost: count).isEmpty)
        #expect(TextChunker.passages(of: words, budget: 10, limit: 4, cost: count).count == 4)
    }

    /// What stands in front of a file's passages: the folders from the indexed folder down, and the name.
    @Test func aFilesFoldersAndNameStandInFrontOfItsPassages() {
        let root = URL(fileURLWithPath: "/fixtures/Pantry Shelf", isDirectory: true)
        let file = URL(fileURLWithPath: "/fixtures/Pantry Shelf/loaves/rye/Sourdough_starter-v2.pdf")
        #expect(SemanticIndex.header(for: file, under: [root]) == "Pantry Shelf / loaves / rye / Sourdough starter v2")
        #expect(SemanticIndex.header(for: URL(fileURLWithPath: "/fixtures/Pantry Shelf/flour.txt"), under: [root]) == "Pantry Shelf / flour")
        // A file outside every indexed folder: its own folder and its name.
        #expect(SemanticIndex.header(for: URL(fileURLWithPath: "/outside/tin/list.md"), under: [root]) == "tin / list")
    }

    /// A stand-in model that answers nothing until it is let go, and counts what it is asked.
    private final class HeldCounts: TextEmbedding, @unchecked Sendable {
        private let lock = NSCondition()
        private var asked = 0
        private var free = false
        var calls: Int { lock.withLock { asked } }
        func letGo() {
            lock.withLock { free = true }
            lock.broadcast()
        }
        var name: String { "slow-counts" }
        var dimension: Int { 3 }
        var needsCentring: Bool { false }
        var closeScore: Float? { nil }
        var passageBudget: Int { 40 }
        func cost(of text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }
        func vector(for text: String, isQuery: Bool) -> [Float]? {
            lock.lock()
            asked += 1
            while !free { lock.wait() }
            lock.unlock()
            return [1, Float(text.count % 7), 2]
        }
    }

    /// The app's service while a build runs: its state answers at once and says a build is running, a
    /// second ask joins the build that is running in place of starting another, and both hear how far it
    /// is. (Once the state waited behind the build, so a page showed "Nothing indexed yet" for
    /// minutes, and two pages built one after the other.)
    @Test func aBuildThatIsRunningIsReportedAtOnceAndJoinedNotRepeated() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["alto.txt", "bass.txt", "tenor.txt", "treble.txt"] { try "sheet music for the \(name) part".write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let model = HeldCounts()
        let service = LiveSemanticSearch(folders: [folder], index: SemanticIndex(embedding: model, folder: nil))
        #expect(await service.status().passages == 0)
        let heard = HeardCount()
        async let first = service.build(fresh: false) { _ in }
        // The build runs and stays at its first passages until the model is let go. (It says it is building
        // before it has listed the folder: wait for the files it found, not only for the build.)
        func foundItsFiles() async -> Bool {
            let status = await service.status()
            return status.isBuilding && status.filesFound == 4
        }
        var waited = 0
        while !(await foundItsFiles()), waited < 2000 {
            try await Task.sleep(for: .milliseconds(5))
            waited += 1
        }
        let asked = Date()
        let during = await service.status()
        #expect(during.isBuilding && during.filesFound == 4)
        #expect(Date().timeIntervalSince(asked) < 0.5)
        async let second = service.build(fresh: false) { _ in heard.add() }
        waited = 0
        while service.listenerCount < 2, waited < 2000 {
            try await Task.sleep(for: .milliseconds(5))
            waited += 1
        }
        #expect(service.listenerCount == 2)
        model.letGo()
        let (one, two) = await (first, second)
        #expect(one.passages == 4 && two.passages == 4 && !two.isBuilding)
        // One build: four files, a passage each.
        #expect(model.calls == 4)
        #expect(heard.count >= 1)
        // Asked again when no build runs: nothing has changed, so nothing is read; asked for everything
        // anew, everything is.
        let same = await service.build(fresh: false) { _ in }
        #expect(same.passages == 4 && model.calls == 4)
        let again = await service.build(fresh: true) { _ in }
        #expect(again.passages == 4 && model.calls == 8)
        #expect(await service.search("music", limit: 3).count == 3)
    }

    /// Bringing the index up to date reads only what is new or has changed, takes out what is gone, and
    /// leaves the rest as it is, also across launches.
    @Test func onlyWhatIsNewOrChangedIsReadAgain() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let docs = folder.appendingPathComponent("shelf", isDirectory: true)
        let store = folder.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        for name in ["fern.txt", "ivy.txt", "moss.txt"] { try "watering times for the \(name)".write(to: docs.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let model = HeldCounts()
        model.letGo()
        let index = SemanticIndex(embedding: model, folder: store)
        // (How often Spotlight is asked when each file was last opened.)
        let asking = Asked()
        index.lastOpened = { _ in
            asking.note()
            return [:]
        }
        let first = await index.built(roots: [docs])
        #expect(first.files == 3 && first.passages == 3 && model.calls == 3 && !first.changedOnly)
        #expect(asking.count == 1)
        // Nothing changed: nothing is read, and the index is as it was. The walk told, so Spotlight was not
        // asked: its answer only orders what is to be read.
        let heardSame = HeardStatuses()
        let same = await index.built(roots: [docs]) { heardSame.add($0) }
        #expect(same.files == 3 && same.passages == 3 && same.seconds == first.seconds && !same.isBuilding && !same.changedOnly && model.calls == 3)
        #expect(same.revision == first.revision && same.filesFound == 0 && same.filesLeftOut == 0)
        #expect(asking.count == 1)
        // Whoever listens hears the look begin and end, as before.
        #expect(heardSame.all.first?.isBuilding == true && heardSame.all.last == same)
        // One file changed, one new, one gone.
        try "the ivy now climbs past the kitchen window and wants a stake".write(to: docs.appendingPathComponent("ivy.txt"), atomically: true, encoding: .utf8)
        try "a palm by the stairs".write(to: docs.appendingPathComponent("palm.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: docs.appendingPathComponent("moss.txt"))
        let heard = HeardStatuses()
        let after = await index.built(roots: [docs]) { heard.add($0) }
        #expect(after.files == 3 && after.passages == 3 && !after.isBuilding && !after.changedOnly)
        #expect(after.revision == first.revision + 1)
        // Something to read: the order comes from Spotlight again.
        #expect(asking.count == 2)
        #expect(model.calls == 5)
        #expect(heard.all.contains { $0.isBuilding && $0.changedOnly && $0.filesFound == 2 })
        // How long reading everything took is kept; it is not the fraction of a second this took.
        #expect(after.seconds == first.seconds)
        let asked = model.calls
        #expect(Set(index.search("leaves", limit: 10).map(\.url.lastPathComponent)) == ["fern.txt", "ivy.txt", "palm.txt"])
        #expect(index.search("leaves", limit: 10).first { $0.url.lastPathComponent == "ivy.txt" }?.snippet == "the ivy now climbs past the kitchen window and wants a stake")
        // A kept index whose numbers do not fit together (a passage of a file that is not there) is not
        // taken up: a damaged file must not bring the search down.
        let kept = store.appendingPathComponent("index.json")
        let whole = try Data(contentsOf: kept)
        var damaged = try #require(try JSONSerialization.jsonObject(with: whole) as? [String: Any])
        damaged["passageFile"] = [0, 1, 7]
        try JSONSerialization.data(withJSONObject: damaged).write(to: kept)
        #expect(!SemanticIndex(embedding: model, folder: store).load())
        try whole.write(to: kept)
        // Across launches: another index over what was kept reads nothing either.
        let later = SemanticIndex(embedding: model, folder: store)
        #expect(later.load())
        let searches = model.calls - asked
        #expect(await later.built(roots: [docs]).files == 3 && model.calls == asked + searches)
        // Asked for everything anew, everything is read.
        #expect(await index.built(roots: [docs], fresh: true).passages == 3 && model.calls == asked + searches + 3)
    }

    /// A document the build's time ran out on is not counted as read: the next build reads it to its end.
    @Test func aDocumentTheTimeRanOutOnIsReadAgain() async throws {
        final class Slow: TextEmbedding, @unchecked Sendable {
            var name: String { "slow" }
            var dimension: Int { 2 }
            var needsCentring: Bool { false }
            var closeScore: Float? { nil }
            var passageBudget: Int { 60 }
            func cost(of text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }
            func vector(for text: String, isQuery: Bool) -> [Float]? {
                Thread.sleep(forTimeInterval: 0.05)
                return [1, Float(text.count % 5)]
            }
        }
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        try (1...200).map { "pebble\($0)" }.joined(separator: " ").write(to: folder.appendingPathComponent("stones.txt"), atomically: true, encoding: .utf8)
        let index = SemanticIndex(embedding: Slow(), folder: nil)
        let passaging = SemanticIndex.Passaging(mostWords: 20, overlap: 0)
        // Ten passages of a twentieth of a second each, and an eighth of a second to read them in.
        let first = await index.built(roots: [folder], budget: 0.125, workers: 1, passaging: passaging)
        #expect(first.passages < 10)
        // With time enough the file is read whole, though neither its size nor its date has changed.
        let second = await index.built(roots: [folder], workers: 1, passaging: passaging)
        #expect(second.files == 1 && second.passages == 10)
        // And once it is read whole it counts as unchanged.
        let heard = HeardStatuses()
        #expect(await index.built(roots: [folder], workers: 1, passaging: passaging) { heard.add($0) }.passages == 10)
        #expect(!heard.all.contains { $0.filesFound > 0 })
    }

    /// Files that say nearly the same are not listed one after the other: the look-alike goes to the end.
    @Test func aFileThatSaysNearlyTheSameAsOneListedIsHeldBack() async throws {
        struct Chosen: TextEmbedding {
            var name: String { "chosen" }
            var dimension: Int { 3 }
            var needsCentring: Bool { false }
            var closeScore: Float? { nil }
            var passageBudget: Int { 40 }
            func cost(of text: String) -> Int { 1 }
            func vector(for text: String, isQuery: Bool) -> [Float]? {
                if isQuery { return [1, 0, 0.2] }
                if text.contains("copy") { return [0.99, 0.14, 0] }
                return text.contains("songbook") ? [1, 0, 0] : [0.6, 0, 0.8]
            }
        }
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["songbook.txt", "songbook copy.txt", "tide table.txt"] { try "lyrics".write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let index = SemanticIndex(embedding: Chosen(), folder: nil)
        await index.built(roots: [folder])
        #expect(index.search("pick a book", limit: 10, holdingBackAlike: nil).map(\.url.lastPathComponent) == ["songbook.txt", "songbook copy.txt", "tide table.txt"])
        #expect(index.search("pick a book", limit: 10).map(\.url.lastPathComponent) == ["songbook.txt", "tide table.txt", "songbook copy.txt"])
    }

    /// Typing a file's name, or part of it, brings that file first, before files that only talk about
    /// those words (someone typed the name of a guide, and a club bulletin that mentions the guide stood
    /// before it).
    @Test func aFileNamedByWhatIsTypedComesFirst() async throws {
        #expect(SemanticIndex.words(ofName: "rose pruning guide") == ["rose", "pruning", "guide"])
        #expect(SemanticIndex.words(ofName: "Coin_Swap-Flyer.2027") == ["coin", "swap", "flyer", "2027"])
        #expect(SemanticIndex.words(ofName: "BirdLogMay v3") == ["bird", "log", "may", "v", "3"])
        #expect(SemanticIndex.words(ofName: " · ") == [])
        func share(_ name: String, _ ending: String, _ typed: String) -> Float? {
            SemanticIndex.share(ofName: SemanticIndex.words(ofName: name), ending: ending, typed: SemanticIndex.words(ofName: typed))
        }
        #expect(share("rose pruning guide", "key", "pruning guide") == Float(2) / 3)
        #expect(share("rose pruning guide", "key", "Rose Pruning Guide.key") == 1)
        // The start of a word names it, from three letters on; a word that is not in the name spoils it.
        #expect(share("rose pruning guide", "key", "ros pru") == Float(2) / 3)
        #expect(share("rose pruning guide", "key", "pr gu") == nil)
        #expect(share("rose pruning guide", "key", "the pruning guide") == nil)
        // The ending alone names nothing.
        #expect(share("rose pruning guide", "key", "key") == nil)
        #expect(share("checklist", "pdf", "checklist.pdf") == 1)

        // A stand-in model for which the bulletin is always the closest.
        struct BulletinFirst: TextEmbedding {
            var name: String { "bulletin-first" }
            var dimension: Int { 2 }
            var needsCentring: Bool { false }
            var closeScore: Float? { nil }
            var passageBudget: Int { 40 }
            func cost(of text: String) -> Int { 1 }
            func vector(for text: String, isQuery: Bool) -> [Float]? {
                if isQuery { return [1, 0] }
                if text.contains("bulletin") { return [1, 0.1] }
                if text.contains("jottings") { return [0.7, 0.7] }
                return text.contains("draft") ? [0.1, 1] : [0.2, 1]
            }
        }
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["bulletin.html", "rose pruning guide.txt", "draft pruning guide v1.txt", "jottings.txt"] {
            try "<p>pruning tips for every season</p>".write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let index = SemanticIndex(embedding: BulletinFirst(), folder: nil)
        await index.built(roots: [folder])
        func found(_ query: String, namesFirst: Bool = true) -> [String] {
            index.search(query, limit: 10, namesFirst: namesFirst).map { ($0.byName ? "*" : "") + $0.url.lastPathComponent }
        }
        // By closeness alone the bulletin is first; with names counted, the files named come first, the one
        // whose name is most fully typed before the other.
        #expect(found("pruning guide", namesFirst: false).first == "bulletin.html")
        #expect(found("pruning guide") == ["*rose pruning guide.txt", "*draft pruning guide v1.txt", "bulletin.html", "jottings.txt"])
        #expect(found("draft pruning guide").first == "*draft pruning guide v1.txt")
        #expect(found("JOTTINGS.txt") == ["*jottings.txt", "bulletin.html", "rose pruning guide.txt", "draft pruning guide v1.txt"])
        // What names no file is found by closeness, as before.
        #expect(found("when should bushes be trimmed") == ["bulletin.html", "jottings.txt", "rose pruning guide.txt", "draft pruning guide v1.txt"])
    }

    private final class HeardStatuses: @unchecked Sendable {
        private let lock = NSLock()
        private var heard: [SemanticIndexStatus] = []
        var all: [SemanticIndexStatus] { lock.withLock { heard } }
        func add(_ status: SemanticIndexStatus) { lock.withLock { heard.append(status) } }
    }

    private final class HeardCount: @unchecked Sendable {
        private let lock = NSLock()
        private var heard = 0
        var count: Int { lock.withLock { heard } }
        func add() { lock.withLock { heard += 1 } }
    }

    /// The model's own tokenizer, with a vocabulary of a few pieces: BERT's rules.
    @Test func wordsAreCutIntoTheModelsPieces() throws {
        let vocabulary = ["[PAD]", "[UNK]", "[CLS]", "[SEP]", "choir", "sing", "##er", "##s", ",", ".", "-", "puree", "2031", "our", "re", "##tuned", "中"]
        let tokenizer = try #require(WordPieceTokenizer(vocabulary: vocabulary, lowercases: true))
        func ids(_ text: String) -> [Int32] { Array(tokenizer.encode(text, most: 64).dropFirst().dropLast()) }
        // Lower case, accents off, punctuation apart, the longest pieces first.
        #expect(ids("Choir Singers, 2031.") == [4, 5, 6, 7, 8, 12, 9])
        #expect(ids("Purée") == [11])
        #expect(ids("choir-singer") == [4, 10, 5, 6])
        // A word that cannot be spelt is unknown as a whole; control characters and odd spaces vanish.
        #expect(ids("our qzx retuned") == [13, 1, 14, 15])
        #expect(ids("our\u{0}\u{200B} choir\u{00A0}\tsinger\n") == [13, 4, 5, 6])
        // The model's own marks written out in a text are single pieces, as the original takes them.
        #expect(ids("our [CLS] choir [SEP]") == [13, 2, 4, 3])
        // A Chinese character is a piece of its own.
        #expect(ids("our中choir") == [13, 16, 4])
        #expect(ids(String(repeating: "z", count: 101)) == [1])
        // A passage opens and closes with the model's two pieces and is cut to the most it may have.
        #expect(tokenizer.encode("choir", most: 64) == [2, 4, 3])
        #expect(tokenizer.encode("our our our our our", most: 4) == [2, 13, 13, 3])
        #expect(tokenizer.count("Choir Singers, 2031.") == 7)
        #expect(WordPieceTokenizer(vocabulary: ["choir"], lowercases: true) == nil)
    }

    @Test func aWebPageIsReadWithoutItsScriptsStylesAndTags() {
        let page = "<html><head><title>Hikes</title><style>h1 { color: green }</style></head><body><script>var unseen = 2;</script>"
            + "<p>Trail <b>map</b> &amp; compass</p><!-- aside --></body></html>"
        let words = DocumentText.plainText(fromHTML: page).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        // The title first, then the page's own words.
        #expect(words == ["Hikes", "Trail", "map", "&", "compass"])
    }

    /// A page that shows nothing until its scripts have run: what the scripts say in plain language is its
    /// text (comments and strings that read like sentences), and their code is not.
    @Test func aPageBuiltByItsScriptsGivesWhatTheScriptsSay() {
        let script = """
        /* A walking tour: the guide leads the group along a marked trail. */
        // Written up from a field diary for the club folder
        window.TRAILS = { "t1": { "title": "How many birds nested by the pond this spring?", "code": "TR-31" },
          'aside': 'The ducks weren\\u2019t back until the ice had melted', id: "z9y8x7w6v5u4t3s2r1" };
        const row = (name) => `<span class="y">${name}</span> herons were seen near the reeds at dawn`;
        const twice = "How many birds nested by the pond this spring?";
        var q=m=>{for(const n in m)if(n.endsWith('aria-and-other-bits'))return"y"+n.trim().toUpperCase()};
        let link = "https://example.org/p/q/r/s/t/u/v?m=3&n=4";
        \(String(repeating: "let pad = 0; ", count: 50))
        /* Bundled code below is released under the MIT license by its authors */
        """
        let said = DocumentText.sentences(inScript: script)
        #expect(said == [
            "A walking tour: the guide leads the group along a marked trail.",
            "Written up from a field diary for the club folder",
            "How many birds nested by the pond this spring?",
            "The ducks weren’t back until the ice had melted",
            "herons were seen near the reeds at dawn",
        ])
        // A library (a script that opens with a licence notice) is not read at all.
        #expect(DocumentText.sentences(inScript: "/** @license glyphs v2, ISC */\nthrow new Error(\"glyph label was missing from the given table\")").isEmpty)
        #expect(DocumentText.readsLikeASentence("Wild garlic grows along shady riverbanks"))
        #expect(!DocumentText.readsLikeASentence("red green blue"))
        #expect(!DocumentText.readsLikeASentence("{n=p.count>1;break}p.count===1?p+=q.toUpperCase():p-=n"))
        // Only a page with next to no words of its own is read this way.
        let built = "<html><head><title>Trails</title></head><body><div id=\"root\"></div><script>\(script)</script></body></html>"
        let text = DocumentText.plainText(fromHTML: built)
        #expect(text.contains("Trails") && text.contains("How many birds nested by the pond this spring?") && !text.contains("endsWith"))
        let written = "<html><body><p>" + (1...60).map { "leaf\($0)" }.joined(separator: " ") + "</p><script>\(script)</script></body></html>"
        #expect(!DocumentText.plainText(fromHTML: written).contains("How many birds"))
    }

    @Test func theDocumentsOfAFolderAreFoundAndSearchedByCloseness() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let docs = folder.appendingPathComponent("shelf", isDirectory: true)
        try FileManager.default.createDirectory(at: docs.appendingPathComponent("kitchen"), withIntermediateDirectories: true)
        try "The choir meets on Tuesday: rehearsal starts at seven. After the rehearsal the choir sings one hymn.".write(
            to: docs.appendingPathComponent("choir.txt"), atomically: true, encoding: .utf8)
        try "Loaf 7: the oven must be hot before the sourdough goes in. A cold oven leaves the sourdough flat.".write(
            to: docs.appendingPathComponent("kitchen/bakery.md"), atomically: true, encoding: .utf8)
        try "<p>A heron stood in the reeds by the marsh, and later the heron left the marsh at noon.</p>".write(
            to: docs.appendingPathComponent("birds.html"), atomically: true, encoding: .utf8)
        try "just loose bytes".write(to: docs.appendingPathComponent("spokes.bin"), atomically: true, encoding: .utf8)
        try "spare tube in case of a tyre puncture".write(to: docs.appendingPathComponent(".spare.txt"), atomically: true, encoding: .utf8)
        // A document that gives no text (here an empty page) is still indexed, by its name and its place.
        try "<html><script>let petals = 5</script></html>".write(to: docs.appendingPathComponent("tulips in pencil.html"), atomically: true, encoding: .utf8)
        #expect(DocumentText.documents(under: [docs]).map(\.lastPathComponent) == ["birds.html", "choir.txt", "bakery.md", "tulips in pencil.html"])

        let store = folder.appendingPathComponent("index", isDirectory: true)
        let index = SemanticIndex(embedding: WordCounts(), folder: store)
        let done = await index.built(roots: [docs], budget: 30, workers: 2)
        #expect(done.files == 4 && done.passages == 4 && !done.isBuilding)
        #expect(done.filesFound == 4 && done.filesRead == 4)
        #expect(done.model == "word-counts" && done.closeScore == 0.5)

        let choir = index.search("choir rehearsal time", limit: 5)
        #expect(choir.first?.url.lastPathComponent == "choir.txt")
        #expect(choir.first?.snippet.hasPrefix("The choir meets on Tuesday") == true)
        #expect((choir.first?.score ?? 0) > (choir.dropFirst().first?.score ?? 1))
        #expect(index.search("hot oven for sourdough", limit: 5).first?.url.lastPathComponent == "bakery.md")
        #expect(index.search("heron marsh", limit: 1).map(\.url.lastPathComponent) == ["birds.html"])
        // Found by its name alone: it has no text.
        let drawing = index.search("tulips pencil", limit: 5)
        #expect(drawing.first?.url.lastPathComponent == "tulips in pencil.html")
        #expect(drawing.first?.snippet == "")
        #expect(index.search("   ", limit: 5).isEmpty)

        // Kept on disk: another index over the same store finds the same without reading the documents.
        let again = SemanticIndex(embedding: WordCounts(), folder: store)
        #expect(again.load())
        #expect(again.status.files == 4 && again.status.passages == 4)
        #expect(again.search("choir rehearsal time", limit: 5).first?.url.lastPathComponent == "choir.txt")
        // An index made with another model's vectors is not taken up.
        struct Wider: TextEmbedding {
            var name: String { "wider" }
            var dimension: Int { 11 }
            var needsCentring: Bool { false }
            var closeScore: Float? { nil }
            var passageBudget: Int { 40 }
            func cost(of text: String) -> Int { 1 }
            func vector(for text: String, isQuery: Bool) -> [Float]? { [Float](repeating: 1, count: 11) }
        }
        #expect(!SemanticIndex(embedding: Wider(), folder: store).load())
    }
}
