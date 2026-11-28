import Foundation
import Testing
@testable import ExplorerSystem

/// Which volumes share a physical disk: the rule on made-up disks, and the real lookup on a throwaway disk
/// image that is attached out of sight inside a scratch folder (never shown in Finder or any sidebar) and
/// detached again here. Nothing else is ever unmounted.
@Suite struct DiskGroupingTests {
    private func volume(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true) }

    @Test func volumesOfOneDiskAreGroupedInTheOrderGiven() {
        let disks = ["/": "disk0", "/Volumes/A": "disk4", "/Volumes/B": "disk4", "/Volumes/C": "disk6"]
        let lookup = { (url: URL) in disks[url.standardizedFileURL.path] }
        let all = ["/", "/Volumes/A", "/Volumes/B", "/Volumes/C"].map(volume)
        #expect(DiskGrouping.volumesSharingDisk(with: volume("/Volumes/B"), among: all, diskOf: lookup).map(\.path) == ["/Volumes/A", "/Volumes/B"])
        #expect(DiskGrouping.volumesSharingDisk(with: volume("/Volumes/C"), among: all, diskOf: lookup).map(\.path) == ["/Volumes/C"])
        // A volume that is not among the candidates still comes back.
        #expect(DiskGrouping.volumesSharingDisk(with: volume("/Volumes/A"), among: [volume("/Volumes/B")], diskOf: lookup).map(\.path)
            == ["/Volumes/A", "/Volumes/B"])
        // A volume whose disk cannot be told (a server's) is alone, whatever else is mounted.
        #expect(DiskGrouping.volumesSharingDisk(with: volume("/Volumes/Share"), among: all + [volume("/Volumes/Share")], diskOf: lookup).map(\.path)
            == ["/Volumes/Share"])
    }

    /// Runs a system tool and returns what it printed.
    private nonisolated static func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        // Not mixed into the output: hdiutil warns there about option spellings.
        process.standardError = Pipe()
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "\((tool as NSString).lastPathComponent) ended with \(process.terminationStatus)"])
        }
        return String(decoding: data, as: UTF8.self)
    }

    private nonisolated static func offMain<Result: Sendable>(_ work: @escaping @Sendable () throws -> Result) async throws -> Result {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Swift.Result { try work() })
            }
        }
    }

    @Test func theVolumeOfAThrowawayDiskImageIsAloneOnItsDisk() async throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        let mountPoint = folder.appendingPathComponent("volume", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        defer {
            // Detached by force (nothing of ours holds it, but nothing may be left attached either), then
            // the scratch folder goes.
            _ = try? Self.run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-quiet", "-force"])
            try? FileManager.default.removeItem(at: folder)
        }
        let image = folder.appendingPathComponent("image").path
        let device = try await Self.offMain { () -> String in
            _ = try Self.run("/usr/bin/hdiutil", ["create", "-quiet", "-size", "16m", "-fs", "APFS", "-volname", "ExplorerTest",
                                                  "-type", "SPARSE", image])
            // Out of sight: not in Finder, not on the desktop, not in any sidebar.
            let attached = try Self.run("/usr/bin/hdiutil", ["attach", image + ".sparseimage", "-nobrowse", "-noautoopen",
                                                             "-mountpoint", mountPoint.path])
            // The first device line names the image's own device: "/dev/disk9  GUID_partition_scheme".
            let line = attached.split(separator: "\n").first { $0.hasPrefix("/dev/disk") }
            return line.flatMap { $0.split(whereSeparator: { $0 == " " || $0 == "\t" }).first }.map(String.init) ?? ""
        }
        FileManager.default.createFile(atPath: mountPoint.appendingPathComponent(".metadata_never_index").path, contents: Data())
        #expect(device.hasPrefix("/dev/disk"))
        let diskName = String(device.dropFirst("/dev/".count))

        // Every mounted volume, hidden ones too, so the image's volume is among the candidates.
        let grouping = DiskGrouping()
        let mounted = try await Self.offMain { Volume.mounted(includingHidden: true).map(\.url) }
        let imagePath = mountPoint.standardizedFileURL.path
        #expect(mounted.contains { $0.standardizedFileURL.path == imagePath })
        #expect(mounted.count >= 2)

        let sharing = await grouping.volumesSharingDisk(with: mountPoint, among: mounted)
        #expect(sharing.map { $0.standardizedFileURL.path } == [imagePath])
        // And the startup volume does not count the image's volume among its disk's.
        let withStartup = await grouping.volumesSharingDisk(with: URL(fileURLWithPath: "/", isDirectory: true), among: mounted)
        #expect(!withStartup.contains { $0.standardizedFileURL.path == imagePath })
        #expect(withStartup.contains { $0.path == "/" })

        // The physical disk is the image's own device, which is not what DiskArbitration calls the volume's
        // whole disk: an APFS volume's whole disk is its container's synthesized disk.
        let (physical, arbitration, startup) = try await Self.offMain {
            (DiskGrouping.physicalDisk(ofVolumeAt: mountPoint), DiskGrouping.arbitrationWholeDisk(ofVolumeAt: mountPoint),
             DiskGrouping.physicalDisk(ofVolumeAt: URL(fileURLWithPath: "/", isDirectory: true)))
        }
        #expect(physical == diskName)
        #expect(arbitration != nil)
        #expect(arbitration != physical)
        #expect(startup != nil)
        #expect(startup != physical)
        print("DiskGrouping: the image's volume is on its own device; DiskArbitration's whole disk for it is a different (synthesized) disk: \(arbitration != physical)")
        // A folder that is not a mount point has no disk of its own.
        let inside = try await Self.offMain { DiskGrouping.physicalDisk(ofVolumeAt: folder) }
        #expect(inside == nil)
    }
}
