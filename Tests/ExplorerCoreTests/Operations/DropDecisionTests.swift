import Foundation
import Testing
@testable import ExplorerCore

/// Finder's rules for a drop, as a table: no disk is looked at.
@Suite struct DropDecisionTests {
    private let disk: Int32 = 1
    private let otherDisk: Int32 = 2

    private func item(_ path: String, on volume: Int32? = 1, canLeave: Bool = true) -> DraggedItem {
        DraggedItem(url: URL(fileURLWithPath: path), volume: volume, canLeave: canLeave)
    }

    private func folder(_ path: String, on volume: Int32? = 1, writable: Bool = true) -> DropTarget {
        DropTarget(folder: URL(fileURLWithPath: path, isDirectory: true), volume: volume, isWritable: writable)
    }

    private func action(_ items: [DraggedItem], _ target: DropTarget, option: Bool = false, command: Bool = false,
                        allowed: DropAllowance = .all) -> DropAction {
        DropDecision.action(items: items, target: target, option: option, command: command, allowed: allowed)
    }

    @Test func onTheSameDiskAMoveElsewhereACopy() {
        #expect(action([item("/a/x.txt")], folder("/b")) == .move)
        #expect(action([item("/a/x.txt", on: otherDisk)], folder("/b")) == .copy)
        // Several items: all on the folder's disk to be moved.
        #expect(action([item("/a/x.txt"), item("/c/y.txt", on: otherDisk)], folder("/b")) == .copy)
        // An item that could not be looked at is not taken to be on the same disk.
        #expect(action([item("/a/x.txt", on: nil)], folder("/b")) == .copy)
    }

    @Test func optionCopiesAndCommandMoves() {
        #expect(action([item("/a/x.txt")], folder("/b"), option: true) == .copy)
        #expect(action([item("/a/x.txt", on: otherDisk)], folder("/b"), command: true) == .move)
        // Option and Command together make an alias, where the source allows a link.
        #expect(action([item("/a/x.txt")], folder("/b"), option: true, command: true) == .alias)
        #expect(action([item("/a/x.txt")], folder("/b"), option: true, command: true, allowed: [.copy, .move]) == .none)
        // Option in the folder the item is in: a copy there ("x copy.txt").
        #expect(action([item("/b/x.txt")], folder("/b"), option: true) == .copy)
    }

    @Test func whatCannotBeDoneIsNothing() {
        // A folder that cannot take files.
        #expect(action([item("/a/x.txt")], folder("/b", writable: false)) == .none)
        // A folder dropped on itself, or into a folder inside it.
        #expect(action([item("/a/Folder")], folder("/a/Folder")) == .none)
        #expect(action([item("/a/Folder")], folder("/a/Folder/Inside")) == .none)
        // A name that only begins like it is another folder.
        #expect(action([item("/a/Folder")], folder("/a/Folder 2")) == .move)
        // Moved into the folder it is already in.
        #expect(action([item("/b/x.txt")], folder("/b")) == .none)
        #expect(action([item("/b/x.txt")], folder("/b"), command: true) == .none)
        // Nothing dragged.
        #expect(action([], folder("/b")) == .none)
    }

    @Test func anItemThatCannotLeaveItsFolderIsCopied() {
        #expect(action([item("/a/x.txt", canLeave: false)], folder("/b")) == .copy)
        // Asked to move it: nothing.
        #expect(action([item("/a/x.txt", canLeave: false)], folder("/b"), command: true) == .none)
    }

    @Test func onlyWhatTheSourceAllows() {
        // A mail attachment can only be copied.
        #expect(action([item("/a/x.txt")], folder("/b"), allowed: .copy) == .copy)
        #expect(action([item("/a/x.txt")], folder("/b"), command: true, allowed: .copy) == .copy)
        #expect(action([item("/a/x.txt", on: otherDisk)], folder("/b"), allowed: .move) == .none)
        #expect(action([item("/a/x.txt")], folder("/b"), allowed: []) == .none)
    }

    /// An application dragged out of an Applications folder is not moved: Finder makes an alias of it.
    @Test func applicationsDraggedOutOfApplicationsMakeAliases() {
        func app(_ path: String) -> DraggedItem {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            return DraggedItem(url: url, volume: 1, canLeave: true, isInstalledApplication: DraggedItem.isInstalledApplication(url))
        }
        #expect(DraggedItem.isInstalledApplication(URL(fileURLWithPath: "/Applications/Safari.app", isDirectory: true)))
        #expect(DraggedItem.isInstalledApplication(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app", isDirectory: true)))
        // Not an application, and an application somewhere else.
        #expect(!DraggedItem.isInstalledApplication(URL(fileURLWithPath: "/Applications/Notes.txt")))
        #expect(!DraggedItem.isInstalledApplication(URL(fileURLWithPath: "/Users/Shared/Tool.app", isDirectory: true)))
        #expect(action([app("/Applications/Safari.app")], folder("/b")) == .alias)
        // With a key held the key decides: Option copies, Command moves.
        #expect(action([app("/Applications/Safari.app")], folder("/b"), option: true) == .copy)
        #expect(action([app("/Applications/Safari.app")], folder("/b"), command: true) == .move)
        // Into another Applications folder: the plain rule.
        #expect(action([app("/Applications/Safari.app")], folder("/Applications/Utilities")) == .move)
        // Together with something that is not an installed application: the plain rule.
        #expect(action([app("/Applications/Safari.app"), item("/a/x.txt")], folder("/b")) == .move)
        // A source that allows no link: the plain rule.
        #expect(action([app("/Applications/Safari.app")], folder("/b"), allowed: [.copy, .move]) == .move)
    }
}
