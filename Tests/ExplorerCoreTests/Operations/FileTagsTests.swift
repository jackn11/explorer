import Foundation
import Testing
@testable import ExplorerCore

/// Tags: read and written whole, changed for several items at once, undone and done again. On a scratch
/// folder: nothing of the user's is tagged.
@MainActor @Suite(.serialized) struct FileTagsTests {
    private let trash: FileOperationsTests.TestTrash

    init() throws {
        trash = try FileOperationsTests.TestTrash()
    }

    @Test func aChangeAddsTakesOffOrSetsWithoutDoubles() {
        #expect(TagChange.add("Red").applied(to: []) == ["Red"])
        #expect(TagChange.add("Red").applied(to: ["Work"]) == ["Work", "Red"])
        #expect(TagChange.add("red").applied(to: ["Red"]) == ["Red"])
        #expect(TagChange.remove("Red").applied(to: ["Work", "red"]) == ["Work"])
        #expect(TagChange.remove("Red").applied(to: []) == [])
        #expect(TagChange.set(["A", "B", "a"]).applied(to: ["C"]) == ["A", "B"])
        #expect(TagChange.set([]).applied(to: ["C"]) == [])
        #expect(TagChange.edit(add: ["New", "work"], remove: ["Red"]).applied(to: ["Red", "Work"]) == ["Work", "New"])
    }

    @Test func tagsAreWrittenAndReadBackWhole() throws {
        let fixture = try ListingFixture()
        let a = try fixture.file("a.txt", "A")
        #expect(FileTags.read(a).isEmpty)
        try FileTags.write(["Red", "Project X"], to: a)
        #expect(FileTags.read(a) == ["Red", "Project X"])
        try FileTags.write([], to: a)
        #expect(FileTags.read(a).isEmpty)
        #expect(throws: FileChangeError.notFound(fixture.url("missing.txt"))) { try FileTags.write(["Red"], to: fixture.url("missing.txt")) }
    }

    @Test func aTagIsAddedToSeveralItemsAndUndoTakesItOffWhereItWasAdded() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let a = try fixture.file("a.txt", "A")
        let b = try fixture.file("b.txt", "B")
        let folder = try fixture.folder("Folder")
        try FileTags.write(["Red"], to: b)
        try await operations.changeTags(.add("Red"), of: [a, b, folder])
        #expect(FileTags.read(a) == ["Red"])
        #expect(FileTags.read(b) == ["Red"])
        #expect(FileTags.read(folder) == ["Red"])
        #expect(operations.undoManager.undoMenuItemTitle == "Undo Add Tag “Red”")
        operations.undoManager.undo()
        await operations.idle()
        // Off where it was added; b had it before and keeps it.
        #expect(FileTags.read(a).isEmpty)
        #expect(FileTags.read(b) == ["Red"])
        #expect(FileTags.read(folder).isEmpty)
        operations.undoManager.redo()
        await operations.idle()
        #expect(FileTags.read(a) == ["Red"])
    }

    @Test func takingOffAndSettingTagsAreUndoneToo() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let a = try fixture.file("a.txt", "A")
        try FileTags.write(["Red", "Work"], to: a)
        try await operations.changeTags(.remove("Red"), of: [a])
        #expect(FileTags.read(a) == ["Work"])
        #expect(operations.undoManager.undoMenuItemTitle == "Undo Remove Tag “Red”")
        try await operations.changeTags(.set([]), of: [a])
        #expect(FileTags.read(a).isEmpty)
        #expect(operations.undoManager.undoMenuItemTitle == "Undo Edit Tags")
        operations.undoManager.undo()
        await operations.idle()
        #expect(FileTags.read(a) == ["Work"])
        operations.undoManager.undo()
        await operations.idle()
        #expect(FileTags.read(a) == ["Red", "Work"])
        // Nothing to change: no undo step.
        let other = FileOperations(trash: trash.trasher)
        try await other.changeTags(.add("Red"), of: [a])
        #expect(!other.undoManager.canUndo)
    }

    @Test func undoLeavesTagsThatWereChangedAgainSinceAndSaysSo() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        var problems: [String] = []
        operations.onUndoFailure = { problems.append($0) }
        let a = try fixture.file("a.txt", "A")
        try await operations.changeTags(.add("Red"), of: [a])
        try FileTags.write(["Red", "Blue"], to: a)
        operations.undoManager.undo()
        await operations.idle()
        #expect(FileTags.read(a) == ["Red", "Blue"])
        #expect(problems.count == 1)
    }
}
