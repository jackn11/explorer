import Foundation
import Testing
@testable import ExplorerCore

/// Compress and Delete Immediately, in a scratch folder of the test's own.
@MainActor @Suite struct ArchivesTests {
    /// What an archive holds, unpacked by the system's own tool into a folder of its own: the relative
    /// paths of everything in it, and the text of each file.
    private func unpacked(_ archive: URL, in fixture: ListingFixture) throws -> [String: String] {
        let place: URL
        do {
            place = try fixture.folder("unpacked-\(UUID().uuidString)")
        } catch {
            Issue.record("making the folder to unpack into: \(error)")
            throw error
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archive.path, place.path]
        do {
            try process.run()
        } catch {
            Issue.record("starting ditto: \(error)")
            throw error
        }
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        var found: [String: String] = [:]
        let enumerator = FileManager.default.enumerator(at: place, includingPropertiesForKeys: [.isDirectoryKey])
        while let url = enumerator?.nextObject() as? URL {
            let relative = String(url.standardizedFileURL.path.dropFirst(place.standardizedFileURL.path.count + 1))
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            found[relative] = isFolder ? "/" : (try? String(contentsOf: url, encoding: .utf8)) ?? "?"
        }
        do {
            try FileManager.default.removeItem(at: place)
        } catch {
            Issue.record("removing the unpacked folder: \(error)")
            throw error
        }
        return found
    }

    private func names(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    @Test func oneItemIsArchivedUnderItsOwnNameWithZipAfterIt() throws {
        let fixture = try ListingFixture()
        let file = try fixture.file("Report.pdf", "the report")
        let archive = try Archives.compress([file])
        #expect(archive.lastPathComponent == "Report.pdf.zip")
        let held = try unpacked(archive, in: fixture)
        #expect(held == ["Report.pdf": "the report"], "\(held)")
        // A second time: the name is taken, so " 2" before ".zip".
        let again = try Archives.compress([file])
        #expect(again.lastPathComponent == "Report.pdf 2.zip")
        // Nothing half-made is left: no hidden partial files.
        #expect(names(fixture.root) == ["Report.pdf", "Report.pdf 2.zip", "Report.pdf.zip"])
    }

    @Test func aFolderIsArchivedWithItsContentsInsideIt() throws {
        let fixture = try ListingFixture()
        let folder = try fixture.folder("Photos")
        _ = try fixture.file("Photos/a.txt", "A")
        _ = try fixture.folder("Photos/Inner")
        _ = try fixture.file("Photos/Inner/b.txt", "B")
        let archive = try Archives.compress([folder])
        #expect(archive.lastPathComponent == "Photos.zip")
        #expect(try unpacked(archive, in: fixture) == ["Photos": "/", "Photos/a.txt": "A", "Photos/Inner": "/", "Photos/Inner/b.txt": "B"])
    }

    @Test func severalItemsGoIntoArchiveZipEachAtItsTop() throws {
        let fixture = try ListingFixture()
        let one = try fixture.file("one.txt", "1")
        let folder = try fixture.folder("Two")
        _ = try fixture.file("Two/inside.txt", "2")
        let archive = try Archives.compress([one, folder])
        #expect(archive.lastPathComponent == "Archive.zip")
        #expect(try unpacked(archive, in: fixture) == ["one.txt": "1", "Two": "/", "Two/inside.txt": "2"])
        #expect(try Archives.compress([one, folder]).lastPathComponent == "Archive 2.zip")
        // The items themselves are untouched and nothing hidden is left beside them.
        #expect(names(fixture.root) == ["Archive 2.zip", "Archive.zip", "Two", "one.txt"])
    }

    @Test func aStoppedOrFailedCompressionLeavesNothing() throws {
        let fixture = try ListingFixture()
        let a = try fixture.file("a.txt", "A")
        let b = try fixture.file("b.txt", "B")
        let stopped = CopyControl()
        stopped.cancel()
        #expect(throws: FileChangeError.self) { try Archives.compress([a, b], control: stopped) }
        #expect(throws: FileChangeError.notFound(fixture.url("gone.txt"))) { try Archives.compress([fixture.url("gone.txt")]) }
        #expect(names(fixture.root) == ["a.txt", "b.txt"])
    }

    @Test func compressIsUndoneByMovingTheArchiveToTheTrash() async throws {
        let fixture = try ListingFixture()
        let file = try fixture.file("notes.txt", "N")
        let trash = try fixture.folder("trash")
        let operations = FileOperations(trash: { item in
            let place = trash.appendingPathComponent(item.lastPathComponent)
            try FileManager.default.moveItem(at: item, to: place)
            return place
        })
        let archive = try await operations.compress([file])
        #expect(archive.lastPathComponent == "notes.txt.zip")
        #expect(operations.undoManager.undoActionName == "Compress")
        operations.undoManager.undo()
        await operations.idle()
        #expect(!FileManager.default.fileExists(atPath: archive.path))
        #expect(names(trash) == ["notes.txt.zip"])
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    // MARK: Delete Immediately

    @Test func deleteImmediatelyRemovesTheItemsForGoodAndNothingElse() throws {
        let fixture = try ListingFixture()
        let a = try fixture.file("a.txt", "A")
        let folder = try fixture.folder("Folder")
        let inside = try fixture.file("Folder/inside.txt", "I")
        let kept = try fixture.file("kept.txt", "K")
        let control = CopyControl()
        // The folder and a file inside it are one item.
        let outcome = ImmediateDeletion.delete([a, folder, inside], control: control)
        #expect(outcome == TrashEmptier.Outcome(removed: 2))
        #expect(control.progress.filesDone == 2 && control.progress.filesTotal == 2)
        #expect(names(fixture.root) == ["kept.txt"])
        #expect(FileManager.default.fileExists(atPath: kept.path))
    }

    @Test func aLockedItemStaysAndIsReported() throws {
        let fixture = try ListingFixture()
        let locked = try fixture.file("locked.txt", "L")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        let outcome = ImmediateDeletion.delete([locked])
        #expect(outcome.removed == 0 && outcome.kept == [locked])
        #expect(FileManager.default.fileExists(atPath: locked.path))
    }

    @Test func disksTheHomeFolderAndWhatHoldsItAreNeverDeleted() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        for url in [URL(fileURLWithPath: "/"), home, home.deletingLastPathComponent(), URL(fileURLWithPath: "/System/Volumes/Data")] {
            #expect(ImmediateDeletion.isProtected(url), "\(url.path)")
        }
        let fixture = try ListingFixture()
        #expect(!ImmediateDeletion.isProtected(try fixture.file("plain.txt")))
        // (The refusal itself is not tried on real folders here: a mistake in it would remove them.)
    }
}
