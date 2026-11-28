import Foundation
import os
import Testing
@testable import ExplorerCore

/// A throwaway folder named `explorer-tests-<uuid>` under the temporary directory (never a personal
/// folder), removed when the test lets go of it, whatever the test locked or closed inside it.
final class ListingFixture {
    /// Where the folder really is. The temporary directory is reached through a symbolic link
    /// (`/var` → `/private/var`); this is the path with that resolved, the one the system reports.
    let path: String
    let root: URL
    /// The same folder as the temporary directory spells it, through the link.
    let givenPath: String

    init() throws {
        let given = (NSTemporaryDirectory() as NSString).appendingPathComponent("explorer-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: given, withIntermediateDirectories: true)
        guard let resolved = realpath(given, nil) else { throw CocoaError(.fileNoSuchFile) }
        defer { free(resolved) }
        givenPath = given
        path = String(cString: resolved)
        root = URL(fileURLWithPath: path, isDirectory: true)
    }

    deinit {
        Self.makeRemovable(path)
        try? FileManager.default.removeItem(atPath: path)
    }

    /// Unlocks and opens up everything under `path`, so it can be deleted.
    private static func makeRemovable(_ path: String) {
        lchflags(path, 0)
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return }
        chmod(path, 0o700)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] {
            makeRemovable(path + "/" + name)
        }
    }

    func path(_ name: String) -> String {
        path + "/" + name
    }

    /// The URL the system lists for a child: the bytes of its name kept, "/" at the end of a directory.
    func url(_ name: String, isDirectory: Bool = false) -> URL {
        FilePaths.url(path(name), isDirectory: isDirectory)
    }

    /// Creates (or overwrites in place) a file with the given text.
    @discardableResult
    func file(_ name: String, _ text: String = "") throws -> URL {
        try Data(text.utf8).write(to: URL(fileURLWithPath: path(name)))
        return url(name)
    }

    /// Creates a file with exactly these name bytes, bypassing Foundation (which would rewrite accents).
    func rawFile(named bytes: [UInt8]) throws {
        let full = Array(path.utf8) + [UInt8(ascii: "/")] + bytes + [0]
        let descriptor = full.withUnsafeBufferPointer { buffer in
            buffer.withMemoryRebound(to: CChar.self) { open($0.baseAddress!, O_CREAT | O_WRONLY, 0o644) }
        }
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        close(descriptor)
    }

    /// Creates `count` empty files named `prefix<number>` as fast as the system allows.
    func emptyFiles(_ count: Int, prefix: String = "file ", in folder: String? = nil) throws {
        let base = folder.map { path($0) } ?? path
        for index in 0..<count {
            let descriptor = open(base + "/" + prefix + String(index), O_CREAT | O_WRONLY | O_EXCL, 0o644)
            guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            close(descriptor)
        }
    }

    @discardableResult
    func folder(_ name: String) throws -> URL {
        try FileManager.default.createDirectory(atPath: path(name), withIntermediateDirectories: true)
        return url(name, isDirectory: true)
    }

    /// A folder that is a package: an application bundle with the least an application needs.
    @discardableResult
    func application(_ name: String) throws -> URL {
        try FileManager.default.createDirectory(atPath: path(name) + "/Contents/MacOS", withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "com.example.explorer-tests", "CFBundleName": "Example",
                                   "CFBundleExecutable": "Example", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: path(name) + "/Contents/Info.plist"))
        try Data(repeating: 0, count: 9000).write(to: URL(fileURLWithPath: path(name) + "/Contents/MacOS/Example"))
        return url(name, isDirectory: true)
    }

    func symbolicLink(_ name: String, to destination: String) throws {
        try FileManager.default.createSymbolicLink(atPath: path(name), withDestinationPath: destination)
    }

    func append(_ text: String, to name: String) throws {
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path(name)))
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    func setTags(_ tags: [String], on name: String) throws {
        var url = URL(fileURLWithPath: path(name))
        var values = URLResourceValues()
        values.tagNames = tags
        try url.setResourceValues(values)
    }

    func setLocked(_ locked: Bool, _ name: String) throws {
        var url = URL(fileURLWithPath: path(name))
        var values = URLResourceValues()
        values.isUserImmutable = locked
        try url.setResourceValues(values)
    }

    func remove(_ name: String) throws {
        try FileManager.default.removeItem(atPath: path(name))
    }

    func rename(_ name: String, to new: String) throws {
        guard Darwin.rename(path(name), path(new)) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    /// The names in the folder now, straight from the system.
    func names(in folder: String? = nil) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: folder.map { path($0) } ?? path))
    }
}

/// Waits until `condition` holds, looking every few milliseconds. False when `timeout` seconds pass first.
/// Other test runs may share the machine, so the limits are generous; a test never
/// asserts that something happened quickly.
@MainActor func waitUntil(timeout: Double = 10, _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(timeout)
    while !condition() {
        if ContinuousClock.now >= deadline { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}

/// Lets `seconds` pass (to show that something does *not* happen).
func wait(seconds: Double) async {
    try? await Task.sleep(for: .seconds(seconds))
}

/// A list that threads append to and a test reads: for callbacks that arrive off the main actor.
final class Collected<Element: Sendable>: Sendable {
    private let storage = OSAllocatedUnfairLock(initialState: [Element]())

    func append(_ element: Element) {
        storage.withLock { $0.append(element) }
    }

    var all: [Element] {
        storage.withLock { $0 }
    }

    var count: Int {
        storage.withLock { $0.count }
    }

    /// Waits until `condition` holds for what has been collected. False when `timeout` seconds pass first.
    func wait(timeout: Double = 10, until condition: @Sendable ([Element]) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while !condition(all) {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }
}

func milliseconds(since start: ContinuousClock.Instant) -> Double {
    let elapsed = ContinuousClock.now - start
    return Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
}
