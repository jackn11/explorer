import AppKit
import Foundation
import Synchronization
import Testing
@testable import ExplorerSystem

/// The thumbnail loader: on the system's generator with files made in a scratch folder, and on a stand-in
/// that holds requests so the limit of four and cancellation can be seen.
@Suite struct ThumbnailLoaderTests {
    /// A PNG drawn here: a red field with a blue box.
    static func drawPNG(width: Int, height: Int) throws -> Data {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.systemRed.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSColor.systemBlue.setFill()
        NSRect(x: width / 8, y: height / 8, width: width / 3, height: height / 3).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    // MARK: The system's generator

    @Test func aPictureGetsAThumbnailThatFitsTheSizeAskedFor() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let picture = folder.url.appendingPathComponent("picture.png")
        try Self.drawPNG(width: 400, height: 300).write(to: picture)
        let loader = ThumbnailLoader()
        let image = try #require(await loader.thumbnail(forFileAt: picture, size: CGSize(width: 64, height: 64), scale: 2))
        // 64 points at 2 pixels per point. The picture is drawn as an icon (a thin frame around it, as
        // Finder's are) on a canvas that fits the size asked for; the generator may hand back the whole
        // square with the framed picture in it, so the picture's own four-to-three shape is not the
        // canvas's.
        #expect(image.width <= 128 && image.height <= 128)
        #expect(image.width >= 100)
        #expect(image.width >= image.height)
    }

    @Test func aFileWithoutAThumbnailGivesNil() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let unknown = folder.url.appendingPathComponent("blob.explorerunknown")
        try Data([0, 1, 2, 3]).write(to: unknown)
        let loader = ThumbnailLoader()
        let size = CGSize(width: 64, height: 64)
        #expect(await loader.thumbnail(forFileAt: unknown, size: size, scale: 2) == nil)
        // A folder has no thumbnail either, nor has a place where nothing is.
        #expect(await loader.thumbnail(forFileAt: folder.url, size: size, scale: 2) == nil)
        #expect(await loader.thumbnail(forFileAt: folder.url.appendingPathComponent("nothing-here.png"), size: size, scale: 2) == nil)
        // Sizes that make no sense are not even asked for.
        #expect(await loader.thumbnail(forFileAt: unknown, size: .zero, scale: 2) == nil)
        #expect(await loader.thumbnail(forFileAt: unknown, size: size, scale: 0) == nil)
    }

    @Test func aCancelledRequestToTheSystemReturns() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let picture = folder.url.appendingPathComponent("picture.png")
        try Self.drawPNG(width: 1200, height: 900).write(to: picture)
        let loader = ThumbnailLoader()
        let task = Task { await loader.thumbnail(forFileAt: picture, size: CGSize(width: 512, height: 512), scale: 2) }
        task.cancel()
        // Whether the picture was made before the cancellation arrived or not, the caller gets an answer,
        // and the loader is free for the next request.
        _ = await task.value
        #expect(await loader.thumbnail(forFileAt: picture, size: CGSize(width: 32, height: 32), scale: 1) != nil)
    }

    // MARK: A stand-in that holds requests

    /// Records the requests it is given and answers one only when the test says so.
    private final class HeldSource: ThumbnailSource, Sendable {
        private struct State {
            var completions: [String: @Sendable (CGImage?) -> Void] = [:]
            var started: [String] = []
            var cancelled: [String] = []
            var mostAtOnce = 0
        }

        private struct Request: ThumbnailRequest {
            let source: HeldSource
            let name: String
            func cancel() { source.cancelled(name) }
        }

        private let state = Mutex(State())

        func generate(url: URL, size: CGSize, scale: CGFloat, completion: @escaping @Sendable (CGImage?) -> Void) -> any ThumbnailRequest {
            let name = url.lastPathComponent
            state.withLock { state in
                state.completions[name] = completion
                state.started.append(name)
                state.mostAtOnce = max(state.mostAtOnce, state.completions.count)
            }
            return Request(source: self, name: name)
        }

        private func cancelled(_ name: String) {
            // A cancelled request is no longer with the generator; like the real one, it need not answer.
            state.withLock { state in
                state.cancelled.append(name)
                state.completions[name] = nil
            }
        }

        /// Answers the request for the file of that name.
        func finish(_ name: String, with image: CGImage?) {
            let completion = state.withLock { $0.completions.removeValue(forKey: name) }
            completion?(image)
        }

        var started: [String] { state.withLock { $0.started } }
        var cancelledNames: [String] { state.withLock { $0.cancelled } }
        var inFlight: [String] { state.withLock { $0.completions.keys.sorted() } }
        var mostAtOnce: Int { state.withLock { $0.mostAtOnce } }
    }

    private static func pixel() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try #require(context.makeImage())
    }

    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/nowhere/" + name) }

    @Test func neverMoreThanFourRequestsAreWithTheGeneratorAtOnce() async throws {
        let source = HeldSource()
        let loader = ThumbnailLoader(source: source)
        let image = try Self.pixel()
        let names = (0..<12).map { "file\($0)" }
        let tasks = names.map { name in
            Task { await loader.thumbnail(forFileAt: url(name), size: CGSize(width: 16, height: 16), scale: 1) }
        }
        #expect(await waitUntil { source.inFlight.count == 4 })
        await settle()
        // Four are being made; the other eight have not been started.
        #expect(source.started.count == 4)
        // Each one that finishes lets exactly one more through, until all twelve are done.
        var finished = 0
        while finished < names.count {
            let next = try #require(source.inFlight.first)
            source.finish(next, with: image)
            finished += 1
            let expected = min(names.count, finished + 4)
            #expect(await waitUntil { source.started.count == expected })
            #expect(source.inFlight.count <= 4)
        }
        for task in tasks {
            #expect(await task.value != nil)
        }
        #expect(source.mostAtOnce == 4)
        #expect(Set(source.started) == Set(names))
        #expect(source.cancelledNames.isEmpty)
    }

    @Test func aCancelledTaskTakesItsRequestBackAndFreesItsPlace() async throws {
        let source = HeldSource()
        let loader = ThumbnailLoader(source: source, limit: 1)
        let size = CGSize(width: 16, height: 16)
        let running = Task { await loader.thumbnail(forFileAt: url("running"), size: size, scale: 1) }
        #expect(await waitUntil { source.inFlight == ["running"] })
        let waiting = Task { await loader.thumbnail(forFileAt: url("waiting"), size: size, scale: 1) }
        await settle()
        #expect(source.started == ["running"])

        // The request under way is cancelled: the generator is told, the caller gets nil without the
        // generator ever answering, and the one that waited takes the free place.
        running.cancel()
        #expect(await running.value == nil)
        #expect(source.cancelledNames == ["running"])
        #expect(await waitUntil { source.started == ["running", "waiting"] })
        source.finish("waiting", with: try Self.pixel())
        #expect(await waiting.value != nil)
    }

    @Test func aTaskCancelledWhileItWaitsNeverStartsARequest() async throws {
        let source = HeldSource()
        let loader = ThumbnailLoader(source: source, limit: 1)
        let size = CGSize(width: 16, height: 16)
        let running = Task { await loader.thumbnail(forFileAt: url("running"), size: size, scale: 1) }
        #expect(await waitUntil { source.inFlight == ["running"] })
        let waiting = Task { await loader.thumbnail(forFileAt: url("waiting"), size: size, scale: 1) }
        let later = Task { await loader.thumbnail(forFileAt: url("later"), size: size, scale: 1) }
        await settle()

        waiting.cancel()
        #expect(await waiting.value == nil)
        source.finish("running", with: try Self.pixel())
        #expect(await running.value != nil)
        // The place goes to the one still waiting, not to the cancelled one.
        #expect(await waitUntil { source.started == ["running", "later"] })
        source.finish("later", with: nil)
        #expect(await later.value == nil)
        #expect(source.cancelledNames.isEmpty)
    }

    @Test func anAnswerThatArrivesAfterTheCancellationIsDropped() async throws {
        let source = HeldSource()
        let loader = ThumbnailLoader(source: source, limit: 1)
        let task = Task { await loader.thumbnail(forFileAt: url("slow"), size: CGSize(width: 16, height: 16), scale: 1) }
        #expect(await waitUntil { source.inFlight == ["slow"] })
        task.cancel()
        #expect(await task.value == nil)
        // The generator answers anyway (the real one does, with an error): nothing happens.
        source.finish("slow", with: try Self.pixel())
        let next = Task { await loader.thumbnail(forFileAt: url("next"), size: CGSize(width: 16, height: 16), scale: 1) }
        #expect(await waitUntil { source.inFlight == ["next"] })
        source.finish("next", with: try Self.pixel())
        #expect(await next.value != nil)
    }
}
