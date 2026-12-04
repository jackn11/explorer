import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ExplorerSystem

/// How the index is kept on disk and chosen from: its files as one set, the documents that stay chosen when
/// Spotlight does not say when files were opened, and pictures beside a text model that has no mark for a
/// close match. Stand-ins for the models over a scratch folder of made-up notes and pictures.
@Suite struct SemanticIndexKeepingTests {
    /// A text model for which every passage means the same and no question means anything: text never
    /// tells files apart.
    private struct NoMeaning: TextEmbedding {
        var name: String { "no-meaning" }
        var dimension: Int { 2 }
        var needsCentring: Bool { false }
        var closeScore: Float?
        var passageBudget: Int { 40 }
        func cost(of text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }
        func vector(for text: String, isQuery: Bool) -> [Float]? { isQuery ? [0, 1] : [1, 0] }
    }

    /// A picture model with a mark for a close match (0.7): a picture named "near" lies at 1 from any
    /// words, any other at 0.6.
    private struct NearAndFar: PictureEmbedding {
        var name: String { "near-and-far" }
        var dimension: Int { 2 }
        var close: Float? { 0.7 }
        var scale: Float { 1 }
        func vector(forPictureAt url: URL) -> [Float]? { url.lastPathComponent.hasPrefix("near") ? [1, 0] : [0.6, 0.8] }
        func vector(forPicture image: CGImage) -> [Float]? { [0.6, 0.8] }
        func vector(forWords text: String) -> [Float]? { [1, 0] }
    }

    private func scratch() throws -> URL {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A small picture of one colour (too small to hold words).
    private func picture(at url: URL) throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64, space: space,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    private func kept(in store: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: store.path)) ?? []).sorted()
    }

    /// The index is five files that belong together: four of rows, each under a name of its own, and the
    /// ledger, written last, which names them. A later save adds to the same four and writes the ledger anew;
    /// a file of rows that is gone is not made up for by one of another name.
    @Test func theIndexIsKeptAsOneSetOfFiles() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = folder.appendingPathComponent("shelf", isDirectory: true)
        let store = folder.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        try "notes on the shelf".write(to: shelf.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let index = SemanticIndex(embedding: NoMeaning(closeScore: 0.5), folder: store)
        index.build(roots: [shelf])
        let first = kept(in: store)
        #expect(first.count == 5 && first.contains("index.ledger"))
        #expect(["pictures-", "starts-", "vectors-", "words-"].allSatisfy { kind in first.filter { $0.hasPrefix(kind) && $0.hasSuffix(".bin") }.count == 1 })
        // Saved again (a file is new): the same four files, longer, and the ledger.
        try "more notes".write(to: shelf.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        index.build(roots: [shelf])
        #expect(kept(in: store) == first)
        let again = SemanticIndex(embedding: NoMeaning(closeScore: 0.5), folder: store)
        #expect(again.load() && again.status.files == 2)
        // A file of rows left from some other save does not stand in for the ledger's own.
        let vectors = try #require(first.first { $0.hasPrefix("vectors-") })
        try FileManager.default.moveItem(at: store.appendingPathComponent(vectors), to: store.appendingPathComponent("vectors.bin"))
        #expect(!SemanticIndex(embedding: NoMeaning(closeScore: 0.5), folder: store).load())
    }

    /// A picture that is read again leaves its earlier rows behind, as a document does. When the leftovers
    /// are cleared out, the pictures' vectors go along with the passages', and the index is taken up with them.
    @Test func picturesStayFoundWhenLeftoversAreClearedOut() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = folder.appendingPathComponent("shelf", isDirectory: true)
        let store = folder.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        try picture(at: shelf.appendingPathComponent("near.png"))
        try picture(at: shelf.appendingPathComponent("far.png"))
        try "notes on the shelf".write(to: shelf.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        func found(_ index: SemanticIndex) -> [String] {
            index.search("anything", holdingBackAlike: nil).map { "\($0.url.lastPathComponent) \(Int(($0.score * 1000).rounded()))" }
        }
        let index = SemanticIndex(embedding: NoMeaning(closeScore: 0.5), folder: store, pictures: NearAndFar())
        index.tidiesFrom = 0
        #expect(index.build(roots: [shelf]).pictures == 2)
        let first = kept(in: store)
        let before = found(index)
        #expect(before.first?.hasPrefix("near.png") == true && before.count == 3)
        // Both pictures are as good as new (their dates change): they are read again.
        for name in ["near.png", "far.png"] {
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: shelf.appendingPathComponent(name).path)
        }
        let done = index.build(roots: [shelf])
        #expect(done.pictures == 2 && done.files == 3 && done.passages == 3)
        let second = kept(in: store)
        #expect(second.count == 5 && Set(second).intersection(first) == [IndexLedger.fileName])
        #expect(found(index) == before)
        let again = SemanticIndex(embedding: NoMeaning(closeScore: 0.5), folder: store, pictures: NearAndFar())
        #expect(again.load() && again.status.pictures == 2 && found(again) == before)
        #expect(again.build(roots: [shelf]).filesFound == 0)
    }

    /// With more documents than the index takes, the ones opened or changed most recently are chosen. When
    /// Spotlight does not answer in time, its last answer stands; and when it has given none since the
    /// program started, the documents the index holds stay chosen. Either way nothing is read again.
    @Test func theChosenDocumentsStayWhenSpotlightDoesNotAnswer() throws {
        final class Spotlight: @unchecked Sendable {
            private let lock = NSLock()
            private var dates: [String: TimeInterval]?
            var answer: [String: TimeInterval]? {
                get { lock.withLock { dates } }
                set { lock.withLock { dates = newValue } }
            }
        }
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = folder.appendingPathComponent("shelf", isDirectory: true)
        let store = folder.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        let now = Date()
        // a and b were changed long ago and opened today; c was changed an hour ago and never opened.
        for (name, age) in [("a.txt", 30.0), ("b.txt", 20.0), ("c.txt", 0.04)] {
            let file = shelf.appendingPathComponent(name)
            try "notes \(name)".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age * 86400)], ofItemAtPath: file.path)
        }
        let spotlight = Spotlight()
        let recent = now.timeIntervalSinceReferenceDate
        // (By the paths the index walks: a scratch folder's own path can be a link to them.)
        let walked = Dictionary(uniqueKeysWithValues: DocumentText.documents(under: [shelf]).map { ($0.lastPathComponent, $0.path) })
        spotlight.answer = [try #require(walked["a.txt"]): recent - 60, try #require(walked["b.txt"]): recent - 120]
        func held(_ index: SemanticIndex) -> [String] { index.search("anything", limit: 10, holdingBackAlike: nil).map(\.url.lastPathComponent).sorted() }
        let index = SemanticIndex(embedding: NoMeaning(closeScore: 0.5), folder: store)
        index.lastOpened = { _ in spotlight.answer }
        #expect(index.build(roots: [shelf], maxDocuments: 2).files == 2)
        #expect(held(index) == ["a.txt", "b.txt"])
        // Spotlight stops answering: its last answer stands. (A file is touched so that the look is not
        // over before the choice is made.)
        spotlight.answer = nil
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-19 * 86400)], ofItemAtPath: shelf.appendingPathComponent("b.txt").path)
        let second = index.build(roots: [shelf], maxDocuments: 2)
        #expect(second.files == 2 && held(index) == ["a.txt", "b.txt"])
        // The program starts anew and Spotlight still says nothing: what the index holds stays chosen.
        let later = SemanticIndex(embedding: NoMeaning(closeScore: 0.5), folder: store)
        later.lastOpened = { _ in nil }
        #expect(later.load() && later.status.files == 2)
        try "one more".write(to: shelf.appendingPathComponent("d.txt"), atomically: true, encoding: .utf8)
        let third = later.build(roots: [shelf], maxDocuments: 2)
        #expect(third.files == 2 && third.filesFound == 0 && held(later) == ["a.txt", "b.txt"])
    }

    /// Beside a text model that has no mark for a close match (the general one), the two models' scores
    /// cannot be laid side by side: a picture counts only when the picture model itself calls it close.
    @Test func besideATextModelWithoutAMarkAPictureCountsOnlyWhenItIsClose() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = folder.appendingPathComponent("shelf", isDirectory: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        try picture(at: shelf.appendingPathComponent("near.png"))
        try picture(at: shelf.appendingPathComponent("far.png"))
        let plain = SemanticIndex(embedding: NoMeaning(closeScore: nil), folder: nil, pictures: NearAndFar())
        #expect(plain.build(roots: [shelf]).pictures == 2)
        let found = plain.search("anything", holdingBackAlike: nil)
        #expect(found.first?.url.lastPathComponent == "near.png" && (found.first?.score ?? 0) > 0.99)
        #expect(found.last?.url.lastPathComponent == "far.png" && (found.last?.score ?? 1) < 0.01)
        // With a mark on both sides the far picture's closeness is read on the text model's scale as before.
        let marked = SemanticIndex(embedding: NoMeaning(closeScore: 0.5), folder: nil, pictures: NearAndFar())
        marked.build(roots: [shelf])
        let both = marked.search("anything", holdingBackAlike: nil)
        #expect(abs((both.last?.score ?? 0) - 0.4) < 0.01)
    }
}
