import Foundation
import Testing
@testable import ExplorerSystem

/// Exact words beside meaning: which words of a file are kept as they are written (numbers, codes, words the
/// model has no piece of its own for), and how a file that holds the ones asked for stands in the list. A
/// stand-in for the text model over a scratch folder of made-up notes.
@Suite struct RareWordsTests {
    /// A stand-in model: every text has the same meaning (so only exact words tell files apart), and a word
    /// costs one piece when the model knows it, two when it does not.
    private struct OneMeaning: TextEmbedding {
        static let known: Set<String> = ["the", "invoice", "for", "paid", "to", "and", "sons", "ref", "notes", "on", "shelf", "of", "from", "delivery", "filler"]
        var name: String { "one-meaning" }
        var dimension: Int { 2 }
        var needsCentring: Bool { false }
        var closeScore: Float? { 0.5 }
        var passageBudget: Int { 40 }
        func cost(of text: String) -> Int {
            text.split(whereSeparator: { $0.isWhitespace }).reduce(0) { $0 + (Self.known.contains($1.lowercased()) ? 1 : 2) }
        }
        func vector(for text: String, isQuery: Bool) -> [Float]? { text.isEmpty ? nil : [1, 0] }
    }

    private func scratch() throws -> URL {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func names(_ matches: [SemanticMatch]) -> [String] { matches.map(\.url.lastPathComponent) }

    @Test func aTextsWordsAreItsRunsOfLettersAndDigits() {
        #expect(RareWords.words(in: "INV-2041, paid to Brindlemoor & Sons (ref K7Q2LM)") == ["inv", "2041", "paid", "to", "brindlemoor", "sons", "ref", "k7q2lm"])
        // One character alone is no word; accents and other scripts are letters.
        #expect(RareWords.words(in: "a b c1 Über-Café №7") == ["c1", "über", "café"])
        #expect(RareWords.words(in: "  \n--  ").isEmpty)
    }

    @Test func numbersCodesAndWordsTheModelCutsUpAreRare() {
        let cost = OneMeaning().cost
        #expect(RareWords.isRare("2041", cost: cost) && RareWords.isRare("k7q2lm", cost: cost) && RareWords.isRare("c1", cost: cost))
        // A word the model knows is not; one it cuts into pieces is, from three letters on.
        #expect(!RareWords.isRare("invoice", cost: cost) && !RareWords.isRare("to", cost: cost))
        #expect(RareWords.isRare("brindlemoor", cost: cost) && RareWords.isRare("inv", cost: cost))
        #expect(!RareWords.isRare("zq", cost: cost))
        // Kept each once, as numbers in rising order; the same word is the same number wherever it stands.
        let marks = RareWords.marks(in: "Brindlemoor paid INV-2041 and inv-2041 to brindlemoor", cost: cost)
        #expect(marks.count == 3 && marks == marks.sorted())
        #expect(marks.contains(RareWords.mark("brindlemoor")) && marks.contains(RareWords.mark("2041")) && marks.contains(RareWords.mark("inv")))
        #expect(RareWords.mark("2041") != RareWords.mark("2042"))
        #expect(RareWords.marks(in: "the invoice for the delivery", cost: cost).isEmpty)
        // No more than the most for one file: a table of numbers does not fill the index.
        let table = (1...1500).map { "row\($0)" }.joined(separator: " ")
        #expect(RareWords.marks(in: table, cost: cost).count == RareWords.mostPerFile)
        #expect(RareWords.marks(in: table, most: 200, cost: cost).count == 200)
    }

    @Test func aFileThatHoldsTheRareWordsAskedForStandsHigher() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = folder.appendingPathComponent("shelf", isDirectory: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        try "the invoice for the delivery".write(to: shelf.appendingPathComponent("a first.txt"), atomically: true, encoding: .utf8)
        try "the invoice INV-2041 paid to Brindlemoor and Sons".write(to: shelf.appendingPathComponent("b second.txt"), atomically: true, encoding: .utf8)
        try "notes from Brindlemoor on the delivery".write(to: shelf.appendingPathComponent("c third.txt"), atomically: true, encoding: .utf8)
        let index = SemanticIndex(embedding: OneMeaning(), folder: nil)
        index.build(roots: [shelf])
        // By meaning the three are the same (they come in the order of their places); the code picks its file.
        #expect(names(index.search("INV-2041", wordsWeight: 0)) == ["a first.txt", "b second.txt", "c third.txt"])
        let found = index.search("INV-2041")
        #expect(names(found).first == "b second.txt")
        #expect(abs((found.first?.score ?? 0) - (1 + SemanticIndex.wordsWeight)) < 0.0001)
        #expect(found.dropFirst().allSatisfy { abs($0.score - 1) < 0.0001 })
        // Three rare words asked for ("inv", "2041", "brindlemoor"): the file with all three before the one
        // with one of them (a ninth of the weight), before the one with none.
        let both = index.search("invoice INV-2041 from Brindlemoor")
        #expect(names(both) == ["b second.txt", "c third.txt", "a first.txt"])
        #expect(abs(both[1].score - (1 + SemanticIndex.wordsWeight / 9)) < 0.0001)
        // Words the model knows change nothing.
        #expect(names(index.search("the invoice for the delivery")) == ["a first.txt", "b second.txt", "c third.txt"])
    }

    @Test func aWordFarIntoALongFileIsStillFound() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = folder.appendingPathComponent("shelf", isDirectory: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        // Longer than the passages a file may give (sixty of forty words): the code stands after them.
        let long = Array(repeating: "filler", count: 3000).joined(separator: " ") + " ZX-9981"
        try long.write(to: shelf.appendingPathComponent("a long.txt"), atomically: true, encoding: .utf8)
        try "notes on the shelf".write(to: shelf.appendingPathComponent("b short.txt"), atomically: true, encoding: .utf8)
        let index = SemanticIndex(embedding: OneMeaning(), folder: nil)
        index.build(roots: [shelf])
        #expect(names(index.search("zx-9981")).first == "a long.txt")
        #expect(names(index.search("9981 notes")).first == "a long.txt")
    }

    @Test func theWordsAreKeptWithTheIndexAndWithAFileThatHasNotChanged() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = folder.appendingPathComponent("shelf", isDirectory: true)
        let store = folder.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        try "the invoice for the delivery".write(to: shelf.appendingPathComponent("a first.txt"), atomically: true, encoding: .utf8)
        try "the invoice INV-2041 paid to Brindlemoor and Sons".write(to: shelf.appendingPathComponent("b second.txt"), atomically: true, encoding: .utf8)
        SemanticIndex(embedding: OneMeaning(), folder: store).build(roots: [shelf])
        let again = SemanticIndex(embedding: OneMeaning(), folder: store)
        #expect(again.load() && again.status.files == 2)
        #expect(names(again.search("INV-2041")).first == "b second.txt")
        // A new file is read; the others keep their words without being read again.
        try "delivery ref QT-77".write(to: shelf.appendingPathComponent("c third.txt"), atomically: true, encoding: .utf8)
        #expect(again.build(roots: [shelf]).files == 3)
        #expect(names(again.search("INV-2041")).first == "b second.txt")
        #expect(names(again.search("qt-77")).first == "c third.txt")
        // An index kept the earlier way whose words are gone from the disk is taken up as it is and read again.
        try EarlierIndex.keep(in: store)
        let words = try #require(try FileManager.default.contentsOfDirectory(atPath: store.path).first { $0.hasPrefix("words") })
        try FileManager.default.removeItem(at: store.appendingPathComponent(words))
        let without = SemanticIndex(embedding: OneMeaning(), folder: store)
        #expect(without.load() && without.status.files == 3)
        #expect(names(without.search("INV-2041", holdingBackAlike: nil)).first == "a first.txt")
        without.build(roots: [shelf])
        #expect(names(without.search("INV-2041")).first == "b second.txt")
    }
}
