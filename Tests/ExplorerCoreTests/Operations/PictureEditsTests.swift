import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ExplorerCore

/// Turning pictures and making PDFs of them, on pictures made here in a throwaway folder.
@MainActor @Suite(.serialized) struct PictureEditsTests {
    private let folder: URL

    init() throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-pictures-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    // A picture 60 wide and 40 high with a block of its own colour in each corner:
    // red at the top left, green at the top right, blue at the bottom left, white at the bottom right.
    private static let colours: [(name: String, rgb: [CGFloat])] = [("red", [1, 0, 0]), ("green", [0, 1, 0]), ("blue", [0, 0, 1]), ("white", [1, 1, 1])]

    private func picture(alpha: Bool = false) throws -> CGImage {
        let info = (alpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 60, height: 40))
        // (A drawing's origin is at its lower left.)
        let blocks: [(CGRect, [CGFloat])] = [(CGRect(x: 0, y: 20, width: 20, height: 20), [1, 0, 0]), (CGRect(x: 40, y: 20, width: 20, height: 20), [0, 1, 0]),
                                             (CGRect(x: 0, y: 0, width: 20, height: 20), [0, 0, 1]), (CGRect(x: 40, y: 0, width: 20, height: 20), [1, 1, 1])]
        for (rect, rgb) in blocks {
            context.setFillColor(CGColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1))
            context.fill(rect)
        }
        return try #require(context.makeImage())
    }

    @discardableResult
    private func write(_ image: CGImage, _ name: String, _ type: UTType, properties: [CFString: Any] = [:]) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        var all = properties
        all[kCGImageDestinationLossyCompressionQuality] = 1.0
        CGImageDestinationAddImage(destination, image, all as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    /// The file's picture as it is shown (its mark for the way up applied): its size and the colour in
    /// each corner (top left, top right, bottom left, bottom right).
    private func shown(_ url: URL) throws -> (size: [Int], corners: [String]) {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 60]
        let image = try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary))
        let width = image.width, height = image.height
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        func colour(_ x: Int, _ yFromTop: Int) -> String {
            // (The drawing's memory starts with its top row.)
            let offset = (yFromTop * width + x) * 4
            let rgb = [CGFloat(data[offset]) / 255, CGFloat(data[offset + 1]) / 255, CGFloat(data[offset + 2]) / 255]
            return Self.colours.min { a, b in
                zip(a.rgb, rgb).map { abs($0 - $1) }.reduce(0, +) < zip(b.rgb, rgb).map { abs($0 - $1) }.reduce(0, +)
            }!.name
        }
        return ([width, height], [colour(10, 10), colour(width - 10, 10), colour(10, height - 10), colour(width - 10, height - 10)])
    }

    private func mark(_ url: URL) -> UInt32 {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return 0 }
        return (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
    }

    private func stored(_ url: URL) -> [Int] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return [] }
        return [image.width, image.height]
    }

    // MARK: Convert Image

    /// Finder's Convert Image: a copy in another format beside the picture, named after it, the right way
    /// up, never larger than the size asked for (and never larger than it is); what the picture says about
    /// itself goes along only when that is asked. The original stays as it is.
    @Test func aPictureIsConvertedBesideItselfAtTheSizeAskedFor() throws {
        defer { cleanUp() }
        // A picture 800 by 400, with a mark that it is to be shown a quarter turn on, and a camera's name.
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 800, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 400))
        let wide = try #require(context.makeImage())
        let tiff: [CFString: Any] = [kCGImagePropertyTIFFModel: "Test Camera"]
        let original = try write(wide, "Holiday.tiff", .tiff, properties: [kCGImagePropertyOrientation: 6, kCGImagePropertyTIFFDictionary: tiff])
        let before = try Data(contentsOf: original)

        func facts(_ url: URL) -> (type: String?, size: [Int], mark: UInt32, camera: String?) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return (nil, [], 0, nil) }
            let properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
            let camera = (properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String
            return (CGImageSourceGetType(source) as String?, stored(url), (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1, camera)
        }

        // Small: the longest side is 320, the picture stands upright (so it is 160 wide), details kept.
        let small = try PictureEdits.convert(original, to: .jpeg, size: .small)
        #expect(small.lastPathComponent == "Holiday.jpeg")
        #expect(facts(small).type == "public.jpeg")
        #expect(facts(small).size == [160, 320])
        #expect(facts(small).mark == 1)
        #expect(facts(small).camera == "Test Camera")
        // Again: nothing is replaced, the next free name is taken.
        let again = try PictureEdits.convert(original, to: .jpeg, size: .medium, keepsDetails: false)
        #expect(again.lastPathComponent == "Holiday 2.jpeg")
        #expect(facts(again).size == [320, 640])
        #expect(facts(again).camera == nil)
        // Actual size, and a size larger than the picture: as large as it is, never larger.
        let png = try PictureEdits.convert(original, to: .png)
        #expect(png.lastPathComponent == "Holiday.png")
        #expect(facts(png).type == "public.png")
        #expect(facts(png).size == [400, 800])
        let large = try PictureEdits.convert(original, to: .heif, size: .large)
        #expect(large.lastPathComponent == "Holiday.heic")
        #expect(facts(large).size == [400, 800])
        // The original is as it was.
        #expect(try Data(contentsOf: original) == before)
        // What is not a picture is refused, and nothing is left behind.
        let text = folder.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: text)
        #expect(throws: FileChangeError.self) { try PictureEdits.convert(text, to: .jpeg) }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(names == ["Holiday 2.jpeg", "Holiday.heic", "Holiday.jpeg", "Holiday.png", "Holiday.tiff", "notes.txt"])
        #expect(PictureEdits.Format.allCases.map(\.title) == ["JPEG", "PNG", "HEIF"])
        #expect(PictureEdits.Size.allCases.map(\.title) == ["Small", "Medium", "Large", "Actual Size"])
    }

    /// Finder's Remove Background: a PNG beside the picture, named after it, as large as it is, with what
    /// is around the subject made clear; a picture with nothing in it is refused and leaves nothing behind.
    @Test func theBackgroundIsRemovedAroundThePicturesSubject() throws {
        defer { cleanUp() }
        // A shaded ball in the middle of a plain wall.
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.86, green: 0.88, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        let colours = [CGColor(srgbRed: 1, green: 0.75, blue: 0.3, alpha: 1), CGColor(srgbRed: 0.75, green: 0.2, blue: 0.05, alpha: 1)] as CFArray
        let shade = try #require(CGGradient(colorsSpace: space, colors: colours, locations: [0, 1]))
        context.saveGState()
        context.addEllipse(in: CGRect(x: 200, y: 100, width: 200, height: 200))
        context.clip()
        context.drawRadialGradient(shade, startCenter: CGPoint(x: 270, y: 240), startRadius: 5, endCenter: CGPoint(x: 300, y: 200), endRadius: 110, options: [])
        context.restoreGState()
        let original = try write(try #require(context.makeImage()), "Ball.jpeg", .jpeg)

        let made = try PictureEdits.removeBackground(of: original)
        #expect(made.lastPathComponent == "Ball Background Removed.png")
        #expect(stored(made) == [600, 400])
        // Clear in the corners, there in the middle of the ball.
        let source = try #require(CGImageSourceCreateWithURL(made as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let read = try #require(CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 600 * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        read.draw(image, in: CGRect(x: 0, y: 0, width: 600, height: 400))
        let data = try #require(read.data).assumingMemoryBound(to: UInt8.self)
        func alpha(_ x: Int, _ y: Int) -> UInt8 { data[(y * 600 + x) * 4 + 3] }
        #expect(alpha(5, 5) == 0 && alpha(594, 5) == 0 && alpha(5, 394) == 0 && alpha(594, 394) == 0)
        #expect(alpha(300, 200) == 255)
        // Once more: the next free name.
        #expect(try PictureEdits.removeBackground(of: original).lastPathComponent == "Ball Background Removed 2.png")

        // A plain wall has no subject: refused, and nothing is left behind.
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        let wall = try write(try #require(context.makeImage()), "Wall.png", .png)
        #expect(throws: FileChangeError.self) { try PictureEdits.removeBackground(of: wall) }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(names == ["Ball Background Removed 2.png", "Ball Background Removed.png", "Ball.jpeg", "Wall.png"])
    }

    /// Through the app's file changes: the copies are made, and Undo moves them to the Trash.
    @Test func convertingIsUndone() async throws {
        defer { cleanUp() }
        let a = try write(try picture(), "a.png", .png), b = try write(try picture(), "b.png", .png)
        let trash = folder.appendingPathComponent("trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let operations = FileOperations(trash: { item in
            let place = trash.appendingPathComponent(item.lastPathComponent)
            try FileManager.default.moveItem(at: item, to: place)
            return place
        })
        let made = try await operations.convertPictures([a, b], to: .jpeg)
        #expect(made.map(\.lastPathComponent) == ["a.jpeg", "b.jpeg"])
        #expect(operations.undoManager.undoActionName == "Convert Image")
        operations.undoManager.undo()
        await operations.idle()
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).sorted() == ["a.jpeg", "b.jpeg"])
        #expect(!FileManager.default.fileExists(atPath: made[0].path))
        #expect(FileManager.default.fileExists(atPath: a.path) && FileManager.default.fileExists(atPath: b.path))
    }

    @Test func aPNGIsTurnedPixelByPixel() throws {
        defer { cleanUp() }
        let url = try write(try picture(alpha: true), "corners.png", .png)
        #expect(try shown(url).corners == ["red", "green", "blue", "white"])
        try PictureEdits.rotate(url, clockwise: false)
        // To the left: what was at the top right is at the top left now.
        #expect(try shown(url).size == [40, 60])
        #expect(try shown(url).corners == ["green", "white", "red", "blue"])
        #expect(stored(url) == [40, 60])
        #expect(mark(url) == 1)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.png.identifier)
        try PictureEdits.rotate(url, clockwise: true)
        #expect(try shown(url).size == [60, 40])
        #expect(try shown(url).corners == ["red", "green", "blue", "white"])
        try PictureEdits.rotate(url, clockwise: true)
        #expect(try shown(url).corners == ["blue", "red", "white", "green"])
        // Four turns one way are no turn.
        for _ in 0..<3 { try PictureEdits.rotate(url, clockwise: true) }
        #expect(try shown(url).corners == ["red", "green", "blue", "white"])
        // Nothing is left beside it.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["corners.png"])
    }

    @Test func aJPEGKeepsItsPictureDataAndOnlyItsMarkChanges() throws {
        defer { cleanUp() }
        let url = try write(try picture(), "corners.jpg", .jpeg)
        #expect(try shown(url).corners == ["red", "green", "blue", "white"])
        try PictureEdits.rotate(url, clockwise: false)
        // The picture is shown turned, and the data in the file is the picture as it was.
        #expect(try shown(url).size == [40, 60])
        #expect(try shown(url).corners == ["green", "white", "red", "blue"])
        #expect(stored(url) == [60, 40])
        #expect(mark(url) == CGImagePropertyOrientation.left.rawValue)
        try PictureEdits.rotate(url, clockwise: false)
        #expect(mark(url) == CGImagePropertyOrientation.down.rawValue)
        #expect(try shown(url).corners == ["white", "blue", "green", "red"])
        try PictureEdits.rotate(url, clockwise: false)
        try PictureEdits.rotate(url, clockwise: false)
        #expect(mark(url) == 1)
        #expect(try shown(url).corners == ["red", "green", "blue", "white"])
        #expect(stored(url) == [60, 40])
    }

    @Test func theMarksGoRoundAsTheyShould() {
        defer { cleanUp() }
        // To the left: up, left, down, right; mirrored pictures stay mirrored.
        #expect(PictureEdits.turned(.up, clockwise: false) == .left)
        #expect(PictureEdits.turned(.left, clockwise: false) == .down)
        #expect(PictureEdits.turned(.down, clockwise: false) == .right)
        #expect(PictureEdits.turned(.right, clockwise: false) == .up)
        #expect(PictureEdits.turned(.up, clockwise: true) == .right)
        #expect(PictureEdits.turned(.upMirrored, clockwise: false) == .leftMirrored)
        #expect(PictureEdits.turned(.leftMirrored, clockwise: true) == .upMirrored)
    }

    /// A PNG that carries a mark of its own (a mirrored one) comes out as it was shown, turned.
    @Test func aMarkedPictureIsTurnedFromTheWayItWasShown() throws {
        defer { cleanUp() }
        let url = try write(try picture(), "marked.png", .png, properties: [kCGImagePropertyOrientation: CGImagePropertyOrientation.upMirrored.rawValue])
        guard mark(url) == CGImagePropertyOrientation.upMirrored.rawValue else { return }   // the format kept no mark: nothing to test
        // Shown mirrored: green is at the top left.
        #expect(try shown(url).corners == ["green", "red", "white", "blue"])
        try PictureEdits.rotate(url, clockwise: false)
        #expect(try shown(url).corners == ["red", "blue", "green", "white"])
        #expect(mark(url) == 1)
    }

    @Test func tagsAndTheDateCreatedStayWithTheTurnedPicture() throws {
        defer { cleanUp() }
        var url = try write(try picture(), "tagged.png", .png)
        var values = URLResourceValues()
        values.tagNames = ["Red"]
        values.creationDate = Date(timeIntervalSince1970: 1_600_000_000)
        try url.setResourceValues(values)
        try PictureEdits.rotate(url, clockwise: false)
        var again = url
        again.removeAllCachedResourceValues()
        let now = try again.resourceValues(forKeys: [.tagNamesKey, .creationDateKey])
        #expect(now.tagNames == ["Red"])
        #expect(now.creationDate == Date(timeIntervalSince1970: 1_600_000_000))
    }

    @Test func whatIsNotAPictureIsLeftAsItIs() throws {
        defer { cleanUp() }
        let url = folder.appendingPathComponent("words.png")
        try Data("not a picture".utf8).write(to: url)
        #expect(throws: FileChangeError.self) { try PictureEdits.rotate(url, clockwise: false) }
        #expect(try Data(contentsOf: url) == Data("not a picture".utf8))
        #expect(throws: FileChangeError.notFound(folder.appendingPathComponent("gone.png"))) {
            try PictureEdits.rotate(folder.appendingPathComponent("gone.png"), clockwise: false)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["words.png"])
    }

    @Test func aPDFIsMadeOfThePicturesAPageEachAndNothingIsReplaced() throws {
        defer { cleanUp() }
        let first = try write(try picture(), "first.png", .png)
        let second = try write(try picture(), "second.jpg", .jpeg)
        try PictureEdits.rotate(second, clockwise: false)      // shown 40 by 60
        let made = try PictureEdits.makePDF(of: [first, second])
        #expect(made.lastPathComponent == "first.pdf")
        let document = try #require(CGPDFDocument(made as CFURL))
        #expect(document.numberOfPages == 2)
        #expect(document.page(at: 1)?.getBoxRect(.mediaBox).size == CGSize(width: 60, height: 40))
        #expect(document.page(at: 2)?.getBoxRect(.mediaBox).size == CGSize(width: 40, height: 60))
        // The name is taken now: the next one gets a number, and the first PDF is as it was.
        let before = try Data(contentsOf: made)
        let another = try PictureEdits.makePDF(of: [first])
        #expect(another.lastPathComponent == "first 2.pdf")
        #expect(try Data(contentsOf: made) == before)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["first.png", "second.jpg", "first.pdf", "first 2.pdf"])
        // Of nothing that is a picture, no PDF is made and nothing is left behind.
        let words = folder.appendingPathComponent("words.txt")
        try Data("words".utf8).write(to: words)
        #expect(throws: FileChangeError.self) { try PictureEdits.makePDF(of: [words]) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 5)
    }

    @Test func turningIsUndoneAndDoneAgainUnderFindersNames() async throws {
        defer { cleanUp() }
        let url = try write(try picture(), "undo.png", .png)
        let trash = folder.appendingPathComponent("trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let operations = FileOperations(trash: { item in
            let place = trash.appendingPathComponent(item.lastPathComponent)
            try FileManager.default.moveItem(at: item, to: place)
            return place
        })
        try await operations.rotate([url], clockwise: false)
        #expect(try shown(url).corners == ["green", "white", "red", "blue"])
        #expect(operations.undoManager.undoActionName == "Rotate Left")
        operations.undoManager.undo()
        await operations.idle()
        #expect(try shown(url).corners == ["red", "green", "blue", "white"])
        #expect(operations.undoManager.redoActionName == "Rotate Left")
        operations.undoManager.redo()
        await operations.idle()
        #expect(try shown(url).corners == ["green", "white", "red", "blue"])

        // Create PDF: undo moves the PDF to the Trash.
        let made = try await operations.createPDF(from: [url])
        #expect(made.lastPathComponent == "undo.pdf")
        #expect(operations.undoManager.undoActionName == "Create PDF")
        operations.undoManager.undo()
        await operations.idle()
        #expect(!FileManager.default.fileExists(atPath: made.path))
        #expect(FileManager.default.fileExists(atPath: trash.appendingPathComponent("undo.pdf").path))
    }
}
