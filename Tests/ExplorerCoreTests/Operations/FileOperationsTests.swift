import Foundation
import Testing
@testable import ExplorerCore

/// Rename and new folder on a throwaway folder, with undo and redo. Nothing outside that folder is
/// touched: "the Trash" here is a folder of the test's own.
@MainActor @Suite(.serialized) struct FileOperationsTests {
    /// A Trash for one test: a folder beside the fixture, removed with it. Items keep their names; a
    /// second item of the same name gets a number, as in the real Trash.
    final class TestTrash: Sendable {
        let folder: URL

        init() throws {
            folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("explorer-tests-trash-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        var names: Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []) }

        var trasher: FileOperations.Trasher {
            { [folder] url in
                let name = FileNames.firstFree(url.lastPathComponent, hasExtension: !url.hasDirectoryPath) {
                    FileChanges.exists(folder.appendingPathComponent($0))
                }
                let place = folder.appendingPathComponent(name, isDirectory: url.hasDirectoryPath)
                try FileManager.default.moveItem(at: url, to: place)
                return place
            }
        }
    }

    private let trash: TestTrash

    init() throws {
        trash = try TestTrash()
    }

    private func makeOperations() -> (FileOperations, Collector) {
        let operations = FileOperations(trash: trash.trasher)
        let collector = Collector()
        operations.onUndoFailure = { collector.sentences.append($0) }
        return (operations, collector)
    }

    @MainActor final class Collector {
        var sentences: [String] = []
    }

    private func undo(_ operations: FileOperations) async {
        operations.undoManager.undo()
        await operations.idle()
    }

    private func redo(_ operations: FileOperations) async {
        operations.undoManager.redo()
        await operations.idle()
    }

    // MARK: Low-level changes

    @Test func aMoveNeverReplacesAnything() throws {
        let fixture = try ListingFixture()
        let a = try fixture.file("a.txt", "A")
        let b = try fixture.file("b.txt", "B")
        #expect(throws: FileChangeError.nameTaken(b)) { try FileChanges.move(a, to: b) }
        #expect(try String(contentsOf: b, encoding: .utf8) == "B")
        #expect(try String(contentsOf: a, encoding: .utf8) == "A")
        // A folder in the way is not moved into either.
        let folder = try fixture.folder("Folder")
        #expect(throws: FileChangeError.self) { try FileChanges.move(a, to: folder) }
        #expect(try fixture.names() == ["a.txt", "b.txt", "Folder"])
        let missing = fixture.url("nothing.txt")
        #expect(throws: FileChangeError.notFound(missing)) { try FileChanges.move(missing, to: fixture.url("c.txt")) }
    }

    @Test func aRenameThatOnlyChangesCaseWorks() throws {
        let fixture = try ListingFixture()
        let lower = try fixture.file("readme.txt", "text")
        try FileChanges.move(lower, to: fixture.url("README.txt"))
        #expect(try fixture.names() == ["README.txt"])
    }

    @Test func aNewFolderNeedsAFreeNameAndAnExistingParent() throws {
        let fixture = try ListingFixture()
        let made = fixture.url("New", isDirectory: true)
        try FileChanges.makeFolder(at: made)
        #expect(try fixture.names() == ["New"])
        #expect(throws: FileChangeError.nameTaken(made)) { try FileChanges.makeFolder(at: made) }
        let deep = fixture.url("missing/inner", isDirectory: true)
        #expect(throws: FileChangeError.notFound(deep.deletingLastPathComponent())) { try FileChanges.makeFolder(at: deep) }
    }

    @Test func aFolderThatMayNotBeChangedRefuses() throws {
        let fixture = try ListingFixture()
        let locked = try fixture.folder("Locked")
        let inside = locked.appendingPathComponent("a.txt")
        try Data("x".utf8).write(to: inside)
        chmod(locked.path, 0o500)
        defer { chmod(locked.path, 0o700) }
        #expect(throws: FileChangeError.notPermitted(inside)) { try FileChanges.move(inside, to: locked.appendingPathComponent("b.txt")) }
        #expect(throws: FileChangeError.self) { try FileChanges.makeFolder(at: locked.appendingPathComponent("New", isDirectory: true)) }
    }

    // MARK: Rename

    @Test func renameMovesTheItemAndUndoAndRedoGoBackAndForth() async throws {
        let fixture = try ListingFixture()
        let (operations, problems) = makeOperations()
        let old = try fixture.file("draft.txt", "words")
        let new = try await operations.rename(old, to: "final.txt")
        #expect(new.lastPathComponent == "final.txt")
        #expect(try fixture.names() == ["final.txt"])
        #expect(operations.undoManager.canUndo)
        #expect(operations.undoManager.undoMenuItemTitle == "Undo Rename")

        await undo(operations)
        #expect(try fixture.names() == ["draft.txt"])
        #expect(operations.undoManager.canRedo)
        #expect(operations.undoManager.redoMenuItemTitle == "Redo Rename")
        #expect(!operations.undoManager.canUndo)

        await redo(operations)
        #expect(try fixture.names() == ["final.txt"])
        #expect(operations.undoManager.canUndo)
        #expect(try String(contentsOf: new, encoding: .utf8) == "words")
        #expect(problems.sentences.isEmpty)
    }

    @Test func aTypedSlashBecomesAColonOnDisk() async throws {
        let fixture = try ListingFixture()
        let (operations, _) = makeOperations()
        let old = try fixture.file("minutes.txt")
        let new = try await operations.rename(old, to: "minutes 1/2.txt")
        #expect(new.lastPathComponent == "minutes 1:2.txt")
        #expect(try fixture.names() == ["minutes 1:2.txt"])
    }

    @Test func renamingToTheSameNameChangesNothingAndLeavesNoUndo() async throws {
        let fixture = try ListingFixture()
        let (operations, _) = makeOperations()
        let file = try fixture.file("same.txt")
        #expect(try await operations.rename(file, to: "same.txt") == file)
        #expect(!operations.undoManager.canUndo)
    }

    @Test func aNameThatIsTakenIsRefusedAndNothingChanges() async throws {
        let fixture = try ListingFixture()
        let (operations, _) = makeOperations()
        let a = try fixture.file("a.txt", "A")
        let b = try fixture.file("b.txt", "B")
        await #expect(throws: FileChangeError.nameTaken(b)) { try await operations.rename(a, to: "b.txt") }
        #expect(try fixture.names() == ["a.txt", "b.txt"])
        #expect(try String(contentsOf: b, encoding: .utf8) == "B")
        #expect(!operations.undoManager.canUndo)
    }

    @Test func undoIsRefusedWhenTheItemWasReplacedSince() async throws {
        let fixture = try ListingFixture()
        let (operations, problems) = makeOperations()
        let old = try fixture.file("one.txt", "first")
        let new = try await operations.rename(old, to: "two.txt")
        // Something else takes the renamed file's place.
        try FileManager.default.removeItem(at: new)
        try fixture.file("two.txt", "another file")
        await undo(operations)
        #expect(try fixture.names() == ["two.txt"])
        #expect(try String(contentsOf: new, encoding: .utf8) == "another file")
        #expect(problems.sentences.count == 1)
        // What could not be undone is not offered as a redo.
        #expect(!operations.undoManager.canRedo)
    }

    @Test func undoIsRefusedWhenTheOldNameIsTakenAgain() async throws {
        let fixture = try ListingFixture()
        let (operations, problems) = makeOperations()
        let old = try fixture.file("one.txt", "first")
        try await operations.rename(old, to: "two.txt")
        try fixture.file("one.txt", "newcomer")
        await undo(operations)
        #expect(try fixture.names() == ["one.txt", "two.txt"])
        #expect(try String(contentsOf: old, encoding: .utf8) == "newcomer")
        #expect(problems.sentences.count == 1)
    }

    // MARK: New folder

    @Test func newFoldersAreNamedAsFinderNamesThem() async throws {
        let fixture = try ListingFixture()
        let (operations, _) = makeOperations()
        let first = try await operations.makeFolder(in: fixture.root)
        let second = try await operations.makeFolder(in: fixture.root)
        let third = try await operations.makeFolder(in: fixture.root)
        #expect([first, second, third].map(\.lastPathComponent) == ["untitled folder", "untitled folder 2", "untitled folder 3"])
        #expect(operations.undoManager.undoMenuItemTitle == "Undo New Folder")
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: first.path, isDirectory: &isDirectory) && isDirectory.boolValue)
    }

    @Test func undoingANewFolderMovesItToTheTrashAndRedoBringsItBack() async throws {
        let fixture = try ListingFixture()
        let (operations, problems) = makeOperations()
        let made = try await operations.makeFolder(in: fixture.root)
        await undo(operations)
        #expect(try fixture.names().isEmpty)
        #expect(trash.names == [made.lastPathComponent])
        #expect(operations.undoManager.canRedo)
        await redo(operations)
        #expect(try fixture.names() == ["untitled folder"])
        #expect(trash.names.isEmpty)
        #expect(problems.sentences.isEmpty)
    }

    @Test func aNewFolderThatWasFilledSinceIsStillOnlyMovedToTheTrashNotDeleted() async throws {
        let fixture = try ListingFixture()
        let (operations, _) = makeOperations()
        let made = try await operations.makeFolder(in: fixture.root)
        // Renamed by the user since: it is no longer at the place that was recorded.
        try FileChanges.move(made, to: fixture.url("Kept", isDirectory: true))
        await undo(operations)
        #expect(try fixture.names() == ["Kept"])
    }

    @Test func aNewFolderWithTheSelectionHoldsTheItemsAndUndoPutsThemBack() async throws {
        let fixture = try ListingFixture()
        let (operations, problems) = makeOperations()
        let a = try fixture.file("a.txt", "A")
        let b = try fixture.folder("B")
        try fixture.file("stays.txt")
        let made = try await operations.makeFolder(in: fixture.root, holding: [a, b])
        #expect(made.lastPathComponent == "New Folder With Items")
        #expect(try fixture.names() == ["New Folder With Items", "stays.txt"])
        #expect(try fixture.names(in: "New Folder With Items") == ["a.txt", "B"])
        #expect(operations.undoManager.undoMenuItemTitle == "Undo New Folder with Selection of 2 Items")

        await undo(operations)
        #expect(try fixture.names() == ["a.txt", "B", "stays.txt"])
        #expect(problems.sentences.isEmpty)
        await redo(operations)
        #expect(try fixture.names() == ["New Folder With Items", "stays.txt"])
        #expect(try fixture.names(in: "New Folder With Items") == ["a.txt", "B"])
        await undo(operations)
        #expect(try fixture.names() == ["a.txt", "B", "stays.txt"])
        #expect(trash.names == ["New Folder With Items"])
    }

    @Test func aNewFolderWithOneItemIsNamedAfterItInTheUndoMenu() async throws {
        let fixture = try ListingFixture()
        let (operations, _) = makeOperations()
        let a = try fixture.file("a.txt")
        try await operations.makeFolder(in: fixture.root, holding: [a])
        #expect(operations.undoManager.undoMenuItemTitle == "Undo New Folder with “a.txt”")
    }

    @Test func whenAnItemCannotBeMovedInNothingIsLeftHalfDone() async throws {
        let fixture = try ListingFixture()
        let (operations, _) = makeOperations()
        let a = try fixture.file("a.txt")
        let missing = fixture.url("gone.txt")
        await #expect(throws: FileChangeError.self) { try await operations.makeFolder(in: fixture.root, holding: [a, missing]) }
        #expect(try fixture.names() == ["a.txt"])
        #expect(!operations.undoManager.canUndo)
    }
}
