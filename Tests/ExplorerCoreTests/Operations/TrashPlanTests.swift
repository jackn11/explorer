import Foundation
import Testing
@testable import ExplorerCore

/// What is asked before items go to the Trash (`TrashPlan`), and a locked item's way there and back.
/// "The Trash" is a folder of the test's own.
@MainActor @Suite(.serialized) struct TrashPlanTests {
    private let trash: FileOperationsTests.TestTrash

    init() throws {
        trash = try FileOperationsTests.TestTrash()
    }

    /// Everything in the test's Trash is unlocked again, so that the folder can be removed.
    private func unlockTheTrash() {
        for name in trash.names { FileLocks.set(false, on: trash.folder.appendingPathComponent(name)) }
    }

    @Test func itemsAreSortedByWhatHasToHappenFirst() {
        let plain = URL(fileURLWithPath: "/fixtures/disk/plain.txt")
        let locked = URL(fileURLWithPath: "/fixtures/disk/locked.txt")
        let onServer = URL(fileURLWithPath: "/fixtures/server/report.txt")
        let onDVD = URL(fileURLWithPath: "/fixtures/dvd/film.mov")
        let inCloud = URL(fileURLWithPath: "/fixtures/cloud/notes.txt")
        let lockedInCloud = URL(fileURLWithPath: "/fixtures/cloud/locked.txt")
        let probe = TrashPlan.Probe(isLocked: { $0.lastPathComponent == "locked.txt" },
                                    isOnReadOnlyDisk: { $0.path.hasPrefix("/fixtures/dvd/") },
                                    isInCloud: { $0.path.hasPrefix("/fixtures/cloud/") })
        let plan = TrashPlan.make(for: [onDVD, inCloud, locked, onServer, plain, lockedInCloud], probe: probe)
        #expect(plan.plain == [inCloud, onServer, plain])
        #expect(plan.locked == [locked, lockedInCloud])
        #expect(plan.onReadOnlyDisk == [onDVD])
        #expect(plan.inCloud == [inCloud, lockedInCloud])
        // What goes to the Trash keeps the order it was given in.
        #expect(plan.bound == [inCloud, locked, onServer, plain, lockedInCloud])
        // Nothing to ask: everything is plain.
        let easy = TrashPlan.make(for: [plain], probe: probe)
        #expect(easy.plain == [plain] && easy.locked.isEmpty && easy.onReadOnlyDisk.isEmpty && easy.inCloud.isEmpty)
    }

    @Test func aLockIsReadFromTheDiskAndSet() throws {
        let fixture = try ListingFixture()
        let file = try fixture.file("a.txt", "A")
        #expect(!FileLocks.isLocked(file))
        #expect(FileLocks.set(true, on: file))
        #expect(FileLocks.isLocked(file))
        // The same URL again, after the lock changed: the answer is the disk's, not one the URL kept.
        #expect(FileLocks.set(false, on: file))
        #expect(!FileLocks.isLocked(file))
        #expect(!FileLocks.isLocked(fixture.url("missing.txt")))
        #expect(!FileLocks.set(true, on: fixture.url("missing.txt")))
    }

    /// The disk's own answers for a scratch folder on the startup disk: writable, keeps a Trash, not in
    /// iCloud; and a lock is seen.
    @Test func theDisksOwnAnswersForAScratchFile() throws {
        let fixture = try ListingFixture()
        let file = try fixture.file("a.txt", "A")
        let probe = TrashPlan.Probe.system
        #expect(!probe.isOnReadOnlyDisk(file))
        #expect(!probe.isInCloud(file))
        #expect(!probe.isLocked(file))
        FileLocks.set(true, on: file)
        #expect(TrashPlan.make(for: [file]).locked == [file])
    }

    /// Whether a disk keeps a Trash cannot be asked of Foundation beforehand: on a scratch disk image
    /// attached out of sight, where the system's own call does move items to the disk's Trash, Foundation's
    /// question about the Trash folder is answered "not supported". The record of why `TrashPlan` has no such
    /// question; if this ever passes the other way, the design can be simpler.
    @Test func foundationCannotBeAskedBeforehandWhetherADiskKeepsATrash() throws {
        let volume = try ScratchVolume()
        let file = volume.url("a.txt")
        try Data("A".utf8).write(to: file)
        var refusal: (any Error)?
        do {
            _ = try FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: file, create: true)
        } catch {
            refusal = error
        }
        print("Foundation, asked for the scratch disk's Trash: \(refusal.map { "refused (\(($0 as NSError).code))" } ?? "answered")")
        // And yet the system's own call moves the file to that disk's Trash.
        var place: NSURL?
        try FileManager.default.trashItem(at: file, resultingItemURL: &place)
        let inTrash = try #require(place as URL?)
        #expect(inTrash.path.hasPrefix(volume.root.path + "/"))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(TrashPlan.make(for: [volume.url("b.txt")]).onReadOnlyDisk.isEmpty)
    }

    /// An item on a disk that keeps no Trash: the system says so when asked to move it. That is no
    /// failure: the item stays, is named in the result, and the items after it still go.
    @Test func anItemOnADiskWithNoTrashIsNamedAndTheOthersStillGo() async throws {
        let fixture = try ListingFixture()
        let inner = trash.trasher
        let operations = FileOperations(trash: { url in
            if url.lastPathComponent.hasPrefix("server") { throw CocoaError(.featureUnsupported) }
            return try inner(url)
        })
        let a = try fixture.file("a.txt", "A")
        let onServer = try fixture.file("server report.txt", "S")
        let c = try fixture.file("c.txt", "C")
        let result = try await operations.trashReporting([a, onServer, c])
        #expect(result.went == [a, c])
        #expect(result.withoutTrash == [onServer])
        #expect(try fixture.names() == ["server report.txt"])
        // Only such items: nothing went, nothing failed.
        let again = try await operations.trashReporting([onServer])
        #expect(again == FileOperations.TrashResult(went: [], withoutTrash: [onServer]))
        #expect(try await operations.trash([onServer]).isEmpty)
        // All at once (Finder): an item it left behind whose disk keeps no Trash is named the same way,
        // and another that just could not go is the failure.
        let trashFolder = trash.folder
        let atOnce = FileOperations(trash: trash.trasher, userTrash: { urls in
            urls.map { url -> Result<URL, FileChangeError> in
                guard url.lastPathComponent == "d.txt" else { return .failure(.notPermitted(url)) }
                let place = trashFolder.appendingPathComponent(url.lastPathComponent)
                do { try FileManager.default.moveItem(at: url, to: place) } catch { return .failure(.notPermitted(url)) }
                return .success(place)
            }
        })
        atOnce.saysDiskKeepsNoTrash = { $0.lastPathComponent.hasPrefix("server") }
        let d = try fixture.file("d.txt", "D")
        let stays = try fixture.file("stays.txt", "S")
        let mixed = try await atOnce.trashReporting([d, onServer, stays])
        #expect(mixed.went == [d])
        #expect(mixed.withoutTrash == [onServer])
        #expect(try fixture.names() == ["server report.txt", "stays.txt"])
    }

    /// A locked item cannot be moved: without the user's yes it stays, locked. With it, it goes, and is
    /// locked in the Trash as Finder leaves it; Undo brings it back locked, and Redo takes it again.
    @Test func aLockedItemGoesOnlyWithTheUsersYesAndStaysLockedThereAndBack() async throws {
        defer { unlockTheTrash() }
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        var failures: [String] = []
        operations.onUndoFailure = { failures.append($0) }
        let locked = try fixture.file("locked.txt", "L")
        let plain = try fixture.file("plain.txt", "P")
        #expect(FileLocks.set(true, on: locked))
        await #expect(throws: FileChangeError.notPermitted(locked)) { try await operations.trash([locked]) }
        #expect(FileLocks.isLocked(locked))
        #expect(trash.names.isEmpty)

        let went = try await operations.trash([locked, plain], unlocking: [locked])
        #expect(went == [locked, plain])
        #expect(try fixture.names().isEmpty)
        #expect(trash.names == ["locked.txt", "plain.txt"])
        #expect(FileLocks.isLocked(trash.folder.appendingPathComponent("locked.txt")))
        #expect(!FileLocks.isLocked(trash.folder.appendingPathComponent("plain.txt")))

        operations.undoManager.undo()
        await operations.idle()
        #expect(try fixture.names() == ["locked.txt", "plain.txt"])
        #expect(FileLocks.isLocked(locked))
        #expect(!FileLocks.isLocked(plain))
        #expect(trash.names.isEmpty)

        operations.undoManager.redo()
        await operations.idle()
        #expect(try fixture.names().isEmpty)
        #expect(FileLocks.isLocked(trash.folder.appendingPathComponent("locked.txt")))
        #expect(failures.isEmpty)
    }

    /// The same when the items go all at once (the app asks Finder): the lock is off while they go and back
    /// on in the Trash; an item that did not go has its lock back where it is.
    @Test func allAtOnceTheLockIsOffForTheMoveAndBackOnAfterwards() async throws {
        defer { unlockTheTrash() }
        let fixture = try ListingFixture()
        let trashFolder = trash.folder
        let operations = FileOperations(trash: trash.trasher, userTrash: { urls in
            urls.map { url -> Result<URL, FileChangeError> in
                // Whoever moves the items is handed them unlocked.
                guard !FileLocks.isLocked(url), url.lastPathComponent != "stays.txt" else { return .failure(.notPermitted(url)) }
                let place = trashFolder.appendingPathComponent(url.lastPathComponent)
                do { try FileManager.default.moveItem(at: url, to: place) } catch { return .failure(.notPermitted(url)) }
                return .success(place)
            }
        })
        let goes = try fixture.file("goes.txt", "G")
        let stays = try fixture.file("stays.txt", "S")
        FileLocks.set(true, on: goes)
        FileLocks.set(true, on: stays)
        let went = try await operations.trash([goes, stays], unlocking: [goes, stays])
        #expect(went == [goes])
        #expect(FileLocks.isLocked(trashFolder.appendingPathComponent("goes.txt")))
        #expect(try fixture.names() == ["stays.txt"])
        #expect(FileLocks.isLocked(stays))
    }

    /// Put Back of an item that is locked in the Trash (Finder leaves locked items locked there): it goes
    /// back, and is locked where it was.
    @Test func aLockedItemInTheTrashIsPutBackLocked() async throws {
        defer { unlockTheTrash() }
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let original = fixture.url("report.txt")
        let inTrash = trash.folder.appendingPathComponent("report.txt")
        try Data("R".utf8).write(to: inTrash)
        FileLocks.set(true, on: inTrash)
        let back = try await operations.putBack([(inTrash: inTrash, original: original)]) { _ in .stop }
        #expect(back == [original])
        #expect(try fixture.names() == ["report.txt"])
        #expect(FileLocks.isLocked(original))
        #expect(trash.names.isEmpty)
    }
}
