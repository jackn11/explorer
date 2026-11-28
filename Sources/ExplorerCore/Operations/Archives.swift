import Foundation

/// Compress, as Finder's File > Compress: a zip archive of the items, next to them.
///
/// The archive is written by `/usr/bin/ditto`, the system's own tool, whose manual says that
/// `ditto -c -k --sequesterRsrc --keepParent` makes "a PKZip archive similarly to the Finder's Compress
/// functionality" (the resource forks and extended attributes, such as tags, go into the archive the way
/// Finder puts them there, and Archive Utility gives them back when it is opened).
///
/// As every change Explorer makes: the archive is built under a hidden name next to where it goes and
/// takes its name only when it is complete, never over another item. One that fails or is stopped leaves
/// nothing behind. The calls block while they work: use them away from the main thread.
public enum Archives {
    /// Finder's name for the archive of `items`: one item's own name with ".zip" after it ("Report.pdf.zip",
    /// "Photos.zip"), "Archive.zip" for several; " 2", " 3"… before ".zip" when the name is taken
    /// ("Report.pdf 2.zip", "Archive 2.zip"). **Our reading** for the numbered names, to be compared with an
    /// archive Finder makes twice.
    public static func archiveName(for items: [URL], isTaken: (String) -> Bool) -> String {
        let first = items.count == 1 ? items[0].lastPathComponent + ".zip" : "Archive.zip"
        return FileNames.firstFree(first, hasExtension: true, isTaken: isTaken)
    }

    /// Makes the archive of `items` (all in one folder) in that folder and returns it. With several items
    /// the archive holds each of them at its top, as Finder's "Archive.zip" does: they are cloned into a
    /// hidden folder next to them first (on a volume that clones, that takes no time and no space), and
    /// that folder's contents are archived.
    public static func compress(_ items: [URL], control: CopyControl = CopyControl()) throws(FileChangeError) -> URL {
        guard let first = items.first else { throw .other("there is nothing to compress") }
        let folder = first.deletingLastPathComponent()
        for item in items where !FileChanges.exists(item) { throw .notFound(item) }
        control.update { $0.filesTotal = items.count }

        let partial = folder.appendingPathComponent(".explorer-\(UUID().uuidString).partial", isDirectory: false)
        var gathered: URL?
        defer {
            try? FileManager.default.removeItem(at: partial)
            if let gathered { try? FileManager.default.removeItem(at: gathered) }
        }
        let arguments: [String]
        if items.count == 1 {
            // A folder (or a package) goes in under its own name ("--keepParent"); a file is archived as it
            // is: given a file, "--keepParent" puts the folder it is in into the archive as well (found by
            // this file's tests, 2026-11-26).
            var isFolder: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: first.path, isDirectory: &isFolder)
            arguments = isFolder.boolValue ? ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, partial.path]
                                           : ["-c", "-k", "--sequesterRsrc", first.path, partial.path]
        } else {
            let holder = folder.appendingPathComponent(".explorer-\(UUID().uuidString).items", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: holder, withIntermediateDirectories: false)
            } catch {
                throw .notPermitted(folder)
            }
            gathered = holder
            for item in items {
                if control.isCancelled { throw .other(CopyEngine.cancelledDescription) }
                try CopyEngine.copy(item, to: holder.appendingPathComponent(item.lastPathComponent, isDirectory: item.hasDirectoryPath),
                                    control: CopyControl())
            }
            // (Without --keepParent: the folder's contents, not the folder, are what the archive holds.)
            arguments = ["-c", "-k", "--sequesterRsrc", holder.path, partial.path]
        }
        try run(ditto: arguments, control: control)
        control.update { $0.filesDone = items.count }
        let name = archiveName(for: items) { FileChanges.exists(folder.appendingPathComponent($0)) }
        let archive = folder.appendingPathComponent(name, isDirectory: false)
        try CopyEngine.publish(partial, as: archive)
        return archive
    }

    /// The archive tool, run to its end; stopped when `control` is.
    static func run(ditto arguments: [String], control: CopyControl) throws(FileChangeError) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        // What the tool says goes to a file, not a pipe: a pipe holds only so much, nobody reads it while the
        // tool runs, and a tool with much to say (a line for every file it may not read) would wait on it
        // for ever, with every file change after this one waiting behind it.
        let said = FileManager.default.temporaryDirectory.appendingPathComponent("explorer-ditto-\(UUID().uuidString).log", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: said) }
        guard FileManager.default.createFile(atPath: said.path, contents: nil), let errors = try? FileHandle(forWritingTo: said) else {
            throw .other("the archive tool could not be started")
        }
        defer { try? errors.close() }
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw .other("the archive tool could not be started")
        }
        while process.isRunning {
            if control.isCancelled {
                process.terminate()
                process.waitUntilExit()
                throw .other(CopyEngine.cancelledDescription)
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let words = String(decoding: (try? Data(contentsOf: said)) ?? Data(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // ("ditto: <path>: No space left on device", "Permission denied", …: the reason without the paths.)
            let reason = words.split(separator: "\n").last.map { line in
                String(line.split(separator: ":").last ?? Substring(line)).trimmingCharacters(in: .whitespaces)
            } ?? ""
            throw .other(reason.isEmpty ? "the archive could not be made" : reason.prefix(1).lowercased() + reason.dropFirst())
        }
    }
}
