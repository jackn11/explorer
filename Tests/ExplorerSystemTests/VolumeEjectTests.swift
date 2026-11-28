import Foundation
import Testing
@testable import ExplorerSystem

/// A throwaway disk image for the eject tests: created inside a scratch folder under the temporary
/// directory and attached there out of sight (`-nobrowse -noautoopen`), so it never shows in Finder, on the
/// desktop or in any sidebar. Nothing outside the scratch folder is touched, and nothing but this image is
/// ever unmounted.
struct TestDiskImage: Sendable {
    /// The scratch folder (`explorer-tests-<uuid>`) holding the image file and its mount point.
    let folder: URL
    /// Where the image's volume is mounted, inside `folder`.
    let mountPoint: URL

    enum Failure: Error {
        case tool(String, status: Int32)
    }

    /// Runs a system tool and returns what it printed. Blocks: call it off the main thread.
    private static func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure.tool((tool as NSString).lastPathComponent, status: process.terminationStatus)
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Creates a small APFS image and attaches it hidden.
    static func attach() async throws -> TestDiskImage {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<TestDiskImage, any Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let folder: URL
                do {
                    folder = try TestFolder().url
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                let result = TestDiskImage(folder: folder, mountPoint: folder.appendingPathComponent("volume", isDirectory: true))
                do {
                    try FileManager.default.createDirectory(at: result.mountPoint, withIntermediateDirectories: true)
                    let image = folder.appendingPathComponent("image").path
                    _ = try run("/usr/bin/hdiutil", ["create", "-quiet", "-size", "16m", "-fs", "APFS", "-volname", "ExplorerTest",
                                                     "-type", "SPARSE", image])
                    _ = try run("/usr/bin/hdiutil", ["attach", image + ".sparseimage", "-quiet", "-nobrowse", "-noautoopen",
                                                     "-mountpoint", result.mountPoint.path])
                    // Keeps Spotlight off the volume, so no indexer holds it open when it is ejected.
                    FileManager.default.createFile(atPath: result.mountPoint.appendingPathComponent(".metadata_never_index").path, contents: Data())
                    continuation.resume(returning: result)
                } catch {
                    // Leave nothing behind when the image could not be made.
                    result.cleanUp()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Whether the system still has the image attached.
    func isAttached() async -> Bool {
        let name = folder.lastPathComponent
        return await offMain { ((try? TestDiskImage.run("/usr/bin/hdiutil", ["info"])) ?? name).contains(name) }
    }

    /// Detaches the image if it is still attached (by force: a test may have left a file open) and removes
    /// the scratch folder. Blocks for a moment; meant for `defer` at the end of a test.
    func cleanUp() {
        _ = try? TestDiskImage.run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-quiet", "-force"])
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Eject, on a real volume: a throwaway disk image attached out of sight. Every unmount passes
/// `.withoutUI`, so macOS can show no "disk in use" dialog whatever happens.
@MainActor
@Suite(.serialized) struct VolumeEjectTests {
    /// The image's volume as the monitor would describe it, checked to be the test's own.
    private func ownVolume(of image: TestDiskImage) async throws -> Volume {
        let mountPoint = image.mountPoint
        let volume = try #require(await offMain { Volume(mountedAt: mountPoint) })
        // Nothing but the test's own image may ever be handed to eject.
        let scratch = Volume.normalized(image.folder).path
        try #require(volume.url.path.hasPrefix(scratch + "/"))
        try #require(image.folder.lastPathComponent.hasPrefix("explorer-tests-"))
        try #require(!volume.isRootFileSystem)
        return volume
    }

    @Test func aHiddenImageIsNotListedButCanBeEjected() async throws {
        let monitor = VolumeMonitor()
        monitor.start()
        defer { monitor.stop() }
        await monitor.refresh()
        let listingsBefore = monitor.refreshCount

        let image = try await TestDiskImage.attach()
        defer { image.cleanUp() }
        // The workspace announces the mount of a hidden volume too: the monitor lists again...
        #expect(await waitUntil { monitor.refreshCount > listingsBefore })
        // ...and still does not show it, though it is mounted.
        let listed = await monitor.refresh()
        let scratch = Volume.normalized(image.folder).path
        #expect(!listed.contains { $0.url.path.hasPrefix(scratch) })
        let everything = await offMain { Volume.mounted(includingHidden: true) }
        #expect(everything.contains { $0.url.path.hasPrefix(scratch + "/") })

        let volume = try await ownVolume(of: image)
        #expect(volume.name == "ExplorerTest")
        #expect(!volume.isBrowsable)
        #expect(volume.canBeEjected)
        #expect(volume.kind == .ejectable)
        #expect((volume.totalCapacity ?? 0) > 0)
        #expect(volume.availableCapacity != nil)

        let marker = image.mountPoint.appendingPathComponent(".metadata_never_index").path
        #expect(FileManager.default.fileExists(atPath: marker))
        let started = ContinuousClock.now
        try await monitor.eject(volume, options: [.allPartitionsAndEjectDisk, .withoutUI])
        print("eject of the test disk image took \(ContinuousClock.now - started)")
        // The volume is gone, and with it the whole disk image.
        #expect(!FileManager.default.fileExists(atPath: marker))
        let after = await offMain { Volume.mounted(includingHidden: true) }
        #expect(!after.contains { $0.url.path.hasPrefix(scratch + "/") })
        #expect(await image.isAttached() == false)
        let gone = await offMain { Volume(mountedAt: image.mountPoint) }
        #expect(gone == nil)
    }

    @Test func aVolumeInUseIsNotEjectedAndTheHolderIsNamed() async throws {
        let monitor = VolumeMonitor()
        let image = try await TestDiskImage.attach()
        defer { image.cleanUp() }
        let volume = try await ownVolume(of: image)

        let held = image.mountPoint.appendingPathComponent("held.txt")
        try Data("in use".utf8).write(to: held)
        let handle = try FileHandle(forReadingFrom: held)
        defer { try? handle.close() }

        let started = ContinuousClock.now
        do {
            try await monitor.eject(volume, options: [.allPartitionsAndEjectDisk, .withoutUI])
            Issue.record("the volume was ejected although a file on it was open")
        } catch {
            #expect(error.isBusy)
            #expect(error.volumeURL == volume.url)
            #expect(error.volumeName == "ExplorerTest")
            // This test process holds the file, and macOS says so.
            #expect(error.dissentingProcessID == ProcessInfo.processInfo.processIdentifier)
            #expect(error.dissentingProcessName == VolumeMonitor.nameOfProcess(ProcessInfo.processInfo.processIdentifier))
            #expect(error.dissentingProcessName?.isEmpty == false)
            #expect(!error.systemDescription.isEmpty)
        }
        // With `.withoutUI` there is no dialog to wait for: the refusal comes back at once. (Without it,
        // the header says, "any needed UI will delay completion of the completion handler".)
        let refusedAfter = ContinuousClock.now - started
        #expect(refusedAfter < .seconds(10))
        print("eject of a volume in use was refused after \(refusedAfter)")
        // Still mounted, the file still there.
        #expect(FileManager.default.fileExists(atPath: held.path))
        #expect(await image.isAttached())

        // Unmounting only this volume (no option to eject the disk) is refused the same way.
        do {
            try await monitor.eject(volume, options: [.withoutUI])
            Issue.record("the volume was unmounted although a file on it was open")
        } catch {
            #expect(error.isBusy)
            #expect(error.dissentingProcessID == ProcessInfo.processInfo.processIdentifier)
        }

        // Once the file is closed the same eject goes through.
        try handle.close()
        try await monitor.eject(volume, options: [.allPartitionsAndEjectDisk, .withoutUI])
        #expect(!FileManager.default.fileExists(atPath: held.path))
        #expect(await image.isAttached() == false)
    }
}
