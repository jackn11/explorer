import Foundation
import Testing
@testable import ExplorerCore

/// Put Back from the Trash, and Explorer's journal of where trashed items came from. "The Trash" is a folder
/// of the test's own.
@MainActor @Suite(.serialized) struct PutBackTests {
    private let trash: FileOperationsTests.TestTrash

    init() throws {
        trash = try FileOperationsTests.TestTrash()
    }

    @Test func theJournalRemembersWhereTrashedItemsCameFromAndForgetsWhatLeft() async throws {
        let fixture = try ListingFixture()
        let file = fixture.root.appendingPathComponent("journal.json")
        let inTrash = try fixture.file("in trash.txt", "x")
        let gone = fixture.url("gone.txt")
        let original = fixture.url("Documents/report.txt")
        let journal = TrashJournal(file: file)
        await journal.note([(original: original, inTrash: inTrash), (original: fixture.url("b.txt"), inTrash: gone)])
        #expect(await journal.original(of: inTrash)?.path == original.path)
        // Read again from its file: what is no longer in the Trash is dropped.
        let again = TrashJournal(file: file)
        #expect(await again.original(of: inTrash)?.path == original.path)
        #expect(await again.original(of: gone) == nil)
        await again.forget([inTrash])
        #expect(await again.original(of: inTrash) == nil)
        #expect(await TrashJournal(file: file).original(of: inTrash) == nil)
    }

    /// A place in the Trash is a name, and names come back: once the trashed item is gone from there
    /// (the Trash was emptied), another item of the same name is not sent to where the first one came
    /// from.
    @Test func anItemThatTookATrashedItemsPlaceIsNotPutWhereThatOneCameFrom() async throws {
        let fixture = try ListingFixture()
        let file = fixture.root.appendingPathComponent("journal.json")
        let inTrash = try fixture.file("report.txt", "first")
        let journal = TrashJournal(file: file)
        await journal.note([(original: fixture.url("A/report.txt"), inTrash: inTrash)])
        #expect(await journal.original(of: inTrash)?.path == fixture.url("A/report.txt").path)
        // Read again from its file, the item still there: the same answer.
        #expect(await TrashJournal(file: file).original(of: inTrash)?.path == fixture.url("A/report.txt").path)
        // The Trash is emptied, and another report.txt lands at the same place.
        try FileManager.default.removeItem(at: inTrash)
        try await Task.sleep(for: .milliseconds(30))
        _ = try fixture.file("report.txt", "second")
        #expect(await TrashJournal(file: file).original(of: inTrash) == nil)
        #expect(await journal.original(of: inTrash) == nil)
        // And it stays forgotten.
        #expect(await TrashJournal(file: file).original(of: inTrash) == nil)
    }

    @Test func moveToTrashTellsWhereEachItemWent() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        var told: [(original: URL, inTrash: URL)] = []
        operations.onTrashed = { told += $0 }
        let a = try fixture.file("a.txt", "A")
        try await operations.trash([a])
        #expect(told.map(\.original) == [a])
        #expect(told.map { $0.inTrash.lastPathComponent } == ["a.txt"])
        #expect(told.first.map { FileManager.default.fileExists(atPath: $0.inTrash.path) } == true)
    }

    /// Move to Trash all at once (the app asks Finder): every item is tried, those that went can be undone,
    /// and the first that did not is said. When it cannot be done that way, each item goes by itself.
    @Test func moveToTrashAllAtOnceKeepsWhatWentAndSaysWhatDidNot() async throws {
        let fixture = try ListingFixture()
        let trashFolder = trash.folder
        let operations = FileOperations(trash: trash.trasher, userTrash: { urls in
            urls.map { url -> Result<URL, FileChangeError> in
                guard url.lastPathComponent != "stays.txt" else { return .failure(.notPermitted(url)) }
                let place = trashFolder.appendingPathComponent(url.lastPathComponent)
                do { try FileManager.default.moveItem(at: url, to: place) } catch { return .failure(.notPermitted(url)) }
                return .success(place)
            }
        })
        let a = try fixture.file("a.txt", "A")
        let stays = try fixture.file("stays.txt", "S")
        let c = try fixture.file("c.txt", "C")
        // What went is returned (the window says which stayed); only when nothing went is it an error.
        let went = try await operations.trash([a, stays, c])
        #expect(went == [a, c])
        #expect(try fixture.names() == ["stays.txt"])
        await #expect(throws: FileChangeError.notPermitted(stays)) { try await operations.trash([stays]) }
        #expect(operations.undoManager.undoMenuItemTitle == "Undo Move of 2 Items")
        operations.undoManager.undo()
        await operations.idle()
        #expect(try fixture.names() == ["a.txt", "stays.txt", "c.txt"])
        // It cannot be done all at once (nil): each item goes by itself.
        let byItself = FileOperations(trash: trash.trasher, userTrash: { _ in nil })
        let gone = try await byItself.trash([a])
        #expect(gone == [a])
        #expect(try fixture.names() == ["stays.txt", "c.txt"])
    }

    @Test func itemsArePutBackWhereTheyWereUnderTheNameTheyHad() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        try fixture.folder("Documents")
        let inTrash = try fixture.file("report 12.30.01.pdf", "pages")
        let original = fixture.url("Documents/report.pdf")
        let back = try await operations.putBack([(inTrash: inTrash, original: original)]) { _ in .stop }
        #expect(back.map(\.path) == [original.path])
        #expect(try fixture.names(in: "Documents") == ["report.pdf"])
        #expect(!FileManager.default.fileExists(atPath: inTrash.path))
        #expect(!operations.undoManager.canUndo)
    }

    @Test func aNameTakenWhereItGoesIsAskedAboutAndAMissingFolderIsSaid() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        try fixture.folder("Documents")
        try fixture.file("Documents/report.pdf", "newer")
        let inTrash = try fixture.file("report.pdf", "older")
        var asked: [String] = []
        let back = try await operations.putBack([(inTrash: inTrash, original: fixture.url("Documents/report.pdf"))]) { existing in
            asked.append(existing.lastPathComponent)
            return .keepBoth
        }
        #expect(asked == ["report.pdf"])
        #expect(back.map(\.lastPathComponent) == ["report 2.pdf"])
        #expect(try fixture.names(in: "Documents") == ["report.pdf", "report 2.pdf"])
        // The folder it was in is gone: said, and the item stays in the Trash.
        let other = try fixture.file("other.txt", "x")
        let missing = fixture.url("Gone", isDirectory: true)
        do {
            try await operations.putBack([(inTrash: other, original: missing.appendingPathComponent("other.txt"))]) { _ in .stop }
            Issue.record("put back into a folder that is not there")
        } catch {
            guard case .notFound(let folder) = error else {
                Issue.record("another error: \(error)")
                return
            }
            #expect(Location.key(folder) == Location.key(missing))
        }
        #expect(FileManager.default.fileExists(atPath: other.path))
    }
}
