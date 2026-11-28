import Foundation
import os

/// The live contents of one folder (`Location.folder`): a `DirectoryLister` for the first read and a
/// `DirectoryWatcher` to keep it current.
///
/// Order of work, which is what keeps it from missing a change: the folder is watched first, then read;
/// changes reported while it is being read are kept and looked at when the read ends. After that every
/// change the watcher names is read again from disk and compared with what was delivered, so the events
/// sent on are exactly what differs: `.added`, `.removed`, `.updated`.
///
/// Items carry URLs under the folder's real path. When that is not the URL the source was given (the URL
/// went through a symbolic link, as `/tmp` does, or spelled a name in another case), the source says so
/// with `.relocated`, as it does when the folder is renamed or moved later: in both cases the folder a
/// window is showing is at another URL than the window thought.
///
/// Not followed, on purpose: a subfolder's date when something changes inside it (events below the direct
/// children are dropped, so a busy tree costs nothing), and changes made by other computers on a network
/// volume that the volume does not announce.
public final class DirectorySource: ItemSource {
    /// The folder, as given.
    public let url: URL

    private let queue: DispatchSerialQueue
    private let engine: DirectorySourceEngine
    private let outlet: Outlet

    /// A source for the folder at `url`. Nothing is opened or read until `start`.
    public convenience init(url: URL) {
        self.init(url: url, eventNames: .asReported)
    }

    /// What the source does with the names the event stream reports. Always `.asReported`, except in tests
    /// of what happens when the names do not come.
    enum EventNames: Sendable {
        case asReported
        /// As on a volume whose changes are not named at all (a network volume changed from another
        /// computer): names are not used, and the source knows it cannot count on them.
        case notAvailable
        /// As if the stream lost events without saying so: names are not used, though the source counts
        /// on them.
        case lost
    }

    init(url: URL, eventNames: EventNames) {
        self.url = url
        let queue = DispatchSerialQueue(label: "explorer.directory-source", qos: .userInitiated)
        let outlet = Outlet()
        self.queue = queue
        self.outlet = outlet
        engine = DirectorySourceEngine(url: url, queue: queue, eventNames: eventNames) { event in
            // The main queue keeps the order; the handler is looked up on arrival, so nothing is delivered
            // after `stop` even when it was already on its way.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { outlet.deliver(event) }
            }
        }
    }

    deinit {
        // A source that is let go without `stop` stops all the same, and delivers nothing more.
        outlet.close()
        let engine = self.engine
        queue.async { engine.assumeIsolated { $0.stop() } }
    }

    /// Starts watching and reading the folder. Events arrive on the main actor, in order, the first being
    /// `.reset`. May be called once: a second call does nothing.
    @MainActor public func start(_ handler: @escaping @MainActor (ItemSourceEvent) -> Void) {
        guard !outlet.started else { return }
        outlet.started = true
        outlet.handler = handler
        let engine = self.engine
        queue.async { engine.assumeIsolated { $0.start() } }
    }

    /// Ends delivery at once (no event arrives after this returns) and lets go of the folder.
    @MainActor public func stop() {
        outlet.handler = nil
        let engine = self.engine
        queue.async { engine.assumeIsolated { $0.stop() } }
    }

    /// For tests: what the watcher's event stream has delivered so far (nil while the folder is not being
    /// watched). Tells a test whether the system lost events, which excuses the source for reading more
    /// than it otherwise would.
    func watcherStatistics() async -> DirectoryWatcher.Statistics? {
        let engine = self.engine
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: engine.assumeIsolated { $0.watcherStatistics })
            }
        }
    }
}

/// Where a source's events reach the client: on the main actor, and only while a handler is set.
@MainActor private final class Outlet {
    var started = false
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

/// The source's state and rules. An actor that runs on the source's own serial queue, which is also the
/// queue its watcher reports on; everything that blocks (opening, listing, reading items) happens on
/// threads of its own and comes back to the queue with the result.
actor DirectorySourceEngine {
    /// How long changes are gathered before they are looked at, so a burst is handled together and a file
    /// that exists for an instant (the temporary file of a safe save) is never shown.
    static let gathering: TimeInterval = 0.12
    /// How long after the folder's entries last changed its entry count is compared with what is known.
    /// Longer than the event stream's latency, so the names of those changes have arrived by then.
    static let settling: TimeInterval = 0.6

    nonisolated let queue: DispatchSerialQueue
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let given: URL
    private let eventNames: DirectorySource.EventNames
    private let emit: @Sendable (ItemSourceEvent) -> Void

    private enum Phase {
        case idle
        /// Waiting for the watcher to have the folder.
        case opening
        /// The first read (or a fresh one after a reset) is under way.
        case listing
        /// Read and watched; changes are followed.
        case live
        /// The folder is gone or may not be read; `.failed` has been sent.
        case failed
        case stopped
    }
    private var phase = Phase.idle
    /// Where the folder really is.
    private var folder: URL
    private var watcher: DirectoryWatcher?
    private var namesAreComplete = true
    private var lister: DirectoryLister?
    /// Goes up whenever the listing starts over; results that belong to an earlier listing carry an older
    /// number and are dropped.
    private var generation = 0
    /// What has been delivered, by name on disk.
    private var known: [String: FileItem] = [:]
    private var failure: ListingFailure?

    /// Changes reported and not yet looked at.
    private struct Work: Sendable {
        var names = Set<String>()
        var rescan = false
        var verify = false
        var access = false
        var isEmpty: Bool { names.isEmpty && !rescan && !verify && !access }
    }
    private var pending = Work()
    private var roundScheduled = false
    /// The generation a refresh thread is working for, while one is.
    private var roundRunning: Int?
    private var roundCancelled: OSAllocatedUnfairLock<Bool>?
    private var lastEntriesChange: UInt64 = 0
    private var verificationArmed = false

    init(url: URL, queue: DispatchSerialQueue, eventNames: DirectorySource.EventNames,
         emit: @escaping @Sendable (ItemSourceEvent) -> Void) {
        self.queue = queue
        self.eventNames = eventNames
        self.emit = emit
        given = url
        folder = url
    }

    /// See `DirectorySource.watcherStatistics()`.
    var watcherStatistics: DirectoryWatcher.Statistics? {
        watcher?.statistics
    }

    func start() {
        guard phase == .idle else { return }
        phase = .opening
        emit(.reset)
        let watcher = DirectoryWatcher(url: given, queue: queue) { [weak self] event in
            self?.assumeIsolated { $0.watcherReported(event) }
        }
        self.watcher = watcher
        watcher.start()
    }

    func stop() {
        guard phase != .stopped else { return }
        phase = .stopped
        generation += 1
        lister?.cancel()
        lister = nil
        roundCancelled?.withLock { $0 = true }
        watcher?.stop()
        watcher = nil
        known.removeAll()
        pending = Work()
    }

    // MARK: What the watcher says

    private func watcherReported(_ event: DirectoryWatcher.Event) {
        guard phase != .stopped else { return }
        switch event {
        case .started(let url, let complete):
            namesAreComplete = complete && eventNames != .notAvailable
            let isElsewhere = url.path != folder.path
            let isFirst = phase == .opening
            folder = url
            if isElsewhere { emit(.relocated(url)) }
            // The very first `.reset` went out in `start`; any other fresh listing announces itself.
            if isElsewhere || !isFirst { emit(.reset) }
            beginListing()
        case .relocated(let url):
            folder = url
            emit(.relocated(url))
            emit(.reset)
            beginListing()
        case .unavailable(let failure):
            fail(failure)
        case .changed(let names):
            guard eventNames == .asReported else { return }
            pending.names.formUnion(names)
            scheduleRound()
        case .entriesChanged:
            if namesAreComplete {
                // The names follow from the event stream. Once the folder has been quiet for a moment its
                // entry count is checked against what is known, in case a name never came.
                noteEntriesChanged()
            } else {
                // Nothing will name what changed: read the folder again and compare.
                pending.rescan = true
                scheduleRound()
            }
        case .attributesChanged:
            pending.access = true
            scheduleRound()
        case .rescan:
            pending.rescan = true
            scheduleRound()
        }
    }

    // MARK: The first read

    private func beginListing() {
        generation += 1
        let token = generation
        lister?.cancel()
        roundCancelled?.withLock { $0 = true }
        known.removeAll()
        // Anything reported up to here happened before this read starts, so the read shows it.
        pending = Work()
        failure = nil
        phase = .listing
        let lister = DirectoryLister(url: folder)
        self.lister = lister
        let queue = self.queue
        lister.start(onBatch: { [weak self] batch in
            queue.async { [weak self] in self?.assumeIsolated { $0.listed(batch, token: token) } }
        }, onFinish: { [weak self] failure in
            queue.async { [weak self] in self?.assumeIsolated { $0.finishedListing(failure, token: token) } }
        })
    }

    private func listed(_ batch: [FileItem], token: Int) {
        guard token == generation, phase == .listing else { return }
        var changes = Changes()
        for item in batch { merge(item, into: &changes) }
        send(changes)
    }

    private func finishedListing(_ failure: ListingFailure?, token: Int) {
        guard token == generation, phase == .listing else { return }
        lister = nil
        if let failure {
            fail(failure)
            return
        }
        phase = .live
        emit(.finishedInitialLoad)
        // Changes reported while the folder was being read: the read may or may not have seen them.
        if !pending.isEmpty { scheduleRound() }
    }

    private func fail(_ failure: ListingFailure) {
        generation += 1
        lister?.cancel()
        lister = nil
        roundCancelled?.withLock { $0 = true }
        known.removeAll()
        pending = Work()
        let isNew = phase != .failed || self.failure != failure
        phase = .failed
        self.failure = failure
        if isNew { emit(.failed(failure)) }
    }

    // MARK: Following changes

    private func noteEntriesChanged() {
        lastEntriesChange = DispatchTime.now().uptimeNanoseconds
        guard !verificationArmed else { return }
        verificationArmed = true
        armVerification(after: Self.settling)
    }

    private func armVerification(after delay: TimeInterval) {
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.assumeIsolated { $0.verificationDue() }
        }
    }

    private func verificationDue() {
        guard phase != .stopped else { return }
        let quietFor = Double(DispatchTime.now().uptimeNanoseconds - lastEntriesChange) / 1_000_000_000
        if quietFor < Self.settling {
            // Entries changed again meanwhile: wait out the rest.
            armVerification(after: Self.settling - quietFor + 0.01)
            return
        }
        verificationArmed = false
        guard phase == .live else { return }
        pending.verify = true
        scheduleRound(after: 0)
    }

    private func scheduleRound(after delay: TimeInterval = DirectorySourceEngine.gathering) {
        // While the folder is being read, changes only gather; `finishedListing` schedules the round.
        guard phase == .live || phase == .failed, !roundScheduled, roundRunning != generation else { return }
        roundScheduled = true
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.assumeIsolated { $0.startRound() }
        }
    }

    private func startRound() {
        roundScheduled = false
        guard phase == .live || phase == .failed, roundRunning != generation, !pending.isEmpty else { return }
        let work = pending
        pending = Work()
        var refresh = DirectoryRefresh(folder: folder, generation: generation)
        if phase == .failed {
            // Something about a folder that could not be read has changed: only ask whether it can be now.
            refresh.access = true
        } else {
            refresh.access = work.access
            // Reading more names one by one than the folder holds costs more than reading the folder.
            refresh.rescan = work.rescan || work.names.count > known.count + 64
            refresh.names = refresh.rescan ? [] : Array(work.names)
            refresh.verify = work.verify && !refresh.rescan
        }
        roundRunning = generation
        roundCancelled = refresh.cancelled
        let queue = self.queue
        let job = refresh
        let thread = Thread { [weak self] in
            let result = job.run()
            queue.async { [weak self] in self?.assumeIsolated { $0.finishedRound(result) } }
        }
        thread.name = "Explorer folder refresh"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    private func finishedRound(_ result: DirectoryRefresh.Result) {
        if roundRunning == result.generation { roundRunning = nil }
        guard result.generation == generation, phase == .live || phase == .failed else {
            if !pending.isEmpty { scheduleRound() }
            return
        }
        if let failure = result.failure {
            fail(failure)
            return
        }
        if phase == .failed {
            // It can be read again.
            emit(.reset)
            beginListing()
            return
        }
        var changes = Changes()
        if let listing = result.listing {
            var present = Set<String>(minimumCapacity: listing.count)
            for item in listing {
                present.insert(item.name)
                merge(item, into: &changes)
            }
            for name in known.keys.filter({ !present.contains($0) }) {
                if let old = known.removeValue(forKey: name) { changes.removed.append(old.url) }
            }
        } else {
            for (name, outcome) in result.reads {
                switch outcome {
                case .missing:
                    if let old = known.removeValue(forKey: name) { changes.removed.append(old.url) }
                case .unreadable:
                    break
                case .item(let item):
                    merge(item, into: &changes)
                }
            }
        }
        send(changes)
        if let count = result.entryCount, count != known.count {
            // Something was added or removed that no event named: read the whole folder.
            pending.rescan = true
        }
        if !pending.isEmpty { scheduleRound() }
    }

    // MARK: Differences

    private struct Changes {
        var removed: [URL] = []
        var added: [FileItem] = []
        var updated: [FileItem] = []
    }

    /// Compares an item just read with what was delivered under its name and notes the difference.
    private func merge(_ read: FileItem, into changes: inout Changes) {
        guard let old = known[read.name] else {
            known[read.name] = read
            changes.added.append(read)
            return
        }
        // An item keeps the URL it was delivered under (two reads can spell one URL differently), unless it
        // turned from a file into a folder or back: that is another item.
        let item = old.url != read.url && old.isDirectory == read.isDirectory ? read.with(url: old.url) : read
        guard item != old else { return }
        known[read.name] = item
        if item.url == old.url {
            changes.updated.append(item)
        } else {
            changes.removed.append(old.url)
            changes.added.append(item)
        }
    }

    /// A rename is a removal and an addition, so removals go first.
    private func send(_ changes: Changes) {
        if !changes.removed.isEmpty { emit(.removed(changes.removed)) }
        if !changes.added.isEmpty { emit(.added(changes.added)) }
        if !changes.updated.isEmpty { emit(.updated(changes.updated)) }
    }
}

/// One look at the folder after changes, run on a thread of its own: can it still be read, what is at the
/// names that changed (or in the whole folder), how many entries it has.
struct DirectoryRefresh: Sendable {
    var folder: URL
    var generation: Int
    /// Names to read again.
    var names: [String] = []
    /// Read the whole folder instead.
    var rescan = false
    /// Also count the folder's entries.
    var verify = false
    /// First check that the folder can be opened for reading.
    var access = false
    let cancelled = OSAllocatedUnfairLock(initialState: false)

    enum Outcome: Sendable {
        case item(FileItem)
        /// Nothing is at that name (any more).
        case missing
        /// Something is there and could not be read; what is known about it stays.
        case unreadable
    }

    struct Result: Sendable {
        var generation: Int
        /// The folder itself could not be read.
        var failure: ListingFailure?
        var listing: [FileItem]?
        var reads: [String: Outcome] = [:]
        var entryCount: Int?
    }

    func run() -> Result {
        var result = Result(generation: generation)
        guard let path = FilePaths.path(of: folder) else {
            result.failure = .notFound(folder)
            return result
        }
        if access {
            let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard descriptor >= 0 else {
                result.failure = ListingFailure(errno: errno, url: folder)
                return result
            }
            close(descriptor)
        }
        if rescan {
            var items: [FileItem] = []
            let failure = DirectoryLister.list(folder, isCancelled: { cancelled.withLock { $0 } }, onBatch: { items.append(contentsOf: $0) })
            if let failure {
                result.failure = failure
            } else {
                result.listing = items
            }
            return result
        }
        let prefix = path.hasSuffix("/") ? path : path + "/"
        var waiting = names
        while let name = waiting.popLast() {
            if cancelled.withLock({ $0 }) { break }
            guard result.reads[name] == nil else { continue }
            do {
                let item = try FileItemReader.read(FilePaths.url(prefix + name, isDirectory: false))
                if item.name == name {
                    result.reads[name] = .item(item)
                } else {
                    // On a volume that ignores case, the old name of a file renamed only in its case still
                    // finds the file. The name the system gives back is the one on disk: this one is gone,
                    // and that one is read under its own spelling, so its URL is spelled as it is listed.
                    result.reads[name] = .missing
                    waiting.append(item.name)
                }
            } catch {
                result.reads[name] = SystemError.meansMissing(error) ? .missing : .unreadable
            }
        }
        if verify {
            // Asked of the folder alone: on anything that is not a folder this key spoils the whole answer.
            let values = try? FilePaths.url(path, isDirectory: true).resourceValues(forKeys: [.directoryEntryCountKey])
            result.entryCount = values?.directoryEntryCount
        }
        return result
    }
}
