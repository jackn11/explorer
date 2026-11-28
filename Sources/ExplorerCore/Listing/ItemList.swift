import Foundation
import os

/// The sorted, filtered contents of one `ItemSource`: the rows a view shows.
///
/// A view reads `items`, and applies each `Change` it is told about: `.reload` means read everything again;
/// `.update` is exact, in the form a table view takes (remove the rows at `removed`, which are places in
/// `items` as it was; insert rows at `inserted`; reload the rows at `updated`; both of those are places in
/// `items` as it is now). An item whose place changed is reported as removed and inserted. By the time a
/// change is reported, `items` already has it.
///
/// Where the work is done: a small change (a file appearing, a rename, a few hundred items) is applied at
/// once, on the main actor, by finding the item's place by bisection; nothing is sorted again, and adding
/// one item to a list of 100,000 costs a fraction of a millisecond. Anything that needs a lot of comparing
/// (the large batches of a big folder's first read, a new sort order for a long list) is worked out on a
/// background thread while `items` stays as it was, and reported when it is ready; changes that arrive
/// meanwhile wait their turn and are folded together. So `sort` and `showsHidden` always take effect, at
/// once for a short list and a moment later for a long one, and `.reload` says when.
///
/// Do not keep a copy of `items`: while a copy exists, the next small change has to copy the whole array
/// first.
@MainActor public final class ItemList {
    /// Where the listing stands.
    public enum State: Equatable, Sendable {
        /// The source is reading; `items` holds what has arrived so far.
        case loading
        /// The first read is complete and in `items`; changes on disk are followed from here.
        case loaded
        /// The source could not list its location; `items` is empty.
        case failed(ListingFailure)
    }

    /// What `onChange` is told.
    public enum Change: Equatable, Sendable {
        /// Everything may have changed: read `items` again.
        case reload
        /// Exactly these rows changed. `removed`: places in the old `items`; `inserted`, `updated`: places
        /// in the new `items`.
        case update(removed: IndexSet, inserted: IndexSet, updated: IndexSet)
        /// `state` changed.
        case stateChanged
    }

    /// How much comparing is done at once on the main actor, counted in comparisons of two names (about
    /// 0.2 µs each on this Mac, so this is two to three milliseconds). More than that goes to a background
    /// thread.
    static let inlineLimit = 12_000

    /// The items shown, in `sort` order; hidden items are left out unless `showsHidden`.
    public var items: [FileItem] { core.items }

    /// Where the source stands. Starts as `.loading`; `.loaded` only once every item of the first read is
    /// in `items`.
    public private(set) var state: State = .loading

    /// The order of `items`. Changing it sorts again and reports `.reload`.
    public var sort: SortRule {
        didSet {
            guard sort != oldValue else { return }
            if sort.key == .dateLastOpened, oldValue.key != .dateLastOpened { lastOpened.sweepAll = true }
            pending.settingsChanged = true
            pump()
        }
    }

    /// Reads the dates a batch of files were last opened, off the main actor; files without one are left
    /// out of the answer. Only Spotlight knows these dates, and one lookup per file is not free, so the
    /// list is handed the reader and uses it only while the dates are wanted: while it is sorted by Date
    /// Last Opened, or while `showsLastOpened` is set. Items that came with the date (search results) are
    /// not asked about.
    public typealias LastOpenedReader = @Sendable ([URL]) async -> [URL: Date]
    public var lastOpenedReader: LastOpenedReader? {
        didSet { continueLastOpened() }
    }

    /// Set by a view while it shows a Date Last Opened column.
    public var showsLastOpened = false {
        didSet {
            guard showsLastOpened, !oldValue else { return }
            lastOpened.sweepAll = true
            continueLastOpened()
        }
    }

    /// Whether hidden items are shown (Finder's Shift-Command-Period). Changing it reports `.reload`.
    public var showsHidden: Bool {
        didSet {
            guard showsHidden != oldValue else { return }
            // Items that now come into view were not asked about while they were left out.
            if showsHidden { lastOpened.sweepAll = true }
            pending.settingsChanged = true
            pump()
        }
    }

    /// Called on the main actor after every change to `items` or `state`.
    public var onChange: ((Change) -> Void)?
    /// Called when the source's folder turns out to be at another URL (renamed, moved, or reached through
    /// a symbolic link). A `.reload` and a fresh listing follow by themselves.
    public var onRelocated: ((URL) -> Void)?

    private let source: any ItemSource
    private let inlineLimit: Int
    private var core: ItemListCore
    /// What has come in and is not in `core` yet.
    private struct Pending: Sendable {
        var edit = ItemListCore.Edit()
        var finishedLoading = false
        var settingsChanged = false
        var isEmpty: Bool { edit.isEmpty && !finishedLoading && !settingsChanged }
    }
    private var pending = Pending()
    /// True while a background thread works out the next `core`.
    private var isWorking = false
    /// Goes up when everything starts over, so a result worked out for the old contents is dropped.
    private var generation = 0
    private var isStarted = false
    private var isStopped = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// The loading of dates last opened (see `lastOpenedReader`).
    private struct LastOpened {
        /// Items that may lack the date: asked about when the list is next settled.
        var candidates: [URL] = []
        /// Every item of the list is to be looked at (the dates have just become wanted).
        var sweepAll = false
        /// Dates that were read and are not in the items yet.
        var arrived: [URL: Date] = [:]
        var isReading = false
    }
    private var lastOpened = LastOpened()
    /// How many files one request to the reader names.
    static let lastOpenedBatch = 500

    /// A list of what `source` delivers. Nothing happens until `start`.
    public convenience init(source: any ItemSource, sort: SortRule, showsHidden: Bool) {
        self.init(source: source, sort: sort, showsHidden: showsHidden, inlineLimit: Self.inlineLimit)
    }

    /// For tests: `inlineLimit` 0 sends every change through the background path, `Int.max` none.
    init(source: any ItemSource, sort: SortRule, showsHidden: Bool, inlineLimit: Int) {
        self.source = source
        self.sort = sort
        self.showsHidden = showsHidden
        self.inlineLimit = inlineLimit
        core = ItemListCore(sort: sort, showsHidden: showsHidden)
    }

    isolated deinit {
        if isStarted, !isStopped { source.stop() }
    }

    /// Starts the source. Changes are reported through `onChange` from now on. A second call does nothing.
    public func start() {
        guard !isStarted, !isStopped else { return }
        isStarted = true
        source.start { [weak self] event in
            self?.handle(event)
        }
    }

    /// Stops the source for good. Nothing is reported after this returns; `items` stays as it is.
    public func stop() {
        guard !isStopped else { return }
        isStopped = true
        generation += 1
        isWorking = false
        pending = Pending()
        if isStarted { source.stop() }
        resumeWaiting()
    }

    /// The row of the item at `url`, or nil when the list does not show it. Found by bisection, so it costs
    /// a few comparisons whatever the length of the list. The URL need not be spelled as the item's own:
    /// items are matched by path.
    public func index(of url: URL) -> Int? {
        core.index(of: url)
    }

    /// The item at `url` as the list shows it now, or nil when it does not show it.
    public func item(for url: URL) -> FileItem? {
        core.item(for: url)
    }

    // MARK: Events from the source

    private func handle(_ event: ItemSourceEvent) {
        guard !isStopped else { return }
        switch event {
        case .reset:
            clear()
            setState(.loading)
        case .failed(let failure):
            clear()
            setState(.failed(failure))
        case .relocated(let url):
            onRelocated?(url)
        case .added(let items):
            noteForLastOpened(items)
            pending.edit.put(items)
            pump()
        case .updated(let items):
            // A file's attributes are read again from disk, which does not know when it was last opened:
            // the date that was loaded before is kept until it has been asked for again.
            var kept = items
            for index in kept.indices where kept[index].lastOpened == nil {
                kept[index].lastOpened = core.item(for: kept[index].url)?.lastOpened
            }
            noteForLastOpened(items)
            pending.edit.put(kept)
            pump()
        case .removed(let urls):
            pending.edit.remove(urls)
            pump()
        case .finishedInitialLoad:
            pending.finishedLoading = true
            pump()
        }
    }

    /// Empties the list: the source is starting over or has failed.
    private func clear() {
        generation += 1
        isWorking = false
        pending = Pending()
        lastOpened.candidates = []
        lastOpened.arrived = [:]
        lastOpened.sweepAll = false
        let hadItems = !core.items.isEmpty
        core.reset(sort: sort, showsHidden: showsHidden)
        if hadItems { notify(.reload) }
        resumeWaiting()
    }

    private func setState(_ new: State) {
        guard state != new else { return }
        state = new
        notify(.stateChanged)
    }

    // MARK: Applying what is pending

    /// Applies what is pending: at once when it is little work, on a background thread when it is a lot.
    /// While a background thread is at it, everything else waits in `pending`.
    private func pump() {
        while !isWorking, !isStopped, !pending.isEmpty {
            let work = pending
            pending = Pending()
            let cost = core.cost(of: work.edit, sort: sort, showsHidden: showsHidden)
            if cost <= inlineLimit {
                let outcome = core.perform(work.edit, sort: sort, showsHidden: showsHidden)
                report(outcome, finishedLoading: work.finishedLoading)
            } else {
                workInBackground(on: work)
            }
        }
        resumeWaiting()
        continueLastOpened()
    }

    // MARK: Dates last opened

    private var wantsLastOpened: Bool {
        lastOpenedReader != nil && (showsLastOpened || sort.key == .dateLastOpened)
    }

    private func noteForLastOpened(_ items: [FileItem]) {
        guard wantsLastOpened else { return }
        for item in items where item.lastOpened == nil {
            lastOpened.candidates.append(item.url)
        }
    }

    /// Runs whenever the list may have become settled. Everything about these dates happens at such a
    /// moment, when `core` holds every item that has arrived: dates that were read go into their items
    /// (as an update like any other, so the rows are re-sorted and reported), then the next batch is asked
    /// for.
    private func continueLastOpened() {
        guard isSettled, !isStopped else { return }
        if !lastOpened.arrived.isEmpty {
            let arrived = lastOpened.arrived
            lastOpened.arrived = [:]
            var changed: [FileItem] = []
            for (url, date) in arrived {
                guard var item = core.item(for: url), item.lastOpened != date else { continue }
                item.lastOpened = date
                changed.append(item)
            }
            if !changed.isEmpty {
                pending.edit.put(changed)
                pump()              // ends by coming back here
                return
            }
        }
        guard wantsLastOpened, !lastOpened.isReading, let reader = lastOpenedReader else { return }
        if lastOpened.sweepAll {
            lastOpened.sweepAll = false
            lastOpened.candidates = core.items.compactMap { $0.lastOpened == nil ? $0.url : nil }
        }
        guard !lastOpened.candidates.isEmpty else { return }
        let count = min(Self.lastOpenedBatch, lastOpened.candidates.count)
        let batch = Array(lastOpened.candidates.prefix(count))
        lastOpened.candidates.removeFirst(count)
        lastOpened.isReading = true
        let token = generation
        Task { [weak self] in
            let dates = await reader(batch)
            guard let self else { return }
            self.lastOpened.isReading = false
            // A reset came in between: these dates are for items that were delivered anew since.
            if token == self.generation, !self.isStopped {
                self.lastOpened.arrived.merge(dates) { _, new in new }
            }
            self.continueLastOpened()
        }
    }

    private func workInBackground(on work: Pending) {
        isWorking = true
        let token = generation
        // The thread gets the rows as they are now and works on its own copy; `core` is not touched until
        // the result comes back, so `items` stays valid for the view all the while. The old rows are let go
        // on that thread too, when its copy of them goes away.
        let before = core
        let sort = self.sort
        let showsHidden = self.showsHidden
        Task.detached(priority: .userInitiated) { [weak self] in
            let (result, outcome) = Self.perform(work.edit, on: before, sort: sort, showsHidden: showsHidden)
            await MainActor.run { [weak self] in
                self?.finishBackgroundWork(result, outcome, finishedLoading: work.finishedLoading, token: token)
            }
        }
    }

    /// The background thread's part. The new rows come back in a box that is emptied when the list takes
    /// them, so that from then on the list is their only owner: a second owner (this thread, still winding
    /// down) would make the next small change copy the whole array before touching it.
    private nonisolated static func perform(_ edit: ItemListCore.Edit, on before: ItemListCore, sort: SortRule,
                                            showsHidden: Bool) -> (OSAllocatedUnfairLock<ItemListCore?>, ItemListCore.Outcome) {
        var next = before
        let outcome = next.perform(edit, sort: sort, showsHidden: showsHidden)
        return (OSAllocatedUnfairLock(initialState: next), outcome)
    }

    /// Takes what is in the box, leaving it empty.
    private nonisolated static func empty(_ box: OSAllocatedUnfairLock<ItemListCore?>) -> ItemListCore? {
        box.withLock { held -> ItemListCore? in
            let value = held
            held = nil
            return value
        }
    }

    private func finishBackgroundWork(_ result: OSAllocatedUnfairLock<ItemListCore?>, _ outcome: ItemListCore.Outcome,
                                      finishedLoading: Bool, token: Int) {
        // A reset or a stop came in between: the result is for contents that are gone.
        guard token == generation, !isStopped else { return }
        guard let taken = Self.empty(result) else { return }
        isWorking = false
        core = consume taken            // not a copy: the list must be the rows' only owner (see above)
        report(outcome, finishedLoading: finishedLoading)
        pump()
    }

    private func report(_ outcome: ItemListCore.Outcome, finishedLoading: Bool) {
        switch outcome {
        case .nothing:
            break
        case .reload:
            notify(.reload)
        case .difference(let difference):
            notify(.update(removed: difference.removed, inserted: difference.inserted, updated: difference.updated))
        }
        if finishedLoading, state == .loading { setState(.loaded) }
    }

    private func notify(_ change: Change) {
        guard !isStopped else { return }
        onChange?(change)
    }

    // MARK: For tests

    /// True when nothing is pending and no background thread is working.
    var isSettled: Bool { !isWorking && pending.isEmpty }

    /// Returns once everything that has come in is in `items`.
    func settled() async {
        if isSettled || isStopped { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func resumeWaiting() {
        guard isSettled || isStopped, !waiting.isEmpty else { return }
        let ready = waiting
        waiting = []
        for continuation in ready { continuation.resume() }
    }
}
