import ExplorerCore
import Foundation

/// What the Filing page reads and writes: the record of every change to where items are (`ChangeLog`),
/// the proposals of where items belong (`ProposalStore`), and what counts as a Trash.
public struct FilingRecords: Sendable {
    public let changes: ChangeLog
    public let proposals: ProposalStore
    /// Every Trash folder (iCloud Drive's included), for telling an item is in the Trash.
    public var trashFolders: @Sendable () -> [URL]

    public init(changes: ChangeLog, proposals: ProposalStore, trashFolders: @escaping @Sendable () -> [URL] = { [] }) {
        self.changes = changes
        self.proposals = proposals
        self.trashFolders = trashFolders
    }

    /// Records kept in memory only (tests).
    public static func inMemory() -> FilingRecords {
        FilingRecords(changes: ChangeLog(), proposals: ProposalStore())
    }
}
