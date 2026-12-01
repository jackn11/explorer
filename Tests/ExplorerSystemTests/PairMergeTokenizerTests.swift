import Foundation
import Testing
@testable import ExplorerSystem

/// The picture model's tokenizer, over a made-up vocabulary of a few letters: what merges first, what a
/// character outside the vocabulary becomes, the model's marks, and the file the vocabulary is kept in.
@Suite struct PairMergeTokenizerTests {
    // The pieces: single letters, the space as the model writes it, and what the merges make.
    private static let a: Int32 = 10, b: Int32 = 11, c: Int32 = 12, d: Int32 = 13, space: Int32 = 14
    private static let ab: Int32 = 20, bc: Int32 = 21, abc: Int32 = 22, spaceA: Int32 = 23, cd: Int32 = 24
    private static let unknown: Int32 = 3, start: Int32 = 2, end: Int32 = 1, go: Int32 = 7, goNow: Int32 = 8

    private static let characters: [Unicode.Scalar: Int32] = ["a": a, "b": b, "c": c, "d": d, "\u{2581}": space]
    /// Best ranked first.
    private static let merges: [(left: Int32, right: Int32, piece: Int32)] = [(a, b, ab), (b, c, bc), (ab, c, abc), (space, a, spaceA), (c, d, cd)]

    private func tokenizer(bytes: [Int32] = [], marks: [(text: String, number: Int32)] = []) -> PairMergeTokenizer {
        PairMergeTokenizer(characters: Self.characters, bytes: bytes, merges: Self.merges, marks: marks, unknown: Self.unknown, start: Self.start, end: Self.end)
    }

    private func pieces(_ text: String, _ tokenizer: PairMergeTokenizer) -> [Int32] {
        Array(tokenizer.encode(text, most: 1000).dropFirst().dropLast())
    }

    @Test func theBestRankedMergeIsMadeFirstAndTheLeftmostOfEquals() {
        let plain = tokenizer()
        // "ab" ranks before "bc": a, b, c becomes ab, c and then abc; the merge of b and c, noted at the
        // start, finds its b gone.
        #expect(pieces("abc", plain) == [Self.abc])
        // No merge joins "bc" and "d", and c is gone by the time "cd" has its turn.
        #expect(pieces("bcd", plain) == [Self.bc, Self.d])
        // The same merge twice: each pair once, left to right.
        #expect(pieces("abab", plain) == [Self.ab, Self.ab])
        #expect(pieces("dcba", plain) == [Self.d, Self.c, Self.b, Self.a])
        #expect(pieces("", plain).isEmpty)
        #expect(pieces("d", plain) == [Self.d])
    }

    @Test func aSpaceIsAPieceOfItsOwnKindAndJoinsWhatFollows() {
        let plain = tokenizer()
        #expect(pieces(" a", plain) == [Self.spaceA])
        #expect(pieces("a b", plain) == [Self.a, Self.space, Self.b])
        // "ab" ranks before the space with "a": the a is taken by the b.
        #expect(pieces("d ab", plain) == [Self.d, Self.space, Self.ab])
    }

    @Test func aCharacterOutsideTheVocabularyIsSpeltByItsBytesOrIsUnknown() {
        // With a piece for every byte: "é" is the two bytes it is written with.
        let bytes = (0..<256).map { Int32(1000 + $0) }
        // (0xC3 and 0xA9: pieces 1195 and 1169.)
        let spelt: [Int32] = [Self.a, 1195, 1169, Self.b]
        #expect(pieces("aéb", tokenizer(bytes: bytes)) == spelt)
        // Without: unknown, and unknown characters in a row are one piece.
        #expect(pieces("aéb", tokenizer()) == [Self.a, Self.unknown, Self.b])
        #expect(pieces("éüa", tokenizer()) == [Self.unknown, Self.a])
    }

    @Test func theModelsMarksArePiecesAsTheyAreWritten() {
        let marked = tokenizer(marks: [("<go>", Self.go), ("<go>!", Self.goNow)])
        #expect(pieces("ab<go>cd", marked) == [Self.ab, Self.go, Self.cd])
        // Of two marks that start together, the longer.
        #expect(pieces("a<go>!b", marked) == [Self.a, Self.goNow, Self.b])
        #expect(pieces("<go><go>", marked) == [Self.go, Self.go])
        // Without the mark in its list, the same text is cut like any other.
        #expect(pieces("<go>", tokenizer()) == [Self.unknown])
    }

    @Test func aTextIsOpenedAndClosedAndCutToTheMost() {
        let plain = tokenizer()
        #expect(plain.encode("ab", most: 10) == [Self.start, Self.ab, Self.end])
        #expect(plain.encode("dddddd", most: 4) == [Self.start, Self.d, Self.d, Self.end])
        #expect(plain.count("abab d") == 4)
    }

    /// The vocabulary as it is kept beside the model: numbers of four bytes, lowest byte first.
    @Test func theVocabularyIsReadFromItsFile() throws {
        var data = Data()
        func put(_ numbers: [UInt32]) { for number in numbers { withUnsafeBytes(of: number.littleEndian) { data.append(contentsOf: $0) } } }
        let characters = Self.characters.sorted { $0.key.value < $1.key.value }
        let marks: [(Int32, String)] = [(Self.go, "<go>")]
        put([0x5450_5845, 1, UInt32(Self.unknown), UInt32(Self.start), UInt32(Self.end), UInt32(characters.count), UInt32(Self.merges.count), UInt32(marks.count)])
        for (scalar, piece) in characters { put([scalar.value, UInt32(piece)]) }
        put((0..<256).map { UInt32(2000 + $0) })
        for merge in Self.merges { put([UInt32(merge.left), UInt32(merge.right), UInt32(merge.piece)]) }
        for (piece, text) in marks {
            put([UInt32(piece), UInt32(text.utf8.count)])
            data.append(contentsOf: Array(text.utf8))
        }
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("tokenizer.bin")
        try data.write(to: file)
        let read = try #require(PairMergeTokenizer(file: file))
        // ("!" is not in the vocabulary: the piece of its byte, 0x21.)
        let wanted: [Int32] = [Self.start, Self.abc, Self.go, Self.spaceA, Self.d, 2033, Self.end]
        #expect(read.encode("abc<go> ad!", most: 100) == wanted)
        // A file that is cut short, or is something else, is no vocabulary.
        try data.prefix(40).write(to: file)
        #expect(PairMergeTokenizer(file: file) == nil)
        try Data("not a vocabulary at all, only words".utf8).write(to: file)
        #expect(PairMergeTokenizer(file: file) == nil)
    }
}
