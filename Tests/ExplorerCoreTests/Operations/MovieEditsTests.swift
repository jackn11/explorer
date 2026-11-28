import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import Testing
@testable import ExplorerCore

/// Turning and trimming movies, on silent movies made here in a throwaway folder. Nothing is played.
@MainActor @Suite(.serialized) struct MovieEditsTests {
    private let folder: URL

    /// The folder is only named here: it is made by the first movie a test asks for (`movie`), so the
    /// tests that touch no file leave none behind. (Made here, it stayed after each of those: twenty
    /// empty folders in the temporary folder by the end of 2026-11-26.)
    init() {
        folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-movies-\(UUID().uuidString)", isDirectory: true)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    private func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    /// A silent movie 320 by 240, two seconds long at ten pictures a second, each picture one shade of grey.
    @concurrent private nonisolated static func makeMovie(at url: URL) async throws {
        let width = 320, height = 240
        let writer = try AVAssetWriter(outputURL: url, fileType: url.pathExtension == "mp4" ? .mp4 : .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<20 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var made: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &made)
            guard let pixels = made else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(pixels, [])
            if let base = CVPixelBufferGetBaseAddress(pixels) { memset(base, Int32(40 + frame * 10), CVPixelBufferGetDataSize(pixels)) }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            guard adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10)) else {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 20, timescale: 10))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private func movie(_ name: String) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try await Self.makeMovie(at: url)
        return url
    }

    /// The mark for a quarter turn: to the left the top left corner goes to the bottom left, to the right
    /// to the top right (a movie's y grows downwards), and one after the other is no turn at all.
    @Test func theMarkForAQuarterTurnPutsThePictureBackInItsCorner() {
        let size = CGSize(width: 320, height: 240)
        let whole = CGRect(origin: .zero, size: size)
        let left = MovieEdits.turned(.identity, size: size, clockwise: false)
        #expect(whole.applying(left) == CGRect(x: 0, y: 0, width: 240, height: 320))
        #expect(CGPoint.zero.applying(left) == CGPoint(x: 0, y: 320))
        let right = MovieEdits.turned(.identity, size: size, clockwise: true)
        #expect(whole.applying(right) == CGRect(x: 0, y: 0, width: 240, height: 320))
        #expect(CGPoint.zero.applying(right) == CGPoint(x: 240, y: 0))
        let back = MovieEdits.turned(left, size: size, clockwise: true)
        #expect(whole.applying(back) == whole)
        #expect(CGPoint(x: 320, y: 0).applying(back) == CGPoint(x: 320, y: 0))
        // Twice the same way is upside down, in the same corner.
        let over = MovieEdits.turned(left, size: size, clockwise: false)
        #expect(whole.applying(over) == whole)
        #expect(CGPoint.zero.applying(over) == CGPoint(x: 320, y: 240))
    }

    @Test func whichFilesCanBeTurnedAndTrimmed() {
        #expect(MovieEdits.isMovie(URL(fileURLWithPath: "/fixtures/a/clip.mov")))
        #expect(MovieEdits.isMovie(URL(fileURLWithPath: "/fixtures/a/clip.MP4")))
        #expect(!MovieEdits.isMovie(URL(fileURLWithPath: "/fixtures/a/photo.png")))
        #expect(!MovieEdits.isMovie(URL(fileURLWithPath: "/fixtures/a/song.m4a")))
        #expect(MovieEdits.writableType(of: URL(fileURLWithPath: "/fixtures/a/song.m4a")) == .m4a)
        #expect(MovieEdits.writableType(of: URL(fileURLWithPath: "/fixtures/a/clip.m4v")) == .m4v)
        #expect(MovieEdits.writableType(of: URL(fileURLWithPath: "/fixtures/a/song.mp3")) == nil)
        #expect(MovieEdits.writableType(of: URL(fileURLWithPath: "/fixtures/a/clip.avi")) == nil)
    }

    /// A movie is turned by its mark alone: it is shown a quarter turn on, as long as before, in the same
    /// file, with nothing left beside it; turned back it is as it was shown.
    @Test func aMovieIsTurnedInItsFileAndBackAgain() async throws {
        defer { cleanUp() }
        let clip = try await movie("clip.mov")
        #expect(await MovieEdits.shownSize(of: clip) == CGSize(width: 320, height: 240))
        let length = try #require(await MovieEdits.duration(of: clip))
        #expect(abs(length - 2) < 0.11)
        try await MovieEdits.rotate(clip, clockwise: false)
        #expect(await MovieEdits.shownSize(of: clip) == CGSize(width: 240, height: 320))
        #expect(abs((await MovieEdits.duration(of: clip) ?? 0) - length) < 0.11)
        #expect(names() == ["clip.mov"])
        try await MovieEdits.rotate(clip, clockwise: true)
        #expect(await MovieEdits.shownSize(of: clip) == CGSize(width: 320, height: 240))
        // An MP4 too; what is no movie is refused, and nothing is left behind.
        let other = try await movie("other.mp4")
        try await MovieEdits.rotate(other, clockwise: true)
        #expect(await MovieEdits.shownSize(of: other) == CGSize(width: 240, height: 320))
        let text = folder.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: text)
        await #expect(throws: FileChangeError.self) { try await MovieEdits.rotate(text, clockwise: false) }
        let fake = folder.appendingPathComponent("fake.mov")
        try Data("not a movie".utf8).write(to: fake)
        await #expect(throws: FileChangeError.self) { try await MovieEdits.rotate(fake, clockwise: false) }
        #expect(names() == ["clip.mov", "fake.mov", "notes.txt", "other.mp4"])
    }

    /// A part is cut out as a new clip beside the movie, named after it; the movie stays as it is.
    @Test func aPartIsCutOutAsANewClipBesideTheMovie() async throws {
        defer { cleanUp() }
        let clip = try await movie("clip.mov")
        let before = try Data(contentsOf: clip)
        let part = try await MovieEdits.trim(clip, from: 0.5, to: 1.5)
        #expect(part.lastPathComponent == "clip Trimmed.mov")
        #expect(abs((await MovieEdits.duration(of: part) ?? 0) - 1) < 0.15)
        #expect(await MovieEdits.shownSize(of: part) == CGSize(width: 320, height: 240))
        #expect(try Data(contentsOf: clip) == before)
        #expect(try await MovieEdits.trim(clip, from: 0, to: 1).lastPathComponent == "clip Trimmed 2.mov")
        // Nothing between the two points, and a kind of file that cannot be written: refused.
        await #expect(throws: FileChangeError.self) { try await MovieEdits.trim(clip, from: 1, to: 1) }
        await #expect(throws: FileChangeError.self) { try await MovieEdits.trim(URL(fileURLWithPath: "/fixtures/a/song.mp3"), from: 0, to: 1) }
        #expect(names() == ["clip Trimmed 2.mov", "clip Trimmed.mov", "clip.mov"])
    }

    /// Through the app's file changes: Rotate Left turns a movie and Undo turns it back; Trim in the
    /// movie's place sends the whole movie to the Trash, and Undo brings it back.
    @Test func turningAndTrimmingAreUndone() async throws {
        defer { cleanUp() }
        let clip = try await movie("clip.mov")
        let trash = folder.appendingPathComponent("trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        // (A Trash that, like the real one, gives a second item of a name another name.)
        let operations = FileOperations(trash: { item in
            var place = trash.appendingPathComponent(item.lastPathComponent)
            var count = 2
            while FileManager.default.fileExists(atPath: place.path) {
                place = trash.appendingPathComponent("\(item.deletingPathExtension().lastPathComponent) \(count).\(item.pathExtension)")
                count += 1
            }
            try FileManager.default.moveItem(at: item, to: place)
            return place
        })
        try await operations.rotate([clip], clockwise: false)
        #expect(await MovieEdits.shownSize(of: clip) == CGSize(width: 240, height: 320))
        #expect(operations.undoManager.undoActionName == "Rotate Left")
        operations.undoManager.undo()
        await operations.idle()
        #expect(await MovieEdits.shownSize(of: clip) == CGSize(width: 320, height: 240))

        // A new clip: Undo moves it to the Trash.
        let part = try await operations.trim(clip, from: 0, to: 1, replacing: false)
        #expect(part.lastPathComponent == "clip Trimmed.mov")
        #expect(operations.undoManager.undoActionName == "Trim")
        operations.undoManager.undo()
        await operations.idle()
        #expect(!FileManager.default.fileExists(atPath: part.path))
        try FileManager.default.removeItem(at: trash.appendingPathComponent("clip Trimmed.mov"))

        // In the movie's place: the part has the movie's name, the whole movie is in the Trash.
        let replaced = try await operations.trim(clip, from: 0.5, to: 1.5, replacing: true)
        #expect(replaced == clip)
        #expect(abs((await MovieEdits.duration(of: clip) ?? 0) - 1) < 0.15)
        #expect(abs((await MovieEdits.duration(of: trash.appendingPathComponent("clip.mov")) ?? 0) - 2) < 0.11)
        #expect(names() == ["clip.mov", "trash"])
        operations.undoManager.undo()
        await operations.idle()
        // The whole movie is back, and the part is in the Trash under a name of its own.
        #expect(abs((await MovieEdits.duration(of: clip) ?? 0) - 2) < 0.11)
        #expect(names() == ["clip.mov", "trash"])
        #expect(abs((await MovieEdits.duration(of: trash.appendingPathComponent("clip 2.mov")) ?? 0) - 1) < 0.15)
    }
}
