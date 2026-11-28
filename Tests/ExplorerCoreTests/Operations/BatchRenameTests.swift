import Foundation
import Testing
@testable import ExplorerCore

/// Renaming several items at once: the new names, the checks on them, and the renaming itself.
@MainActor @Suite struct BatchRenameTests {
    private let names = ["IMG_0001.JPG", "IMG_0002.JPG", "Notes v1.2"]
    private let folders = [false, false, true]

    @Test func replaceTextChangesTheNameAndKeepsTheExtension() {
        #expect(BatchRename.newNames(for: names, isFolder: folders, rule: .replace(find: "IMG_", with: "Holiday ")) ==
                ["Holiday 0001.JPG", "Holiday 0002.JPG", "Notes v1.2"])
        // The extension is not part of what is searched; a folder's dots are part of its name.
        #expect(BatchRename.newNames(for: names, isFolder: folders, rule: .replace(find: "JPG", with: "png")) == names)
        #expect(BatchRename.newNames(for: ["Notes v1.2"], isFolder: [true], rule: .replace(find: ".2", with: ".3")) == ["Notes v1.3"])
        // Case for case; nothing to find changes nothing.
        #expect(BatchRename.newNames(for: names, isFolder: folders, rule: .replace(find: "img", with: "x")) == names)
        #expect(BatchRename.newNames(for: names, isFolder: folders, rule: .replace(find: "", with: "x")) == names)
    }

    @Test func addTextGoesAfterOrBeforeTheName() {
        #expect(BatchRename.newNames(for: names, isFolder: folders, rule: .add(text: " old", place: .afterName)) ==
                ["IMG_0001 old.JPG", "IMG_0002 old.JPG", "Notes v1.2 old"])
        #expect(BatchRename.newNames(for: names, isFolder: folders, rule: .add(text: "2026 ", place: .beforeName)) ==
                ["2026 IMG_0001.JPG", "2026 IMG_0002.JPG", "2026 Notes v1.2"])
    }

    @Test func formatNumbersTheItemsInTheirOrder() {
        #expect(BatchRename.newNames(for: names, isFolder: folders, rule: .format(.nameAndIndex, text: "Trip", place: .afterName, startAt: 1)) ==
                ["Trip1.JPG", "Trip2.JPG", "Trip3"])
        #expect(BatchRename.newNames(for: names, isFolder: folders, rule: .format(.nameAndIndex, text: "Trip ", place: .afterName, startAt: 9)) ==
                ["Trip 9.JPG", "Trip 10.JPG", "Trip 11"])
        #expect(BatchRename.newNames(for: names, isFolder: folders, rule: .format(.nameAndIndex, text: " Trip", place: .beforeName, startAt: 1)) ==
                ["1 Trip.JPG", "2 Trip.JPG", "3 Trip"])
        #expect(BatchRename.newNames(for: names, isFolder: folders, rule: .format(.nameAndCounter, text: "Trip", place: .afterName, startAt: 1)) ==
                ["Trip00001.JPG", "Trip00002.JPG", "Trip00003"])
        let date = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: .current, year: 2026, month: 11, day: 26,
                                  hour: 1, minute: 45, second: 30).date!
        #expect(BatchRename.newNames(for: ["a.txt"], isFolder: [false], rule: .format(.nameAndDate, text: "Scan", place: .afterName, startAt: 1),
                                     date: date) == ["Scan 2026-11-26 at 01.45.30.txt"])
    }

    @Test func namesThatCannotBeUsedAreRefusedBeforeAnythingIsRenamed() {
        let old = ["a.txt", "b.txt"]
        let existing = ["a.txt", "b.txt", "c.txt", "Folder"]
        #expect(BatchRename.refusal(old: old, new: ["x.txt", "y.txt"], existing: existing) == nil)
        // A name another item has, even one of those renamed, whatever its case.
        #expect(BatchRename.refusal(old: old, new: ["C.txt", "y.txt"], existing: existing) == .taken("C.txt"))
        #expect(BatchRename.refusal(old: old, new: ["b.txt", "y.txt"], existing: existing) == .taken("b.txt"))
        // Two items with one name.
        #expect(BatchRename.refusal(old: old, new: ["x.txt", "X.txt"], existing: existing) == .sameNameTwice("X.txt"))
        // A change of case only is the item's own name.
        #expect(BatchRename.refusal(old: old, new: ["A.txt", "b.txt"], existing: existing) == nil)
        #expect(BatchRename.refusal(old: old, new: [" ", "y.txt"], existing: existing) == .empty)
        #expect(BatchRename.refusal(old: old, new: [".x", "y.txt"], existing: existing) == .beginsWithDot(".x"))
        // A colon cannot be typed into a name (on disk it is how a "/" is kept, so the item would show
        // under another name than the one asked for), and "." and ".." are no names; as for one name
        // typed in place. An item that keeps its name is left alone, whatever its name is.
        #expect(BatchRename.refusal(old: old, new: ["a:b.txt", "y.txt"], existing: existing) == .notAllowed("a:b.txt"))
        #expect(BatchRename.refusal(old: old, new: ["x.txt", ".."], existing: existing) == .notAllowed(".."))
        #expect(BatchRename.refusal(old: ["a:b", "b.txt"], new: ["a:b", "y.txt"], existing: ["a:b", "b.txt"]) == nil)
    }

    @Test func renamingSeveralIsOneUndoStep() async throws {
        let fixture = try ListingFixture()
        let a = try fixture.file("a.txt", "A")
        let b = try fixture.file("b.txt", "B")
        let operations = FileOperations(trash: { _ in throw CocoaError(.featureUnsupported) })
        let moved = try await operations.renameAll([(a, "Trip1.txt"), (b, "Trip2.txt")])
        #expect(moved.map(\.lastPathComponent) == ["Trip1.txt", "Trip2.txt"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.path).sorted() == ["Trip1.txt", "Trip2.txt"])
        #expect(operations.undoManager.undoActionName == "Rename 2 Items")
        operations.undoManager.undo()
        await operations.idle()
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.path).sorted() == ["a.txt", "b.txt"])
        operations.undoManager.redo()
        await operations.idle()
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.path).sorted() == ["Trip1.txt", "Trip2.txt"])
        // An item whose name does not change is left alone.
        let same = try await operations.renameAll([(fixture.url("Trip1.txt"), "Trip1.txt")])
        #expect(same.map(\.lastPathComponent) == ["Trip1.txt"])
    }
}
