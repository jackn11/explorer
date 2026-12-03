import AppKit
import os

/// Files another app promises while they are dragged: a Mail attachment, a photo dragged out of Photos.
/// The drag carries no file yet; the app that started it writes the files where they are dropped, when it
/// is told the place.
///
/// AppKit takes that request only while the drop is being answered (it raises an exception when asked
/// later; seen 2026-11-26), and then calls back on a queue of its own for every file written. So the
/// request is made at once (`begin`), and what arrives is waited for afterwards (`Reception.files`). This
/// lives below the app's UI layer because of those calls on another queue.
public enum PromisedFiles {
    /// The pasteboard types of such a drag, for a view to register for.
    @MainActor public static var pasteboardTypes: [NSPasteboard.PasteboardType] {
        NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    }

    /// What promises the pasteboard of a drag holds.
    @MainActor public static func receivers(on pasteboard: NSPasteboard) -> [NSFilePromiseReceiver] {
        let found = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) ?? []
        return found.compactMap { $0 as? NSFilePromiseReceiver }
    }

    /// How long a promising app gets to write its files before what has arrived is taken for all there is.
    public static let patience: TimeInterval = 120

    /// Tells the promising app to write its files into `folder`. **Call it while the drop is being
    /// answered** (from the view's accept-drop method), never later. The answer comes through the
    /// reception it returns.
    @MainActor public static func begin(_ receivers: [NSFilePromiseReceiver], into folder: URL) -> Reception {
        // One answer per promised file.
        let reception = Reception(expected: receivers.reduce(0) { $0 + max(1, $1.fileTypes.count) })
        let queue = OperationQueue()
        let reader = reader(noting: reception)
        for receiver in receivers {
            receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue, reader: reader)
        }
        return reception
    }

    /// What the system calls for every promised file, on a queue of its own. It is made here, outside any
    /// actor: a closure written inside `begin` belongs to the main actor as `begin` does, and Swift ends the
    /// program when such a closure is called from another thread. (So Explorer 0.1.24 ended when a file
    /// another app promised was dropped on it.)
    nonisolated static func reader(noting reception: Reception) -> @Sendable (URL, (any Error)?) -> Void {
        { url, error in reception.note(url, failed: error != nil) }
    }

    /// The files of one drop as they arrive: each is noted from whatever queue the system calls on, and
    /// `files` answers once all have been (or patience has run out).
    public final class Reception: Sendable {
        private struct State: Sendable {
            var urls: [URL] = []
            var seen = 0
            var answered = false
            var waiter: CheckedContinuation<[URL], Never>?
        }

        private let expected: Int
        private let state = OSAllocatedUnfairLock(initialState: State())

        /// - Parameter expected: how many files were promised.
        public init(expected: Int) {
            self.expected = expected
        }

        /// One promised file was written (or could not be: it is counted, and left out).
        public func note(_ url: URL, failed: Bool = false) {
            let done: (CheckedContinuation<[URL], Never>, [URL])? = state.withLock { state in
                state.seen += 1
                if !failed { state.urls.append(url) }
                return Self.answer(&state, force: false, expected: expected)
            }
            done?.0.resume(returning: done?.1 ?? [])
        }

        /// Where the files are, once every promised file has been noted; after `patience` seconds, the
        /// ones that have arrived by then. Asked a second time, it answers with nothing.
        public func files(patience: TimeInterval = PromisedFiles.patience) async -> [URL] {
            await withCheckedContinuation { (continuation: CheckedContinuation<[URL], Never>) in
                let ready: [URL]? = state.withLock { state in
                    guard !state.answered, state.waiter == nil else { return [] }
                    if state.seen >= expected {
                        state.answered = true
                        return state.urls
                    }
                    state.waiter = continuation
                    return nil
                }
                if let ready {
                    continuation.resume(returning: ready)
                    return
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + patience) { [self] in
                    let late = state.withLock { state in Self.answer(&state, force: true, expected: expected) }
                    late?.0.resume(returning: late?.1 ?? [])
                }
            }
        }

        /// Hands out the waiter and the files when it is time to answer, once.
        private static func answer(_ state: inout State, force: Bool, expected: Int) -> (CheckedContinuation<[URL], Never>, [URL])? {
            guard !state.answered, let waiter = state.waiter, force || state.seen >= expected else { return nil }
            state.answered = true
            state.waiter = nil
            return (waiter, state.urls)
        }
    }
}
