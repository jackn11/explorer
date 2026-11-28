import ExplorerCore
import Foundation
import os

/// The live results of one Spotlight search as the items of a place (Recents, Shared, a tag, a typed
/// search): a `SpotlightQueryRunner` whose results are read from disk into `FileItem`s.
///
/// The files are read on the runner's own queue, in the order the engine reports them, and arrive on the
/// main actor as finished items. A result whose file cannot be read (it is gone already, or may not be
/// read) is left out. An item carries the date it was last opened when the request asks Spotlight for it
/// (`kMDItemLastUsedDate`), which is what Recents is sorted by.
@MainActor
public final class SpotlightSource: ItemSource {
    /// The Spotlight attribute for the date a file was last opened.
    public nonisolated static let lastUsedDate = "kMDItemLastUsedDate"

    public let request: SpotlightRequest
    private var runner: SpotlightQueryRunner?
    private var started = false
    private let outlet = Outlet()

    public nonisolated init(_ request: SpotlightRequest) {
        self.request = request
    }

    deinit {
        // Whatever is still on its way to the main actor is dropped.
        outlet.close()
    }

    public func start(_ handler: @escaping @MainActor (ItemSourceEvent) -> Void) {
        guard !started else { return }
        started = true
        outlet.handler = handler
        handler(.reset)
        let runner: SpotlightQueryRunner
        do {
            runner = try SpotlightQueryRunner(request)
        } catch {
            Log.search.error("a search was refused by the engine")
            handler(.failed(.other("This search could not be run.")))
            return
        }
        self.runner = runner
        let outlet = outlet
        // The URL each result was delivered under, by its path: a removed result is named by its path,
        // and the item to take away is the one with exactly that URL.
        let delivered = OSAllocatedUnfairLock<[String: URL]>(initialState: [:])
        runner.start { event in
            let events = Self.itemEvents(for: event, delivered: delivered)
            guard !events.isEmpty else { return }
            // The main queue keeps the order; the handler is looked up on arrival, so nothing is delivered
            // after `stop`.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    for event in events { outlet.deliver(event) }
                }
            }
        }
    }

    public func stop() {
        outlet.handler = nil
        // Never waits: a batch may be being read at this moment.
        runner?.cancel()
        runner = nil
    }

    /// Turns one event of the engine into the events of an item source. Runs on the runner's queue and
    /// reads the disk.
    private nonisolated static func itemEvents(for event: SpotlightEvent,
                                               delivered: OSAllocatedUnfairLock<[String: URL]>) -> [ItemSourceEvent] {
        switch event {
        case .added(let results):
            let read = results.compactMap { result in item(for: result).map { (path: result.path, item: $0) } }
            guard !read.isEmpty else { return [] }
            delivered.withLock { known in
                for (path, item) in read { known[path] = item.url }
            }
            return [.added(read.map(\.item))]
        case .finishedGathering:
            return [.finishedInitialLoad]
        case .changed(let changes):
            var removed: [URL] = []
            var added: [FileItem] = []
            var updated: [FileItem] = []
            for change in changes {
                let old = delivered.withLock { $0[change.previousPath] }
                let new = item(for: change.result)
                if change.isMove || old == nil || new == nil || old != new?.url {
                    // Renamed or moved (or not readable any more): the old item goes, the new one comes.
                    if let old {
                        removed.append(old)
                        delivered.withLock { $0[change.previousPath] = nil }
                    }
                    if let new {
                        added.append(new)
                        delivered.withLock { $0[change.result.path] = new.url }
                    }
                } else if let new {
                    updated.append(new)
                }
            }
            var events: [ItemSourceEvent] = []
            if !removed.isEmpty { events.append(.removed(removed)) }
            if !added.isEmpty { events.append(.added(added)) }
            if !updated.isEmpty { events.append(.updated(updated)) }
            return events
        case .removed(let paths):
            let urls = delivered.withLock { known in
                paths.compactMap { path -> URL? in
                    defer { known[path] = nil }
                    return known[path]
                }
            }
            return urls.isEmpty ? [] : [.removed(urls)]
        case .failed:
            return [.failed(.other("This search could not be run."))]
        }
    }

    /// Reads one result's file. Nil when it cannot be read.
    private nonisolated static func item(for result: SpotlightResult) -> FileItem? {
        guard var item = try? FileItemReader.read(URL(fileURLWithPath: result.path)) else { return nil }
        if case .date(let opened)? = result.attributes[lastUsedDate] { item.lastOpened = opened }
        return item
    }
}

/// Where a source's events arrive on the main actor. The handler is looked up when an event arrives, so
/// nothing is delivered once it has been taken away.
@MainActor
private final class Outlet {
    var handler: (@MainActor (ItemSourceEvent) -> Void)?
    /// Set from the source's `deinit`, which can run on any thread.
    private let closed = OSAllocatedUnfairLock(initialState: false)

    nonisolated init() {}

    nonisolated func close() {
        closed.withLock { $0 = true }
    }

    func deliver(_ event: ItemSourceEvent) {
        guard !closed.withLock({ $0 }) else { return }
        handler?(event)
    }
}
