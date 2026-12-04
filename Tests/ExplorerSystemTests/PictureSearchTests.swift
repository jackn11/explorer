import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ExplorerSystem

/// Pictures found by what they show: the index with stand-ins for the text model and the picture model over a
/// scratch folder of made-up pictures (plain colours, a few points across), and the parts of the real picture
/// model that need no model: the size a picture is brought to, its points, the numbers' formats.
@Suite struct PictureSearchTests {
    /// The things a made-up picture can show, by its colour, and what the stand-ins know by name.
    private static let things = ["heron", "kettle", "tulips"]
    private static let colours: [String: (red: CGFloat, green: CGFloat, blue: CGFloat)] = ["heron": (1, 0, 0), "kettle": (0, 1, 0), "tulips": (0, 0, 1)]

    /// A stand-in text model: a text's vector says which of the things it names, or that it names none.
    private struct ThingsNamed: TextEmbedding {
        var name: String { "things-named" }
        var dimension: Int { PictureSearchTests.things.count + 1 }
        var needsCentring: Bool { false }
        var closeScore: Float? = 0.5
        var passageBudget: Int { 40 }
        func cost(of text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }
        func vector(for text: String, isQuery: Bool) -> [Float]? {
            let words = Set(text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
            var made = PictureSearchTests.things.map { words.contains($0) ? Float(1) : 0 }
            made.append(made.contains(1) ? 0 : 1)
            return made
        }
    }

    /// A stand-in picture model: a picture's vector says which thing it shows (by the colour of its first
    /// point), words are read as the text model reads them. It notes the pictures it is asked to read.
    private final class ThingsShown: PictureEmbedding, @unchecked Sendable {
        let name: String
        let dimension = PictureSearchTests.things.count + 1
        let close: Float?
        let scale: Float
        private let lock = NSLock()
        private var asked: [String] = []
        private var given = 0
        private var broken = false
        var read: [String] { lock.withLock { asked } }
        /// How many pictures it was handed as they are (a film's pictures, a PDF's scanned pages).
        var handed: Int { lock.withLock { given } }
        /// While true the model cannot be run: every picture it is asked for comes back as failed.
        var fails: Bool {
            get { lock.withLock { broken } }
            set { lock.withLock { broken = newValue } }
        }

        init(name: String = "things-shown", close: Float? = nil, scale: Float = 1) {
            self.name = name
            self.close = close
            self.scale = scale
        }

        func reading(ofPictureAt url: URL) -> PictureReading {
            if fails {
                lock.withLock { asked.append(url.lastPathComponent) }
                return .failed
            }
            return vector(forPictureAt: url).map { .shown($0) } ?? .nothing
        }

        func reading(ofPicture image: CGImage) -> PictureReading {
            lock.withLock { given += 1 }
            return fails ? .failed : vector(forPicture: image).map { .shown($0) } ?? .nothing
        }

        func vector(forPictureAt url: URL) -> [Float]? {
            lock.withLock { asked.append(url.lastPathComponent) }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return vector(forPicture: image)
        }

        func vector(forPicture image: CGImage) -> [Float]? {
            guard let point = CoreMLPictureEmbedding.points(of: image, width: 1, height: 1)?.rgb else { return nil }
            var made = PictureSearchTests.things.map { thing -> Float in
                let colour = PictureSearchTests.colours[thing]!
                return abs(CGFloat(point[0]) / 255 - colour.red) + abs(CGFloat(point[1]) / 255 - colour.green) + abs(CGFloat(point[2]) / 255 - colour.blue) < 0.3 ? 1 : 0
            }
            made.append(made.contains(1) ? 0 : 1)
            return made
        }

        func vector(forWords text: String) -> [Float]? { ThingsNamed().vector(for: text, isQuery: true) }
    }

    private func scratch() throws -> URL {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A small picture of one colour (too small to hold words, so nothing is read off it).
    private func picture(showing thing: String, at url: URL, side: Int = 16) throws {
        let colour = try #require(Self.colours[thing])
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: colour.red, green: colour.green, blue: colour.blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    /// A shelf with three pictures whose names say nothing, and a note that names the kettle.
    private func shelf(in folder: URL) throws -> URL {
        let shelf = folder.appendingPathComponent("shelf", isDirectory: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        try picture(showing: "heron", at: shelf.appendingPathComponent("IMG_1.png"))
        try picture(showing: "kettle", at: shelf.appendingPathComponent("IMG_2.png"))
        try picture(showing: "tulips", at: shelf.appendingPathComponent("IMG_3.png"))
        try "the kettle whistles when the water boils".write(to: shelf.appendingPathComponent("morning.txt"), atomically: true, encoding: .utf8)
        return shelf
    }

    private func names(_ matches: [SemanticMatch]) -> [String] { matches.map(\.url.lastPathComponent) }

    /// A picture of one colour, in memory.
    private func frame(showing thing: String, side: Int = 16) throws -> CGImage {
        let colour = try #require(Self.colours[thing])
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: colour.red, green: colour.green, blue: colour.blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return try #require(context.makeImage())
    }

    /// A picture for a film, 64 points square: all red, or all blue.
    private func onePicture(red: Bool) throws -> CVReadOnlyPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
        let made = try #require(buffer)
        CVPixelBufferLockBaseAddress(made, [])
        let bytes = try #require(CVPixelBufferGetBaseAddress(made)).assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRow(made)
        for y in 0..<64 {
            for x in 0..<64 {
                // Blue, green, red, opaque.
                bytes[y * row + x * 4] = red ? 0 : 255
                bytes[y * row + x * 4 + 1] = 0
                bytes[y * row + x * 4 + 2] = red ? 255 : 0
                bytes[y * row + x * 4 + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(made, [])
        return CVReadOnlyPixelBuffer(unsafeBuffer: made)
    }

    /// Counts how often something was asked, from any thread.
    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = 0
        var count: Int { lock.withLock { asked } }
        func note() { lock.withLock { asked += 1 } }
    }

    @Test func aPictureIsFoundByWhatItShows() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = try shelf(in: folder)
        // Without a picture model nothing tells the pictures apart: no words on them, nothing in their names.
        let plain = SemanticIndex(embedding: ThingsNamed(), folder: nil)
        #expect(plain.build(roots: [shelf]).pictures == 0)
        #expect(plain.search("a heron").allSatisfy { $0.score < 0.01 })
        // With one, the picture that shows what is asked comes first.
        let shown = ThingsShown()
        let index = SemanticIndex(embedding: ThingsNamed(), folder: nil, pictures: shown)
        let built = index.build(roots: [shelf])
        #expect(built.files == 4 && built.pictures == 3)
        #expect(Set(shown.read) == ["IMG_1.png", "IMG_2.png", "IMG_3.png"])
        let herons = index.search("a heron")
        #expect(names(herons).first == "IMG_1.png" && (herons.first?.score ?? 0) > 0.99)
        #expect(names(index.search("red tulips")).first == "IMG_3.png")
    }

    @Test func aPicturesClosenessIsReadOnTheTextModelsScale() throws {
        // The picture model's mark for a match stands at the text model's; what is above or below it counts
        // as the picture model says.
        let model = ThingsShown(close: 0.5, scale: 0.5)
        #expect(SemanticIndex.score(ofPictureAt: 0.5, by: model, besideTextCloseAt: 0.4) == 0.4)
        #expect(abs(SemanticIndex.score(ofPictureAt: 1, by: model, besideTextCloseAt: 0.4) - 0.65) < 0.0001)
        #expect(abs(SemanticIndex.score(ofPictureAt: 0.3, by: model, besideTextCloseAt: 0.4) - 0.3) < 0.0001)
        // Without a mark on either side the closeness stands as it is.
        #expect(SemanticIndex.score(ofPictureAt: 0.7, by: ThingsShown(), besideTextCloseAt: 0.4) == 0.7)
        #expect(SemanticIndex.score(ofPictureAt: 0.7, by: model, besideTextCloseAt: nil) == 0.7)

        // In one list: the note that names the kettle (1 on the text model's scale) stands before the picture
        // that shows one (1 among the pictures, which reads 0.75 here), and both before the rest.
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = try shelf(in: folder)
        let index = SemanticIndex(embedding: ThingsNamed(), folder: nil, pictures: model)
        index.build(roots: [shelf])
        let kettles = index.search("the kettle")
        #expect(Array(names(kettles).prefix(2)) == ["morning.txt", "IMG_2.png"])
        #expect(abs((kettles.dropFirst().first?.score ?? 0) - 0.75) < 0.0001)
        #expect(kettles.dropFirst(2).allSatisfy { $0.score < 0.5 })
    }

    @Test func aPictureThatHasNotChangedIsNotReadAgain() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = try shelf(in: folder)
        let shown = ThingsShown()
        let index = SemanticIndex(embedding: ThingsNamed(), folder: nil, pictures: shown)
        index.build(roots: [shelf])
        #expect(shown.read.count == 3)
        index.build(roots: [shelf])
        #expect(shown.read.count == 3)
        // One picture is replaced by a larger one that shows something else: that one alone is read again.
        try picture(showing: "kettle", at: shelf.appendingPathComponent("IMG_1.png"), side: 24)
        let again = index.build(roots: [shelf])
        #expect(shown.read.count == 4 && shown.read.last == "IMG_1.png" && again.pictures == 3)
        #expect(Set(names(index.search("the kettle", holdingBackAlike: nil)).prefix(3)) == ["morning.txt", "IMG_1.png", "IMG_2.png"])
        #expect(names(index.search("a heron")).first != "IMG_1.png" || (index.search("a heron").first?.score ?? 1) < 0.01)
        // A picture that is gone is gone from the pictures too.
        try FileManager.default.removeItem(at: shelf.appendingPathComponent("IMG_3.png"))
        #expect(index.build(roots: [shelf]).pictures == 2)
        #expect(index.search("red tulips").allSatisfy { $0.score < 0.01 })
    }

    @Test func thePicturesAreKeptWithTheIndexAndReadAgainForAnotherPictureModel() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = try shelf(in: folder)
        let store = folder.appendingPathComponent("store", isDirectory: true)
        let first = ThingsShown()
        SemanticIndex(embedding: ThingsNamed(), folder: store, pictures: first).build(roots: [shelf])
        #expect(first.read.count == 3)

        // Taken up again with the same picture model: the pictures are there, and none is read.
        let same = ThingsShown()
        let again = SemanticIndex(embedding: ThingsNamed(), folder: store, pictures: same)
        #expect(again.load() && again.status.pictures == 3)
        #expect(names(again.search("a heron")).first == "IMG_1.png")
        #expect(again.build(roots: [shelf]).pictures == 3 && same.read.isEmpty)

        // With another picture model: its pictures are not this model's, so they are read again; the note is not.
        let other = ThingsShown(name: "another-model")
        let changed = SemanticIndex(embedding: ThingsNamed(), folder: store, pictures: other)
        #expect(changed.load() && changed.status.pictures == 0 && changed.status.files == 4)
        #expect(changed.build(roots: [shelf]).pictures == 3)
        #expect(Set(other.read) == ["IMG_1.png", "IMG_2.png", "IMG_3.png"])

        // Without a picture model: the documents stand as they were, found by their words alone.
        let none = SemanticIndex(embedding: ThingsNamed(), folder: store)
        #expect(none.load() && none.status.pictures == 0 && none.status.files == 4)
        #expect(names(none.search("the kettle")).first == "morning.txt")
        // And an index kept without one is taken up by an index with one, which reads the pictures.
        none.build(roots: [shelf], fresh: true)
        let late = ThingsShown()
        let later = SemanticIndex(embedding: ThingsNamed(), folder: store, pictures: late)
        #expect(later.load() && later.status.pictures == 0)
        #expect(later.build(roots: [shelf]).pictures == 3 && late.read.count == 3)
    }

    @Test func picturesThatShowTheSameAreHeldBackLikeOtherLookAlikes() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = try shelf(in: folder)
        try picture(showing: "heron", at: shelf.appendingPathComponent("IMG_1 copy.png"))
        let index = SemanticIndex(embedding: ThingsNamed(), folder: nil, pictures: ThingsShown())
        index.build(roots: [shelf])
        let herons = names(index.search("a heron"))
        #expect(herons.count == 5)
        // One of the two stands first; the other waits behind files that show or say something else.
        let both: Set<String> = ["IMG_1.png", "IMG_1 copy.png"]
        #expect(both.contains(herons[0]) && !both.contains(herons[1]))
        #expect(herons.dropFirst(2).contains { both.contains($0) })
        // Left where they are when that is asked for.
        #expect(Set(names(index.search("a heron", holdingBackAlike: nil)).prefix(2)) == ["IMG_1.png", "IMG_1 copy.png"])
    }

    /// A film is found by what the pictures out of it show; the pictures are stand-ins here (the film's
    /// file is not one), and are taken once however often the film is read while its transcript waits.
    @Test func aFilmIsFoundByWhatItsPicturesShow() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = try shelf(in: folder)
        let film = shelf.appendingPathComponent("MVI_7.mov")
        try Data("reel".utf8).write(to: film)
        let frames = [try frame(showing: "tulips"), try frame(showing: "heron")]
        let taken = Asked()
        // Films wait for their transcripts here, so each build reads the film again.
        let index = SemanticIndex(embedding: ThingsNamed(), folder: nil, transcripts: TranscriptStore(file: nil), pictures: ThingsShown())
        index.filmFrames = { url in
            guard url.lastPathComponent == "MVI_7.mov" else { return [] }
            taken.note()
            return frames
        }
        let built = index.build(roots: [shelf])
        #expect(built.files == 5 && built.pictures == 4)
        // Two files show a heron now, the picture and the film; one of them stands first, the other is found too.
        let herons = names(index.search("a heron", holdingBackAlike: nil))
        #expect(Set(herons.prefix(2)) == ["IMG_1.png", "MVI_7.mov"])
        // A film that holds a picture is no copy of the picture: neither is held back for the other.
        #expect(Set(names(index.search("a heron")).prefix(2)) == ["IMG_1.png", "MVI_7.mov"])
        #expect(Set(names(index.search("red tulips", holdingBackAlike: nil)).prefix(2)) == ["IMG_3.png", "MVI_7.mov"])
        #expect(names(index.search("the kettle")).first != "MVI_7.mov")
        index.build(roots: [shelf])
        index.build(roots: [shelf])
        #expect(taken.count == 1)
        // The film changes: its pictures are taken again.
        try Data("another reel".utf8).write(to: film)
        index.build(roots: [shelf])
        #expect(taken.count == 2)
    }

    /// Only the films opened or changed most recently are read by their pictures.
    @Test func onlyTheMostRecentFilmsAreReadByTheirPictures() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = folder.appendingPathComponent("shelf", isDirectory: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        let now = Date()
        for (number, name) in ["MVI_1.mov", "MVI_2.mov", "MVI_3.mov"].enumerated() {
            let film = shelf.appendingPathComponent(name)
            try Data("reel \(number)".utf8).write(to: film)
            // MVI_1 is the oldest, MVI_3 the newest.
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(Double(number - 3) * 3600)], ofItemAtPath: film.path)
        }
        let heron = try frame(showing: "heron")
        let index = SemanticIndex(embedding: ThingsNamed(), folder: nil, pictures: ThingsShown())
        index.lastOpened = { _ in [:] }
        index.mostFilmsShown = 2
        index.filmFrames = { _ in [heron] }
        let built = index.build(roots: [shelf])
        #expect(built.files == 3 && built.pictures == 2)
        let herons = index.search("a heron", holdingBackAlike: nil)
        #expect(Set(names(herons).prefix(2)) == ["MVI_2.mov", "MVI_3.mov"])
        #expect(herons.last?.url.lastPathComponent == "MVI_1.mov" && (herons.last?.score ?? 1) < 0.01)
    }

    /// A switch a test turns, read from any thread.
    private final class Switch: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        var isOn: Bool {
            get { lock.withLock { on } }
            set { lock.withLock { on = newValue } }
        }
    }

    /// While the picture model may not be run (the Mac saves power, or runs hot), pictures are in the index
    /// all the same, found by their names and words, and are owed their reading by the model: the first
    /// look that may run it gives it to them, and no look before that reads them again.
    @Test func picturesAreFoundByTheirWordsWhileThePictureModelMayNotBeRun() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = try shelf(in: folder)
        let shown = ThingsShown()
        let allowed = Switch()
        let index = SemanticIndex(embedding: ThingsNamed(), folder: nil, pictures: shown)
        index.mayReadPictures = { allowed.isOn }
        // Not allowed: everything is in the index, the pictures without what they show.
        let first = index.build(roots: [shelf])
        #expect(first.files == 4 && first.pictures == 0 && shown.read.isEmpty && index.owedCount == 3)
        #expect(names(index.search("the kettle")).first == "morning.txt")
        // Another look while it still may not: nothing is read again.
        let again = index.build(roots: [shelf])
        #expect(again.filesFound == 0 && again.files == 4 && index.owedCount == 3 && shown.read.isEmpty)
        // Allowed: the pictures are read by the model.
        allowed.isOn = true
        let second = index.build(roots: [shelf])
        #expect(second.files == 4 && second.pictures == 3 && shown.read.count == 3 && index.owedCount == 0)
        #expect(names(index.search("a heron")).first == "IMG_1.png")
        // Not allowed again, and one picture changes: it is read by its words now and owed the rest.
        allowed.isOn = false
        try picture(showing: "tulips", at: shelf.appendingPathComponent("IMG_1.png"), side: 24)
        let third = index.build(roots: [shelf])
        #expect(third.files == 4 && third.pictures == 2 && shown.read.count == 3 && index.owedCount == 1)
        allowed.isOn = true
        let fourth = index.build(roots: [shelf])
        #expect(fourth.pictures == 3 && shown.read.count == 4 && index.owedCount == 0)
        #expect(Set(names(index.search("red tulips", holdingBackAlike: nil)).prefix(2)) == ["IMG_1.png", "IMG_3.png"])
    }

    /// A picture the model could not be run on is not taken for read: it is found by its words, owed the
    /// reading, left alone for as long as the program runs (a model that does not run is not asked again at
    /// every look), and read when the program has started anew.
    @Test func aPictureTheModelFailedOnIsOwedItsReadingAndGetsItAfterARestart() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = try shelf(in: folder)
        let store = folder.appendingPathComponent("store", isDirectory: true)
        let shown = ThingsShown()
        shown.fails = true
        let index = SemanticIndex(embedding: ThingsNamed(), folder: store, pictures: shown)
        let first = index.build(roots: [shelf])
        #expect(first.files == 4 && first.pictures == 0 && index.owedCount == 3 && shown.read.count == 3)
        // The model runs again, but the same program does not ask it for those pictures again.
        shown.fails = false
        let again = index.build(roots: [shelf])
        #expect(again.filesFound == 0 && again.pictures == 0 && shown.read.count == 3)
        // A picture that is new is read.
        try picture(showing: "heron", at: shelf.appendingPathComponent("IMG_4.png"))
        let third = index.build(roots: [shelf])
        #expect(third.files == 5 && third.pictures == 1 && index.owedCount == 3)
        // Started anew (the index taken up from the disk): what is owed is read.
        let later = ThingsShown()
        let next = SemanticIndex(embedding: ThingsNamed(), folder: store, pictures: later)
        #expect(next.load() && next.status.pictures == 1 && next.owedCount == 3)
        let done = next.build(roots: [shelf])
        #expect(done.files == 5 && done.pictures == 4 && next.owedCount == 0 && Set(later.read) == ["IMG_1.png", "IMG_2.png", "IMG_3.png"])
        #expect(Set(names(next.search("a heron", holdingBackAlike: nil)).prefix(2)) == ["IMG_1.png", "IMG_4.png"])
    }

    /// An index kept with the pictures read by a model, taken up when none is in use (it was switched off
    /// and the program ended before the pictures were read again): the pictures are read again, with the
    /// few words for what they show that the model's reading had stood in for.
    @Test func picturesReadByAModelAreReadAgainWhenTheIndexIsTakenUpWithoutOne() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = try shelf(in: folder)
        let store = folder.appendingPathComponent("store", isDirectory: true)
        let with = SemanticIndex(embedding: ThingsNamed(), folder: store, pictures: ThingsShown())
        #expect(with.build(roots: [shelf]).pictures == 3)
        let without = SemanticIndex(embedding: ThingsNamed(), folder: store)
        #expect(without.load() && without.status.files == 4 && without.status.pictures == 0)
        // The three pictures are read again, the note is not.
        let seen = Asked()
        let done = without.build(roots: [shelf]) { status in if status.filesFound == 3 { seen.note() } }
        #expect(done.files == 4 && seen.count > 0)
        #expect(without.build(roots: [shelf]).filesFound == 0)
    }

    // MARK: The scanned pages of a PDF

    /// The text model's stand-in, counting the passages it is asked to read.
    private final class NamedAndCounted: TextEmbedding, @unchecked Sendable {
        private let inner = ThingsNamed()
        private let lock = NSLock()
        private var count = 0
        var passagesRead: Int { lock.withLock { count } }
        var name: String { inner.name }
        var dimension: Int { inner.dimension }
        var needsCentring: Bool { inner.needsCentring }
        var closeScore: Float? { inner.closeScore }
        var passageBudget: Int { inner.passageBudget }
        func cost(of text: String) -> Int { inner.cost(of: text) }
        func vector(for text: String, isQuery: Bool) -> [Float]? {
            if !isQuery { lock.withLock { count += 1 } }
            return inner.vector(for: text, isQuery: isQuery)
        }
    }

    /// A PDF whose pages are scans: each a sheet of one colour, with no words that can be taken out of it.
    private func scan(showing things: [String], at url: URL) throws {
        var sheet = CGRect(x: 0, y: 0, width: 200, height: 260)
        let context = try #require(CGContext(url as CFURL, mediaBox: &sheet, nil))
        for thing in things {
            let colour = try #require(Self.colours[thing])
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(srgbRed: colour.red, green: colour.green, blue: colour.blue, alpha: 1))
            context.fill(sheet)
            context.endPDFPage()
        }
        context.closePDF()
    }

    /// A drawer with a scan of two pages (a heron, then tulips) under a name that says nothing, and a note.
    private func drawer(in folder: URL) throws -> URL {
        let drawer = folder.appendingPathComponent("drawer", isDirectory: true)
        try FileManager.default.createDirectory(at: drawer, withIntermediateDirectories: true)
        try scan(showing: ["heron", "tulips"], at: drawer.appendingPathComponent("scan0042.pdf"))
        try "the kettle whistles when the water boils".write(to: drawer.appendingPathComponent("morning.txt"), atomically: true, encoding: .utf8)
        return drawer
    }

    /// A page of a PDF that is a scan is read by what it shows, as a picture is: the PDF is found by any
    /// of its pages, and what the model made of them is kept with the index.
    @Test func aScannedPageIsFoundByWhatItShows() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let drawer = try drawer(in: folder)
        let store = folder.appendingPathComponent("store", isDirectory: true)
        let shown = ThingsShown()
        let index = SemanticIndex(embedding: ThingsNamed(), folder: store, pictures: shown)
        let built = index.build(roots: [drawer])
        // (The count of pictures and films read by what they show does not take in PDFs.)
        #expect(built.files == 2 && built.pictures == 0 && shown.handed == 2 && index.owedCount == 0)
        #expect(names(index.search("a heron")).first == "scan0042.pdf")
        #expect(names(index.search("blue tulips")).first == "scan0042.pdf")
        #expect(names(index.search("the kettle")).first == "morning.txt")
        // Taken up from the disk: found as before, and nothing is read again.
        let later = ThingsShown()
        let next = SemanticIndex(embedding: ThingsNamed(), folder: store, pictures: later)
        #expect(next.load() && next.owedCount == 0)
        #expect(next.build(roots: [drawer]).filesFound == 0 && later.handed == 0)
        #expect(names(next.search("a heron")).first == "scan0042.pdf")
        // A scanned page stands a little behind a picture that shows the same (`pageOffset`): a page of
        // writing lies closer to any words on its subject than a photograph does to what it shows.
        try picture(showing: "heron", at: drawer.appendingPathComponent("IMG_7.png"))
        #expect(index.build(roots: [drawer]).files == 3)
        let herons = index.search("a heron", holdingBackAlike: nil)
        #expect(names(herons).prefix(2) == ["IMG_7.png", "scan0042.pdf"])
        #expect(herons.count >= 2 && abs((herons[0].score - herons[1].score) - SemanticIndex.pageOffset) < 0.001)
        try FileManager.default.removeItem(at: drawer.appendingPathComponent("IMG_7.png"))
        // Without a picture model the scan is found by its name alone.
        let plain = SemanticIndex(embedding: ThingsNamed(), folder: nil)
        #expect(plain.build(roots: [drawer]).files == 2)
        #expect(names(plain.search("the kettle")).first == "morning.txt" && (plain.search("a heron").first?.score ?? 1) < 0.01)
    }

    /// A PDF read before there was a picture model has its pages looked at when one comes: what was read of
    /// its words stays, and is not read again.
    @Test func aPDFReadBeforeThePictureModelCameHasOnlyItsPagesLookedAt() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let drawer = try drawer(in: folder)
        let named = NamedAndCounted()
        let index = SemanticIndex(embedding: named, folder: nil)
        #expect(index.build(roots: [drawer]).files == 2)
        let before = named.passagesRead
        let shown = ThingsShown()
        index.use(pictures: shown)
        #expect(index.owedCount == 1)
        let second = index.build(roots: [drawer])
        #expect(second.filesFound == 1 && second.files == 2 && shown.handed == 2 && index.owedCount == 0)
        #expect(named.passagesRead == before)
        #expect(names(index.search("a heron")).first == "scan0042.pdf")
        #expect(index.build(roots: [drawer]).filesFound == 0)
        // The model taken away again: the pages' reading goes with it, the words stay.
        index.use(pictures: nil)
        #expect(index.build(roots: [drawer]).filesFound == 0 && named.passagesRead == before)
        #expect((index.search("a heron").first?.score ?? 1) < 0.01)
    }

    /// An index kept before the picture model read scanned pages (an earlier version's) is taken up as it
    /// is, and its PDFs are owed that reading: the next look gives it, without reading their words again.
    @Test func anIndexKeptBeforeScannedPagesWereReadHasThemReadWhenItIsTakenUp() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let drawer = try drawer(in: folder)
        let store = folder.appendingPathComponent("store", isDirectory: true)
        #expect(SemanticIndex(embedding: ThingsNamed(), folder: store, pictures: ThingsShown()).build(roots: [drawer]).files == 2)
        // As the earlier version kept it: no word of the pages, and no picture of the PDF's.
        try EarlierIndex.keep(in: store)
        let file = store.appendingPathComponent("index.json")
        var kept = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let set = try #require(kept["set"] as? String)
        #expect(kept["pages"] as? Bool == true && (kept["pictureFile"] as? [Int])?.count == 2)
        kept["pages"] = nil
        kept["pictureFile"] = [Int]()
        try JSONSerialization.data(withJSONObject: kept).write(to: file)
        try Data().write(to: store.appendingPathComponent("pictures-\(set).bin"))
        let named = NamedAndCounted()
        let shown = ThingsShown()
        let index = SemanticIndex(embedding: named, folder: store, pictures: shown)
        #expect(index.load() && index.status.files == 2 && index.owedCount == 1)
        #expect((index.search("a heron").first?.score ?? 1) < 0.01)
        let done = index.build(roots: [drawer])
        #expect(done.filesFound == 1 && shown.handed == 2 && index.owedCount == 0 && named.passagesRead == 0)
        #expect(names(index.search("a heron")).first == "scan0042.pdf")
        // Kept anew, it is no longer owed anything.
        let next = SemanticIndex(embedding: ThingsNamed(), folder: store, pictures: ThingsShown())
        #expect(next.load() && next.owedCount == 0 && next.build(roots: [drawer]).filesFound == 0)
    }

    /// While the picture model may not be run, a scan is in the index by its name and words and is owed its
    /// pages' reading, which the first look that may run the model gives it; one the model failed on is
    /// owed it until the program starts anew.
    @Test func scannedPagesWaitForThePictureModelAsPicturesDo() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let drawer = try drawer(in: folder)
        let store = folder.appendingPathComponent("store", isDirectory: true)
        let named = NamedAndCounted()
        let shown = ThingsShown()
        let allowed = Switch()
        let index = SemanticIndex(embedding: named, folder: store, pictures: shown)
        index.mayReadPictures = { allowed.isOn }
        let first = index.build(roots: [drawer])
        #expect(first.files == 2 && shown.handed == 0 && index.owedCount == 1)
        #expect(index.build(roots: [drawer]).filesFound == 0)
        let before = named.passagesRead
        allowed.isOn = true
        let second = index.build(roots: [drawer])
        #expect(second.filesFound == 1 && shown.handed == 2 && index.owedCount == 0 && named.passagesRead == before)
        #expect(names(index.search("blue tulips")).first == "scan0042.pdf")
        // A scan the model cannot be run on: owed, and left alone until the program starts anew.
        shown.fails = true
        try scan(showing: ["kettle"], at: drawer.appendingPathComponent("scan0043.pdf"))
        let third = index.build(roots: [drawer])
        #expect(third.files == 3 && index.owedCount == 1 && shown.handed == 3)
        shown.fails = false
        #expect(index.build(roots: [drawer]).filesFound == 0 && shown.handed == 3)
        let later = ThingsShown()
        let next = SemanticIndex(embedding: ThingsNamed(), folder: store, pictures: later)
        #expect(next.load() && next.owedCount == 1)
        #expect(next.build(roots: [drawer]).filesFound == 1 && later.handed == 1 && next.owedCount == 0)
        // (The note names the kettle, the scan shows it: the two stand level.)
        #expect(Set(names(next.search("a kettle", holdingBackAlike: nil)).prefix(2)) == ["morning.txt", "scan0043.pdf"])
    }


    @Test func aFilmsPicturesAreSpreadOverItsLength() {
        #expect(FilmFrames.moments(inSeconds: 60, most: 12, every: 5) == [2.5, 7.5, 12.5, 17.5, 22.5, 27.5, 32.5, 37.5, 42.5, 47.5, 52.5, 57.5])
        // A long film gets no more than the most; a short one, one from its middle.
        #expect(FilmFrames.moments(inSeconds: 3600, most: 4, every: 5) == [450, 1350, 2250, 3150])
        #expect(FilmFrames.moments(inSeconds: 3, most: 12, every: 5) == [1.5])
        #expect(FilmFrames.moments(inSeconds: 0, most: 12, every: 5).isEmpty && FilmFrames.moments(inSeconds: .infinity, most: 12, every: 5).isEmpty)
    }

    /// A real film, two seconds long: red for its first second, blue for its second. A picture from each
    /// half comes out in that half's colour.
    @Test func picturesAreTakenOutOfARealFilm() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let film = folder.appendingPathComponent("two colours.mov")
        let writer = try AVAssetWriter(outputURL: film, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let pictures = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        for number in 0..<20 {
            try await pictures.append(try onePicture(red: number < 10), with: CMTime(value: CMTimeValue(number), timescale: 10))
        }
        pictures.finish()
        writer.endSession(atSourceTime: CMTime(value: 20, timescale: 10))
        await writer.finishWriting()
        #expect(writer.status == .completed, "\(String(describing: writer.error))")

        let frames = await FilmFrames.read(film, most: 2, every: 1, longestSide: 64)
        #expect(frames.count == 2)
        let colours = frames.compactMap { CoreMLPictureEmbedding.points(of: $0, width: 1, height: 1)?.rgb }
        #expect(colours.count == 2)
        if colours.count == 2 {
            #expect(colours[0][0] > 150 && colours[0][2] < 100, "the first half is red: \(colours[0])")
            #expect(colours[1][2] > 150 && colours[1][0] < 100, "the second half is blue: \(colours[1])")
        }
        // The same through the call that waits, off the main thread.
        let waited = await Task.detached { FilmFrames.frames(of: film, most: 2, every: 1, longestSide: 64).count }.value
        #expect(waited == 2)
        // A file that is no film gives none.
        let note = folder.appendingPathComponent("note.mov")
        try Data("not a film".utf8).write(to: note)
        #expect(await FilmFrames.read(note, most: 2, every: 1, longestSide: 64).isEmpty)
    }

    // MARK: The real picture model's parts that need no model

    @Test func aPictureFillsItsPiecesAndKeepsItsShape() throws {
        // 640 by 480 at 140 pieces: scaled up a little, each side down to a whole number of pieces of 48 points.
        var size = try #require(PictureSizing.target(height: 480, width: 640, budget: 140))
        #expect(size.height == 480 && size.width == 624)
        size = try #require(PictureSizing.target(height: 1000, width: 1000, budget: 70))
        #expect(size.height == 384 && size.width == 384)
        // A small picture is made larger to fill them.
        size = try #require(PictureSizing.target(height: 16, width: 16, budget: 140))
        #expect(size.height == 528 && size.width == 528)
        // Long and thin: one piece high, and no longer than all the pieces in a row.
        size = try #require(PictureSizing.target(height: 20, width: 4000, budget: 140))
        #expect(size.height == 48 && size.width == 6720)
        size = try #require(PictureSizing.target(height: 4000, width: 20, budget: 140))
        #expect(size.height == 6720 && size.width == 48)
        #expect(PictureSizing.target(height: 0, width: 300, budget: 140) == nil)
        #expect(PictureSizing.target(height: 300, width: 300, budget: 0) == nil)
        // Whatever the shape: whole pieces, and never more than the budget.
        for budget in [70, 140, 280] {
            for (height, width) in [(3024, 4032), (4032, 3024), (1080, 1920), (900, 1440), (2532, 1170), (100, 3000), (333, 777), (48, 48), (5000, 4999)] {
                let made = try #require(PictureSizing.target(height: height, width: width, budget: budget))
                #expect(made.height % 48 == 0 && made.width % 48 == 0 && made.height > 0 && made.width > 0)
                #expect((made.height / 48) * (made.width / 48) <= budget)
            }
        }
    }

    @Test func aPicturesPointsAreItsColoursRowByRowFromTheTop() throws {
        // Sixteen points across: the left half red, the top right quarter blue, the bottom right quarter left
        // see-through (it comes out white). Drawn at another size and shape, each part stays where it was.
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 16))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 8, y: 8, width: 8, height: 8))
        let image = try #require(context.makeImage())
        let drawn = try #require(CoreMLPictureEmbedding.points(of: image, width: 96, height: 48))
        #expect(drawn.width == 96 && drawn.height == 48 && drawn.rgb.count == 96 * 48 * 3)
        // (The middle of each part, away from where the colours meet.)
        func isNear(_ x: Int, _ y: Int, _ colour: [Int]) -> Bool {
            let point = drawn.rgb[((y * 96 + x) * 3)..<((y * 96 + x) * 3 + 3)].map(Int.init)
            return zip(point, colour).allSatisfy { abs($0 - $1) <= 6 }
        }
        #expect(isNear(24, 12, [255, 0, 0]))
        #expect(isNear(24, 36, [255, 0, 0]))
        #expect(isNear(72, 12, [0, 0, 255]))
        #expect(isNear(72, 36, [255, 255, 255]))
        #expect(CoreMLPictureEmbedding.points(of: image, width: 0, height: 10) == nil)
    }

    @Test func halfPrecisionNumbersAreReadAsTheyStand() {
        // 1, -2, 0.5 and 0 as 16-bit floats, lowest byte first.
        let halves = Data([0x00, 0x3C, 0x00, 0xC0, 0x00, 0x38, 0x00, 0x00])
        #expect(CoreMLPictureEmbedding.floats(fromHalves: halves) == [1, -2, 0.5, 0])
        #expect(CoreMLPictureEmbedding.floats(fromHalves: Data()).isEmpty)
        // And written: half the room, and back to within a part in a thousand.
        let numbers: [Float] = [0.031, -0.72, 0.5, 1, 0, -0.0004, 0.123456]
        let kept = HalfFloats.data(numbers)
        #expect(kept.count == numbers.count * 2)
        let back = HalfFloats.floats(kept)
        #expect(back.count == numbers.count)
        #expect(zip(back, numbers).allSatisfy { abs($0 - $1) <= max(abs($1) * 0.001, 0.000001) })
        #expect(HalfFloats.data([]).isEmpty)
    }

    /// The real model leaves small pictures alone (icons, buttons): only the size is asked here, no model.
    @Test func aSmallPictureIsNotReadByWhatItShows() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let icon = folder.appendingPathComponent("icon.png"), photo = folder.appendingPathComponent("photo.png")
        try picture(showing: "heron", at: icon, side: 128)
        try picture(showing: "heron", at: photo, side: 240)
        #expect(CoreMLPictureEmbedding.points(of: icon, budget: 140) == nil)
        let read = try #require(CoreMLPictureEmbedding.points(of: photo, budget: 140))
        // (240 points square at 140 pieces: 528 square, eleven pieces a side.)
        #expect(read.width == 528 && read.height == 528)
        #expect(CoreMLPictureEmbedding.points(of: folder.appendingPathComponent("missing.png"), budget: 140) == nil)
    }

    @Test func aFolderWithoutAPictureModelIsNone() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(CoreMLPictureEmbedding(folder: folder) == nil)
        try Data("{\"name\": \"half a model\"}".utf8).write(to: folder.appendingPathComponent("picture.json"))
        #expect(CoreMLPictureEmbedding(folder: folder) == nil)
        #expect(CoreMLPictureEmbedding.first(in: folder) == nil)
    }
}
