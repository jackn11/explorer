import Foundation
import Testing
@testable import ExplorerCore

/// A second volume for the tests: a small APFS disk image made in a scratch folder (`explorer-tests-<uuid>`,
/// which `scripts/mac-clean.sh` knows) and attached there out of sight (`-nobrowse -noautoopen`), so it
/// shows in no Finder window, on no desktop and in no sidebar. Detached and removed when the test lets go
/// of it.
final class ScratchVolume {
    let folder: URL
    /// Where the volume is mounted (with the temporary directory's link resolved, as the system reports
    /// paths).
    let root: URL

    init() throws {
        let given = (NSTemporaryDirectory() as NSString).appendingPathComponent("explorer-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: given + "/volume", withIntermediateDirectories: true)
        guard let resolved = realpath(given, nil) else { throw CocoaError(.fileNoSuchFile) }
        defer { free(resolved) }
        folder = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        root = folder.appendingPathComponent("volume", isDirectory: true)
        do {
            try Self.run(["create", "-quiet", "-size", "32m", "-fs", "APFS", "-volname", "ExplorerMoves", "-type", "SPARSE",
                          folder.appendingPathComponent("image").path])
            try Self.run(["attach", folder.appendingPathComponent("image.sparseimage").path, "-quiet", "-nobrowse", "-noautoopen",
                          "-mountpoint", root.path])
            // No Spotlight indexer holds the volume open when it is detached.
            FileManager.default.createFile(atPath: root.appendingPathComponent(".metadata_never_index").path, contents: Data())
        } catch {
            cleanUp()
            throw error
        }
    }

    deinit { cleanUp() }

    func cleanUp() {
        try? Self.run(["detach", root.path, "-quiet", "-force"])
        try? FileManager.default.removeItem(at: folder)
    }

    struct ToolFailed: Error {
        let status: Int32
    }

    private static func run(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ToolFailed(status: process.terminationStatus) }
    }

    func url(_ name: String, isDirectory: Bool = false) -> URL {
        root.appendingPathComponent(name, isDirectory: isDirectory)
    }

    /// The names on the volume, without the ones the system or the test put there.
    func names(in folder: String? = nil) throws -> Set<String> {
        let path = folder.map { root.appendingPathComponent($0).path } ?? root.path
        return Set(try FileManager.default.contentsOfDirectory(atPath: path)).filter { !$0.hasPrefix(".") }
    }
}

/// Moves to another disk (`CrossVolumeMove`, and `FileOperations.move` across volumes), from a scratch folder
/// on the startup disk to a scratch disk image. "The Trash" is a folder of the test's own on each volume.
@MainActor @Suite(.serialized) struct CrossVolumeMoveTests {
    private let fixture: ListingFixture
    private let volume: ScratchVolume

    init() throws {
        fixture = try ListingFixture()
        volume = try ScratchVolume()
    }

    /// A Trash on each volume, as the real one: an item goes to a folder on its own volume.
    private var trasher: FileOperations.Trasher {
        let volumeRoot = volume.root.path
        let localTrash = fixture.root.appendingPathComponent(".test-trash", isDirectory: true)
        let volumeTrash = volume.root.appendingPathComponent(".test-trash", isDirectory: true)
        return { url in
            let trash = url.path.hasPrefix(volumeRoot + "/") ? volumeTrash : localTrash
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let place = trash.appendingPathComponent(url.lastPathComponent, isDirectory: url.hasDirectoryPath)
            try FileManager.default.moveItem(at: url, to: place)
            return place
        }
    }

    private func text(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    @Test func theTwoPlacesAreOnDifferentVolumes() throws {
        let a = try fixture.file("a.txt", "A")
        #expect(!CrossVolumeMove.isSameVolume(a, volume.root))
        #expect(CrossVolumeMove.isSameVolume(a, fixture.root))
        // A folder of the volume, and an item that is not there: no answer, so the rename may say.
        #expect(CrossVolumeMove.isSameVolume(fixture.url("missing"), volume.root))
    }

    @Test func aFileAndAFolderMoveToTheOtherDiskWithEverythingTheyHave() throws {
        let a = try fixture.file("a.txt", "some text")
        let modified = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: a.path)
        var tagged = a
        var values = URLResourceValues()
        values.tagNames = ["Red"]
        try tagged.setResourceValues(values)
        let folder = try fixture.folder("Folder")
        try fixture.file("Folder/inside.txt", "inside")
        try fixture.file("Folder/.hidden", "hidden")
        try FileManager.default.createSymbolicLink(atPath: fixture.path("Folder/link"), withDestinationPath: "inside.txt")
        let control = CopyControl()
        try CrossVolumeMove.move(a, to: volume.url("a.txt"), control: control)
        try CrossVolumeMove.move(folder, to: volume.url("Folder", isDirectory: true), control: control)
        // Gone from where they were; there on the other disk, with contents, dates, tags and the link.
        #expect(try fixture.names().isEmpty)
        #expect(try volume.names() == ["a.txt", "Folder"])
        #expect(try text(volume.url("a.txt")) == "some text")
        let moved = try volume.url("a.txt").resourceValues(forKeys: [.contentModificationDateKey, .tagNamesKey])
        #expect(moved.contentModificationDate == modified)
        #expect(moved.tagNames == ["Red"])
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: volume.url("Folder").path)) == ["inside.txt", ".hidden", "link"])
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: volume.url("Folder/link").path) == "inside.txt")
        // Nothing hidden is left behind on the other disk, and the progress reached its end.
        #expect(try FileManager.default.contentsOfDirectory(atPath: volume.root.path).filter { $0.hasPrefix(".explorer-") }.isEmpty)
        #expect(control.progress.bytesTotal > 0)
        #expect(control.progress.bytesDone == control.progress.bytesTotal)
    }

    /// The original changed while it was being copied: it stays where it was, as it is now, and the copy
    /// is taken away.
    @Test func anOriginalThatChangesDuringTheCopyStaysAndTheCopyIsTakenAway() throws {
        let folder = try fixture.folder("Folder")
        try fixture.file("Folder/inside.txt", "before")
        let destination = volume.url("Folder", isDirectory: true)
        #expect(throws: FileChangeError.changedWhileMoving(folder)) {
            try CrossVolumeMove.move(folder, to: destination) {
                try? Data("after, and longer".utf8).write(to: URL(fileURLWithPath: fixture.path("Folder/inside.txt")))
            }
        }
        #expect(try text(fixture.url("Folder/inside.txt")) == "after, and longer")
        #expect(try volume.names().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: volume.root.path).filter { $0.hasPrefix(".explorer-") }.isEmpty)
        // A file added inside it is a change too.
        #expect(throws: FileChangeError.changedWhileMoving(folder)) {
            try CrossVolumeMove.move(folder, to: destination) {
                _ = try? fixture.file("Folder/new.txt", "new")
            }
        }
        #expect(try fixture.names(in: "Folder") == ["inside.txt", "new.txt"])
        #expect(try volume.names().isEmpty)
    }

    @Test func aLockedItemOrOneHoldingALockedItemIsNotMovedAndNothingIsCopied() throws {
        let a = try fixture.file("a.txt", "A")
        let folder = try fixture.folder("Folder")
        let inside = try fixture.file("Folder/inside.txt", "in")
        defer {
            lchflags(a.path, 0)
            lchflags(inside.path, 0)
        }
        #expect(lchflags(a.path, UInt32(UF_IMMUTABLE)) == 0)
        #expect(lchflags(inside.path, UInt32(UF_IMMUTABLE)) == 0)
        #expect(throws: FileChangeError.locked(a)) { try CrossVolumeMove.move(a, to: volume.url("a.txt")) }
        #expect(throws: FileChangeError.locked(inside)) { try CrossVolumeMove.move(folder, to: volume.url("Folder", isDirectory: true)) }
        #expect(try fixture.names() == ["a.txt", "Folder"])
        #expect(try volume.names().isEmpty)
    }

    @Test func aStoppedMoveLeavesNothingOnTheOtherDiskAndTheOriginalStays() throws {
        let a = try fixture.file("a.txt", String(repeating: "x", count: 100_000))
        let control = CopyControl()
        control.cancel()
        #expect(throws: FileChangeError.other(CopyEngine.cancelledDescription)) {
            try CrossVolumeMove.move(a, to: volume.url("a.txt"), control: control)
        }
        #expect(try fixture.names() == ["a.txt"])
        #expect(try volume.names().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: volume.root.path).filter { $0.hasPrefix(".explorer-") }.isEmpty)
    }

    /// Move Item Here, and later drops, go through `FileOperations.move`: across volumes it copies and
    /// removes, and Undo and Redo carry the items back and forth (Moving to another disk said "not built
    /// yet" before, 2026-11-25).
    @Test func movingToAnotherDiskIsUndoneByMovingBackAndCanBeDoneAgain() async throws {
        let operations = FileOperations(trash: trasher)
        var problems: [String] = []
        operations.onUndoFailure = { problems.append($0) }
        let a = try fixture.file("a.txt", "A")
        let folder = try fixture.folder("Folder")
        try fixture.file("Folder/inside.txt", "in")
        let control = CopyControl()
        let moved = try await operations.move([a, folder], into: volume.root, control: control) { _ in .stop }
        #expect(moved.map(\.lastPathComponent) == ["a.txt", "Folder"])
        #expect(try fixture.names().isEmpty)
        #expect(try volume.names() == ["a.txt", "Folder"])
        #expect(operations.undoManager.undoMenuItemTitle == "Undo Move of 2 Items")
        operations.undoManager.undo()
        await operations.idle()
        #expect(try fixture.names() == ["a.txt", "Folder"])
        #expect(try text(a) == "A")
        #expect(try fixture.names(in: "Folder") == ["inside.txt"])
        #expect(try volume.names().isEmpty)
        operations.undoManager.redo()
        await operations.idle()
        #expect(try volume.names() == ["a.txt", "Folder"])
        #expect(try fixture.names().isEmpty)
        // Undone once more: the copies made by the redo are the ones checked, and they are still there.
        operations.undoManager.undo()
        await operations.idle()
        #expect(try fixture.names() == ["a.txt", "Folder"])
        #expect(problems.isEmpty)
    }

    @Test func aNameTakenOnTheOtherDiskIsAskedAboutAndReplaceIsUndone() async throws {
        let operations = FileOperations(trash: trasher)
        let a = try fixture.file("a.txt", "new A")
        try Data("old A".utf8).write(to: volume.url("a.txt"))
        var asked: [String] = []
        try await operations.move([a], into: volume.root) { existing in
            asked.append(existing.lastPathComponent)
            return .replace
        }
        #expect(asked == ["a.txt"])
        #expect(try text(volume.url("a.txt")) == "new A")
        #expect(try fixture.names().isEmpty)
        // The one it replaced is in the other disk's Trash, and comes back with Undo.
        operations.undoManager.undo()
        await operations.idle()
        #expect(try text(volume.url("a.txt")) == "old A")
        #expect(try text(a) == "new A")
        // Keep Both: the moved item gets the next free name there.
        let kept = try await operations.move([a], into: volume.root) { _ in .keepBoth }
        #expect(kept.map(\.lastPathComponent) == ["a 2.txt"])
        #expect(try volume.names() == ["a.txt", "a 2.txt"])
    }

    @Test func aLockedItemIsToldAndTheOthersBeforeItAreMoved() async throws {
        let operations = FileOperations(trash: trasher)
        let a = try fixture.file("a.txt", "A")
        let locked = try fixture.file("b.txt", "B")
        defer { lchflags(locked.path, 0) }
        #expect(lchflags(locked.path, UInt32(UF_IMMUTABLE)) == 0)
        await #expect(throws: FileChangeError.locked(locked)) {
            try await operations.move([a, locked], into: volume.root) { _ in .stop }
        }
        #expect(try volume.names() == ["a.txt"])
        #expect(try fixture.names() == ["b.txt"])
        #expect(operations.undoManager.undoMenuItemTitle == "Undo Move of “a.txt”")
    }

    /// Rename on a disk's top folder renames the disk, as in Finder; undo gives it its old name back.
    @Test func aDiskIsRenamedByItsName() async throws {
        let operations = FileOperations(trash: trasher)
        // (Read afresh each time; the disk takes its new name a moment after the rename returns, as after
        // the undo: the full suite once read the old one at once, 2026-11-26.)
        let name = { () -> String? in
            var root = self.volume.root
            root.removeAllCachedResourceValues()
            return (try? root.resourceValues(forKeys: [.volumeNameKey]))?.volumeName
        }
        let before = try #require(name())
        let renamed = try await operations.rename(volume.root, to: "Renamed Disk")
        #expect(renamed == volume.root)
        for _ in 0..<30 where name() != "Renamed Disk" { try await Task.sleep(for: .milliseconds(100)) }
        #expect(name() == "Renamed Disk")
        #expect(operations.undoManager.undoActionName == "Rename")
        operations.undoManager.undo()
        await operations.idle()
        for _ in 0..<30 where name() != before { try await Task.sleep(for: .milliseconds(100)) }
        #expect(name() == before)
    }

    /// Finder's check before a copy: an item that does not fit on the disk it should go to is refused
    /// before anything is written there. What fits is copied.
    @Test func anItemThatDoesNotFitOnTheOtherDiskIsRefusedBeforeAnythingIsWritten() throws {
        // A file that says it is 256 MB long (all of it a hole, so it takes no room here); the scratch
        // disk holds 32 MB.
        let big = fixture.url("big.bin")
        #expect(FileManager.default.createFile(atPath: big.path, contents: nil))
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 256 * 1024 * 1024)
        try handle.close()
        let free = try #require(CopyEngine.freeSpace(on: volume.root))
        print("free on the scratch disk: \(free) bytes")
        #expect(free > 0 && free < 256 * 1024 * 1024)
        #expect(throws: FileChangeError.notEnoughSpace(big)) {
            try CopyEngine.copy(big, to: volume.url("big.bin"))
        }
        let left = try FileManager.default.contentsOfDirectory(atPath: volume.root.path)
        #expect(!left.contains { $0.hasSuffix(".partial") || $0 == "big.bin" })
        let small = try fixture.file("small.txt", "S")
        try CopyEngine.copy(small, to: volume.url("small.txt"))
        #expect(try volume.names() == ["small.txt"])
        // The startup disk says how much room it has too.
        #expect((CopyEngine.freeSpace(on: fixture.root) ?? 0) > 0)
    }
}
