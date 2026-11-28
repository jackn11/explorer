import Foundation
import Testing
@testable import ExplorerCore

/// Empty Trash, on "Trash" folders of the test's own (folders named `.Trash` in a scratch folder).
@Suite struct TrashEmptierTests {
    private func makeTrash(_ fixture: ListingFixture, _ name: String = ".Trash") throws -> URL {
        let trash = fixture.root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        return trash
    }

    private func names(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    @Test func everythingInTheTrashGoesAndNothingElse() throws {
        let fixture = try ListingFixture()
        let trash = try makeTrash(fixture)
        let other = try makeTrash(fixture, "Disk/.Trashes/501")
        let kept = try fixture.file("keep me.txt", "K")
        for name in ["a.txt", ".hidden", ".DS_Store"] {
            FileManager.default.createFile(atPath: trash.appendingPathComponent(name).path, contents: Data("x".utf8))
        }
        let folder = trash.appendingPathComponent("Folder/Deep", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.appendingPathComponent("inside.txt").path, contents: Data("x".utf8))
        FileManager.default.createFile(atPath: other.appendingPathComponent("b.txt").path, contents: Data("x".utf8))

        let items = TrashEmptier.items(in: [trash, other])
        #expect(items.map(\.lastPathComponent) == [".hidden", "Folder", "a.txt", "b.txt"])
        let control = CopyControl()
        let outcome = TrashEmptier.empty(items, control: control)
        #expect(outcome == TrashEmptier.Outcome(removed: 4))
        #expect(control.progress.filesDone == 4 && control.progress.filesTotal == 4)
        // The Trash folders stay, with Finder's own notes; nothing outside them was touched.
        #expect(names(trash) == [".DS_Store"])
        #expect(names(other).isEmpty)
        #expect(FileManager.default.fileExists(atPath: kept.path))
    }

    @Test func nothingOutsideATrashIsEverRemoved() throws {
        let fixture = try ListingFixture()
        let precious = try fixture.file("precious.txt", "P")
        let folder = try fixture.folder("Documents")
        // A folder that is no Trash gives no items.
        #expect(TrashEmptier.items(in: [fixture.root, folder]).isEmpty)
        // Handed an item outside a Trash all the same, it is refused and reported.
        let outcome = TrashEmptier.empty([precious, folder])
        #expect(outcome.removed == 0)
        #expect(outcome.kept == [precious, folder])
        #expect(FileManager.default.fileExists(atPath: precious.path))
        // A path that only looks like a Trash through a link is refused too.
        let trash = try makeTrash(fixture)
        let link = trash.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        let throughLink = link.appendingPathComponent("file.txt")
        FileManager.default.createFile(atPath: folder.appendingPathComponent("file.txt").path, contents: Data("x".utf8))
        #expect(TrashEmptier.empty([throughLink]).kept == [throughLink])
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("file.txt").path))
        // The link itself is an item of the Trash: it goes, and what it points at stays.
        #expect(TrashEmptier.empty([link]).removed == 1)
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func aLockedItemStaysAndIsReportedAndStoppingLeavesTheRest() throws {
        let fixture = try ListingFixture()
        let trash = try makeTrash(fixture)
        for name in ["a.txt", "locked.txt", "z.txt"] {
            FileManager.default.createFile(atPath: trash.appendingPathComponent(name).path, contents: Data("x".utf8))
        }
        let locked = trash.appendingPathComponent("locked.txt")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.path) }
        let outcome = TrashEmptier.empty(TrashEmptier.items(in: [trash]))
        #expect(outcome.removed == 2)
        #expect(outcome.kept == [locked])
        #expect(names(trash) == ["locked.txt"])
        // Stopped before it starts: nothing goes.
        FileManager.default.createFile(atPath: trash.appendingPathComponent("later.txt").path, contents: Data("x".utf8))
        let control = CopyControl()
        control.cancel()
        let stopped = TrashEmptier.empty(TrashEmptier.items(in: [trash]), control: control)
        #expect(stopped.stopped && stopped.removed == 0)
        #expect(names(trash) == ["later.txt", "locked.txt"])
    }
}
