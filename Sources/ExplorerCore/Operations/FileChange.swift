import Foundation

/// One change Explorer made to where an item is or what it is called, as `FileOperations` reports it
/// (`onChanged`) and the record of changes keeps it (`ChangeLog`).
public struct FileChange: Sendable, Equatable {
    public enum Action: String, Codable, Sendable, CaseIterable {
        /// To another folder (also to another disk).
        case move
        /// Another name in the same folder.
        case rename
        /// To the Trash.
        case trash
        /// Out of the Trash, back to where it was.
        case putBack
        /// A new, empty folder.
        case newFolder
    }

    /// What led to the change when the user did not ask for it directly: Edit > Undo or Redo of an
    /// earlier one. Nil for a change asked for itself.
    public enum Cause: String, Codable, Sendable {
        case undo
        case redo
    }

    public var action: Action
    /// Where the item was; nil for a new folder.
    public var from: URL?
    /// Where the item is now (for the Trash, the place the system answered).
    public var to: URL
    /// The item as it is after the change, with what identifies it later.
    public var item: ChangedItem?
    public var cause: Cause?
    /// The command this change is part of: every change of one move of twelve items has the same run. An
    /// undo or redo has a run of its own and names the run it takes back or does again in `undoes`.
    public var run: String
    public var undoes: String?
    /// Why, when the change was asked for with a reason (filing gives each item its own).
    public var reason: String?
    /// The proposal that led to it, when one did (`Proposal.id`).
    public var proposal: String?

    public init(action: Action, from: URL?, to: URL, item: ChangedItem? = nil, cause: Cause? = nil, run: String,
                undoes: String? = nil, reason: String? = nil, proposal: String? = nil) {
        self.action = action
        self.from = from
        self.to = to
        self.item = item
        self.cause = cause
        self.run = run
        self.undoes = undoes
        self.reason = reason
        self.proposal = proposal
    }

    /// A move or a rename, by whether the item stayed in its folder.
    public static func placeAction(from: URL, to: URL) -> Action {
        Location.key(from.deletingLastPathComponent()) == Location.key(to.deletingLastPathComponent()) ? .rename : .move
    }

    /// A new run id: sortable by time, then random.
    public static func newRun() -> String {
        "\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8).lowercased())"
    }
}
