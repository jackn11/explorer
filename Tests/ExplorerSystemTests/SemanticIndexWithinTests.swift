import Foundation
import Testing
@testable import ExplorerSystem

/// A search by meaning inside folders: only the files in them, at any depth, with the limit and the files
/// named by what was typed counted among those alone. A stand-in for the text model over a scratch folder of
/// made-up notes; nothing of the user's is read.
@Suite struct SemanticIndexWithinTests {
    /// A text model whose vector counts two words in a passage, beside something every passage has, and a
    /// question's only the words: the more often "heron" comes in a passage, the closer it lies to a
    /// question about herons.
    private struct HeronCounts: TextEmbedding {
        var name: String { "heron-counts" }
        var dimension: Int { 3 }
        var needsCentring: Bool { false }
        var closeScore: Float? { nil }
        var passageBudget: Int { 40 }
        func cost(of text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }
        func vector(for text: String, isQuery: Bool) -> [Float]? {
            let words = text.lowercased().split(whereSeparator: { !$0.isLetter })
            let herons = Float(words.filter { $0 == "heron" }.count), marshes = Float(words.filter { $0 == "marsh" }.count)
            if isQuery { return herons + marshes > 0 ? [herons, marshes, 0] : nil }
            return words.isEmpty ? nil : [herons, marshes, 1]
        }
    }

    private func scratch() throws -> URL {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func write(_ text: String, _ name: String, in folder: URL) throws {
        let file = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private func names(_ matches: [SemanticMatch]) -> Set<String> { Set(matches.map(\.url.lastPathComponent)) }

    /// Inside a folder means anywhere under it, and nowhere else: not in a folder beside it whose name begins
    /// with its name, not in the folder above. A folder the index does not read, one that is not there and
    /// no folder at all give nothing; nil gives everything. (The scratch folder is spelled with /var, and
    /// the index knows its files under /private/var.)
    @Test func aSearchInsideFoldersFindsOnlyWhatLiesInThem() throws {
        let root = try scratch()
        let elsewhere = try scratch()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: elsewhere)
        }
        try write("heron heron heron", "shelf/a.txt", in: root)
        try write("heron heron", "shelf/deep/inner/b.txt", in: root)
        try write("heron heron heron heron", "shelfbc/c.txt", in: root)
        try write("heron", "other/d.txt", in: root)
        try write("heron heron heron heron heron", "e.txt", in: root)
        try write("heron", "f.txt", in: elsewhere)
        let index = SemanticIndex(embedding: HeronCounts(), folder: nil)
        #expect(index.build(roots: [root]).files == 5)
        let shelf = root.appendingPathComponent("shelf", isDirectory: true)
        let other = root.appendingPathComponent("other", isDirectory: true)
        func found(_ folders: [URL]?) -> Set<String> { names(index.search("heron", limit: 10, within: folders)) }
        #expect(found(nil) == ["a.txt", "b.txt", "c.txt", "d.txt", "e.txt"])
        #expect(found([shelf]) == ["a.txt", "b.txt"])
        #expect(found([URL(fileURLWithPath: shelf.path + "/")]) == ["a.txt", "b.txt"])
        #expect(found([shelf, other]) == ["a.txt", "b.txt", "d.txt"])
        #expect(found([shelf.appendingPathComponent("deep", isDirectory: true)]) == ["b.txt"])
        #expect(found([root]) == found(nil))
        #expect(found([elsewhere]).isEmpty)
        #expect(found([root.appendingPathComponent("gone", isDirectory: true)]).isEmpty)
        #expect(found([]).isEmpty)
        // The paths found are the index's own, under the folder's real path.
        let real = try #require(realpath(shelf.path, nil))
        defer { free(real) }
        #expect(index.search("heron", limit: 10, within: [shelf]).allSatisfy { $0.url.path.hasPrefix(String(cString: real) + "/") })
    }

    /// The limit is counted among the files inside the folder: its best files are its own, however many
    /// closer ones lie elsewhere, and a file in it named by what was typed still comes first, before the
    /// ones found by meaning. A file elsewhere named by it is not among them.
    @Test func theLimitAndTheNamedFilesCountAmongTheFolderAlone() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("marsh marsh marsh marsh", "notes/heron.txt", in: root)
        try write("heron heron heron", "notes/one.txt", in: root)
        try write("heron heron", "notes/two.txt", in: root)
        try write("heron marsh", "notes/three.txt", in: root)
        for number in ["first", "second", "third", "fourth"] { try write("heron heron heron heron heron heron", "box/\(number).txt", in: root) }
        try write("marsh", "heron list.txt", in: root)
        let index = SemanticIndex(embedding: HeronCounts(), folder: nil)
        #expect(index.build(roots: [root]).files == 9)
        // Everywhere, the two named files and the closest of the box take the three places.
        let everywhere = index.search("heron", limit: 3)
        #expect(everywhere.map(\.url.lastPathComponent) == ["heron.txt", "heron list.txt", "first.txt"])
        // Inside the notes, its own named file first and then its two closest.
        let notes = root.appendingPathComponent("notes", isDirectory: true)
        let inside = index.search("heron", limit: 3, within: [notes])
        #expect(inside.map(\.url.lastPathComponent) == ["heron.txt", "one.txt", "two.txt"])
        #expect(inside.map(\.byName) == [true, false, false])
        #expect(index.search("heron", limit: 1, within: [notes]).map(\.url.lastPathComponent) == ["heron.txt"])
        #expect(index.search("heron", limit: 2, within: [root.appendingPathComponent("box", isDirectory: true)]).count == 2)
    }

    /// The app's service hands the folders on to its index, and asked without them searches everything.
    @Test func theServiceSearchesInsideTheFoldersItIsGiven() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("heron heron", "one/a.txt", in: root)
        try write("heron", "two/b.txt", in: root)
        let service = LiveSemanticSearch(folders: [root], index: SemanticIndex(embedding: HeronCounts(), folder: nil))
        _ = await service.build(fresh: false) { _ in }
        #expect(names(await service.search("heron", limit: 5)) == ["a.txt", "b.txt"])
        #expect(names(await service.search("heron", limit: 5, within: nil)) == ["a.txt", "b.txt"])
        #expect(names(await service.search("heron", limit: 5, within: [root.appendingPathComponent("two", isDirectory: true)])) == ["b.txt"])
    }
}
