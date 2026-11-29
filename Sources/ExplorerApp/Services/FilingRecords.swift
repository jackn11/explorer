import ExplorerCore
import ExplorerSystem
import Foundation

/// What the Filing page reads and writes: the record of every change to where items are (`ChangeLog`),
/// the proposals of where items belong (`ProposalStore`), and what counts as a Trash.
public struct FilingRecords: Sendable {
    public let changes: ChangeLog
    public let proposals: ProposalStore
    /// Every Trash folder (iCloud Drive's included), for telling an item is in the Trash.
    public var trashFolders: @Sendable () -> [URL]
    /// Asking a model where loose files belong; nil where that is not set up.
    public var asking: FilingAsking?

    public init(changes: ChangeLog, proposals: ProposalStore, trashFolders: @escaping @Sendable () -> [URL] = { [] }, asking: FilingAsking? = nil) {
        self.changes = changes
        self.proposals = proposals
        self.trashFolders = trashFolders
        self.asking = asking
    }

    /// Records kept in memory only (tests).
    public static func inMemory() -> FilingRecords {
        FilingRecords(changes: ChangeLog(), proposals: ProposalStore())
    }
}

/// What the filing assistant needs: the home whose loose files it looks at, how it reads files, how the user set
/// the asking up (`FilingSetup`), and where every run is kept whole.
public nonisolated struct FilingAsking: Sendable {
    public var home: URL
    public var reading: HomeSurvey.Reading
    public var runs: FilingRunStore
    public var setup: FilingSetup
    /// Buying credit, where the app was built with a credit service; nil otherwise, and in most tests.
    public var credit: FilingCreditDesk?
    /// What asks the model, made from the server, key and model that are set up (a stand-in in tests).
    public var model: @Sendable (FilingService) -> any FilingModel
    /// Taken while a run is under way, so the page and the background never ask at once.
    public let gate = FilingGate()
    /// The run a person started from a Filing page, which is the app's and not the page's: it is kept, written
    /// down and done with whether or not that page is still there.
    public let runner = FilingRunner()
    /// What the asking has cost and the month's limit for what Explorer asks by itself (kept in memory unless set).
    public var money = FilingMoney.inMemory()

    public init(home: URL, reading: HomeSurvey.Reading, runs: FilingRunStore, setup: FilingSetup, credit: FilingCreditDesk? = nil,
                model: @escaping @Sendable (FilingService) -> any FilingModel) {
        self.home = home
        self.reading = reading
        self.runs = runs
        self.setup = setup
        self.credit = credit
        self.model = model
    }
}

/// Whether a run of the filing assistant is under way (the page's or the background's).
public nonisolated final class FilingGate: @unchecked Sendable {
    private var taken = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private let lock = NSLock()

    public init() {}

    /// Takes the gate; false when a run already holds it.
    public func take() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if taken { return false }
        taken = true
        return true
    }

    public func release() {
        lock.lock()
        taken = false
        let free = waiting
        waiting = []
        lock.unlock()
        free.forEach { $0.resume() }
    }

    /// Goes on once no run holds the gate (at once when none does). A run gives the gate back only when what it
    /// brought has been kept, so this is also when nothing of a run is left to keep.
    public func whenFree() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            let held = taken
            if held { waiting.append(continuation) }
            lock.unlock()
            if !held { continuation.resume() }
        }
    }

    public var isTaken: Bool { lock.lock(); defer { lock.unlock() }; return taken }
}
