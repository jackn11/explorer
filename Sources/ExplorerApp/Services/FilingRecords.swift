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

/// What the filing assistant needs: the home whose loose files it looks at, how it reads files, the model the
/// user chose and its key, and where every run is kept whole.
public nonisolated struct FilingAsking: Sendable {
    public var home: URL
    public var reading: HomeSurvey.Reading
    public var runs: FilingRunStore
    public var setup: FilingSetup
    /// The model to ask, made from the user's choice and key (a stand-in in tests).
    public var model: @Sendable (OpenAIFiling.Choice, String) -> any FilingModel

    public init(home: URL, reading: HomeSurvey.Reading, runs: FilingRunStore, setup: FilingSetup,
                model: @escaping @Sendable (OpenAIFiling.Choice, String) -> any FilingModel) {
        self.home = home
        self.reading = reading
        self.runs = runs
        self.setup = setup
        self.model = model
    }
}

/// The key and the choice of model: the Keychain and the app's settings in the app, memory in tests.
public nonisolated struct FilingSetup: Sendable {
    public var key: @Sendable () -> String?
    public var saveKey: @Sendable (String?) -> Bool
    public var choice: @Sendable () -> OpenAIFiling.Choice
    public var saveChoice: @Sendable (OpenAIFiling.Choice) -> Void

    public init(key: @escaping @Sendable () -> String?, saveKey: @escaping @Sendable (String?) -> Bool,
                choice: @escaping @Sendable () -> OpenAIFiling.Choice, saveChoice: @escaping @Sendable (OpenAIFiling.Choice) -> Void) {
        self.key = key
        self.saveKey = saveKey
        self.choice = choice
        self.saveChoice = saveChoice
    }

    nonisolated static let choiceDefault = "FilingModel"

    public static let live = FilingSetup(
        key: { FilingKeychain.read() }, saveKey: { FilingKeychain.save($0) },
        choice: { UserDefaults.standard.string(forKey: choiceDefault).flatMap(OpenAIFiling.Choice.init(rawValue:)) ?? .best },
        saveChoice: { UserDefaults.standard.set($0.rawValue, forKey: choiceDefault) })

    /// Kept in memory only (tests).
    public static func inMemory(key: String? = nil, choice: OpenAIFiling.Choice = .best) -> FilingSetup {
        let box = SetupBox(key: key, choice: choice)
        return FilingSetup(key: { box.get().0 }, saveKey: { box.setKey($0); return true }, choice: { box.get().1 }, saveChoice: { box.setChoice($0) })
    }
}

private nonisolated final class SetupBox: @unchecked Sendable {
    private var key: String?
    private var choice: OpenAIFiling.Choice
    private let lock = NSLock()

    init(key: String?, choice: OpenAIFiling.Choice) {
        self.key = key
        self.choice = choice
    }

    func get() -> (String?, OpenAIFiling.Choice) { lock.lock(); defer { lock.unlock() }; return (key, choice) }
    func setKey(_ key: String?) { lock.lock(); self.key = key; lock.unlock() }
    func setChoice(_ choice: OpenAIFiling.Choice) { lock.lock(); self.choice = choice; lock.unlock() }
}
