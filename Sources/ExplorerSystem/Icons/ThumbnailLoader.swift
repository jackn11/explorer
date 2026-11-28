import CoreGraphics
import Foundation
import QuickLookThumbnailing

/// Makes a picture of a file's contents (the first page of a document, a scaled-down image).
///
/// `ThumbnailLoader` is the real one. The icon cache in the UI takes this protocol, so its rules can be
/// tested with a loader that counts.
public protocol ThumbnailLoading: Sendable {
    /// A thumbnail of the file at `url` that fits `size` points at `scale` pixels per point. Nil when the
    /// file has none (a folder, a kind of file nothing can draw), or when the task asking was cancelled.
    func thumbnail(forFileAt url: URL, size: CGSize, scale: CGFloat) async -> CGImage?
}

/// What generates one thumbnail: the system's generator in the app, a stand-in in tests of the loader.
protocol ThumbnailSource: Sendable {
    /// Starts generating. `completion` is called once, on any thread, with the picture or nil. The value
    /// returned cancels the request.
    func generate(url: URL, size: CGSize, scale: CGFloat,
                  completion: @escaping @Sendable (CGImage?) -> Void) -> any ThumbnailRequest
}

/// A thumbnail request that is under way.
protocol ThumbnailRequest: Sendable {
    /// Stops the request. The source may still call the completion.
    func cancel()
}

/// Thumbnails from `QLThumbnailGenerator`, the generator Finder's own thumbnails come from, as an `async`
/// function: at most four requests are with the system at any time, the others wait their turn, and a task
/// that is cancelled takes its request back.
public final class ThumbnailLoader: ThumbnailLoading {
    /// How many requests may be with the system at once.
    public static let limit = 4

    private let source: any ThumbnailSource
    private let limiter: ConcurrencyLimiter

    /// A loader on the system's thumbnail generator.
    public convenience init() {
        self.init(source: QuickLookThumbnailSource())
    }

    /// A loader of icons as the system draws them knowing what is inside: a folder that holds anything has
    /// a sheet of paper in it, an empty one has not (Finder's folders are drawn this way at every size,
    /// seen in a Finder window on `/System/Library`, 2026-11-25; the workspace's icon for a folder is the
    /// empty one whatever it holds).
    public static func icons() -> ThumbnailLoader {
        ThumbnailLoader(source: QuickLookThumbnailSource(drawsIcon: true))
    }

    init(source: any ThumbnailSource, limit: Int = ThumbnailLoader.limit) {
        self.source = source
        limiter = ConcurrencyLimiter(limit: limit)
    }

    /// A thumbnail of the file's contents, or nil when it has none or the task was cancelled. Waits its
    /// turn when four requests are already with the system.
    public func thumbnail(forFileAt url: URL, size: CGSize, scale: CGFloat) async -> CGImage? {
        guard size.width > 0, size.height > 0, scale > 0 else { return nil }
        guard await limiter.acquire() else { return nil }
        let image = await generate(url: url, size: size, scale: scale)
        await limiter.release()
        return image
    }

    /// One request, from start to answer. Returns as soon as the task is cancelled, after telling the
    /// source to stop; an answer that still arrives later is dropped.
    private func generate(url: URL, size: CGSize, scale: CGFloat) async -> CGImage? {
        let pending = PendingResult<CGImage>()
        let source = self.source
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<CGImage?, Never>) in
                guard pending.begin(continuation) else { return }
                let request = source.generate(url: url, size: size, scale: scale) { image in
                    pending.finish(image)
                }
                pending.setCancelAction { request.cancel() }
            }
        } onCancel: {
            pending.cancel()
        }
    }
}

/// The system's thumbnail generator.
struct QuickLookThumbnailSource: ThumbnailSource {
    /// False: a picture of the file's contents, or nothing. True: the file's icon.
    var drawsIcon = false

    /// `QLThumbnailGenerator.Request` is a plain object without a `Sendable` marking. It is made here,
    /// handed to the generator once and afterwards only passed back to `cancel(_:)`; the generator is
    /// built to be called from any thread.
    private struct Request: ThumbnailRequest, @unchecked Sendable {
        let request: QLThumbnailGenerator.Request

        func cancel() {
            QLThumbnailGenerator.shared.cancel(request)
        }
    }

    func generate(url: URL, size: CGSize, scale: CGFloat,
                  completion: @escaping @Sendable (CGImage?) -> Void) -> any ThumbnailRequest {
        // Only a real thumbnail of the contents: for a file that has none the generator reports an error
        // (seen on macOS 27.0 for a folder and for a file of an unknown kind) instead of the file's icon.
        let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: scale, representationTypes: drawsIcon ? .icon : .thumbnail)
        // Drawn as an icon, as Finder's are: a document's first page on a sheet of paper, a picture in a
        // thin frame (seen side by side with Finder's Recents, 2026-11-25; without this the bare picture
        // of the contents is returned, wider or taller than Finder's).
        request.iconMode = true
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
            completion(representation?.cgImage)
        }
        return Request(request: request)
    }
}

/// Lets a fixed number of callers through at a time; the others wait in line, and one whose task is
/// cancelled while waiting leaves the line.
actor ConcurrencyLimiter {
    private let limit: Int
    private var running = 0
    private var nextTicket = 0
    private var waiting: [(ticket: Int, continuation: CheckedContinuation<Bool, Never>)] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    /// Waits for a free place. Returns false, without taking a place, when the task was cancelled first.
    func acquire() async -> Bool {
        guard !Task.isCancelled else { return false }
        if running < limit {
            running += 1
            return true
        }
        nextTicket += 1
        let ticket = nextTicket
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                // Still on the actor: nothing can come between the check and joining the line.
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    waiting.append((ticket, continuation))
                }
            }
        } onCancel: {
            Task { await self.leave(ticket) }
        }
    }

    /// Gives the place back, or straight to the first in line.
    func release() {
        if waiting.isEmpty {
            running -= 1
        } else {
            waiting.removeFirst().continuation.resume(returning: true)
        }
    }

    private func leave(_ ticket: Int) {
        guard let index = waiting.firstIndex(where: { $0.ticket == ticket }) else { return }
        waiting.remove(at: index).continuation.resume(returning: false)
    }
}
