import Foundation
import Testing
@testable import ExplorerCore

/// The record of changes: what `FileOperations` reports for each change, undo and redo; the file it is
/// kept in (appended whole, read back, torn lines, two writers at once); and finding an item again after
/// it was renamed, moved, sent to the Trash, saved over or deleted. Everything happens in scratch folders
/// with a Trash of the test's own.
@MainActor @Suite(.serialized) struct ChangeRecordTests {
    private let trash: FileOperationsTests.TestTrash
    private let folder: URL

    init() throws {
        trash = try FileOperationsTests.TestTrash()
        folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: folder)
    }

    @MainActor final class Told {
        var changes: [FileChange] = []
    }

    /// What tells an item from another is read by itself, and is exactly what a reading of the whole item gives:
    /// its identity and when it was made. For a file, a folder, a link (the link itself) and where nothing is.
    /// (The whole item was read for it, its kind and its tags among the rest, at about ten times the cost: for
    /// every item of the history at every reading of the Filing page, and for every item filed.)
    @Test func whatTellsAnItemFromAnotherIsReadByItselfAndIsTheSame() throws {
        defer { cleanUp() }
        let file = folder.appendingPathComponent("notes.txt")
        try Data("x".utf8).write(to: file)
        let inner = folder.appendingPathComponent("Inner", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        let link = folder.appendingPathComponent("link to notes")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        for url in [file, inner, link] {
            let whole = try FileItemReader.read(url)
            let lean = try #require(ChangedItem.read(url), "\(url.lastPathComponent)")
            #expect(lean.identity != nil && lean.identity == whole.identity && lean.created == whole.created, "\(url.lastPathComponent)")
        }
        // The link is not the file it points to.
        #expect(ChangedItem.read(link)?.identity != ChangedItem.read(file)?.identity)
        #expect(ChangedItem.read(folder.appendingPathComponent("nothing here")) == nil)
    }

    private func makeOperations() -> (FileOperations, Told) {
        let operations = FileOperations(trash: trash.trasher)
        let told = Told()
        operations.onChanged = { told.changes.append(contentsOf: $0) }
        return (operations, told)
    }

    private func file(_ name: String, in parent: URL? = nil, text: String = "words") throws -> URL {
        let url = (parent ?? folder).appendingPathComponent(name)
        try text.write(to: url, atomically: false, encoding: .utf8)
        return url
    }

    private func subfolder(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func key(_ url: URL?) -> String? { url.map { Location.key($0) } }

    // MARK: What is reported

    @Test func eachChangeAndItsUndoAndRedoAreReportedWithTheirRuns() async throws {
        defer { cleanUp() }
        let (operations, told) = makeOperations()
        let note = try file("note.txt")
        let renamed = try await operations.rename(note, to: "plan.txt")
        #expect(told.changes.count == 1)
        let rename = try #require(told.changes.first)
        #expect(rename.action == .rename && key(rename.from) == key(note) && key(rename.to) == key(renamed))
        #expect(rename.cause == nil && rename.undoes == nil && !rename.run.isEmpty)
        #expect(rename.item?.identity != nil)

        // Moved into another folder: one change for each item, one run for the command.
        let archive = try subfolder("Archive")
        let other = try file("other.txt")
        _ = try await operations.move([renamed, other], into: archive) { _ in .keepBoth }
        let moves = Array(told.changes.dropFirst())
        #expect(moves.map(\.action) == [.move, .move])
        #expect(Set(moves.map(\.run)).count == 1 && moves[0].run != rename.run)
        #expect(Set(moves.compactMap { key($0.to) }) == [key(archive.appendingPathComponent("plan.txt")), key(archive.appendingPathComponent("other.txt"))])

        // Undo: the two go back, told as an undo of that run, in a run of their own.
        operations.undoManager.undo()
        await operations.idle()
        let undone = Array(told.changes.dropFirst(3))
        #expect(undone.count == 2 && undone.allSatisfy { $0.cause == .undo && $0.undoes == moves[0].run && $0.action == .move })
        #expect(Set(undone.map(\.run)).count == 1 && undone[0].run != moves[0].run)
        #expect(Set(undone.compactMap { key($0.to) }) == [key(folder.appendingPathComponent("plan.txt")), key(other)])

        // Redo: forward again, told as a redo.
        operations.undoManager.redo()
        await operations.idle()
        let redone = Array(told.changes.dropFirst(5))
        #expect(redone.count == 2 && redone.allSatisfy { $0.cause == .redo && $0.undoes == moves[0].run })
    }

    @Test func newFoldersTheTrashAndPutBackAreReported() async throws {
        defer { cleanUp() }
        let (operations, told) = makeOperations()
        let made = try await operations.makeFolder(in: folder)
        #expect(told.changes.map(\.action) == [.newFolder])
        #expect(told.changes.first?.from == nil && key(told.changes.first?.to) == key(made))

        let loose = try file("loose.txt")
        let holder = try await operations.makeFolder(in: folder, holding: [loose])
        #expect(told.changes.dropFirst().map(\.action) == [.newFolder, .move])
        #expect(key(told.changes[2].to) == key(holder.appendingPathComponent("loose.txt")))

        let old = try file("old.txt")
        _ = try await operations.trash([old])
        let trashed = try #require(told.changes.last)
        #expect(trashed.action == .trash && key(trashed.from) == key(old) && trashed.cause == nil)
        #expect(trashed.to.deletingLastPathComponent().standardizedFileURL.path == trash.folder.standardizedFileURL.path)

        // Undo takes it out of the Trash, redo sends it back: each told as such.
        operations.undoManager.undo()
        await operations.idle()
        #expect(told.changes.last?.action == .putBack && told.changes.last?.cause == .undo && told.changes.last?.undoes == trashed.run)
        operations.undoManager.redo()
        await operations.idle()
        let again = try #require(told.changes.last)
        #expect(again.action == .trash && again.cause == .redo)

        // Put Back (from the Trash view): reported, not undoable, as in Finder.
        _ = try await operations.putBack([(inTrash: again.to, original: old)]) { _ in .keepBoth }
        let back = try #require(told.changes.last)
        #expect(back.action == .putBack && back.cause == nil && key(back.from) == key(again.to) && key(back.to) == key(old))
    }

    // MARK: The file

    private func record(_ number: Int, run: String = "r") -> FileChange {
        FileChange(action: .move, from: URL(fileURLWithPath: "/from/\(number).txt"), to: URL(fileURLWithPath: "/to/\(number).txt"),
                   run: run, reason: "number \(number)")
    }

    @Test func theRecordIsReadBackAsItWasWritten() async throws {
        defer { cleanUp() }
        let path = folder.appendingPathComponent("Changes.jsonl")
        let log = ChangeLog(file: path)
        let written = await log.append([record(1), record(2)], by: "explorer")
        let again = ChangeLog(file: path)
        let read = await again.all()
        #expect(read.map(\.id) == written.map(\.id))
        #expect(read.map(\.reason) == ["number 1", "number 2"])
        #expect(read.allSatisfy { $0.by == "explorer" && $0.action == .move })
        #expect(abs(read[0].time.timeIntervalSince(written[0].time)) < 0.01)
        // One JSON object on each line.
        let text = try String(contentsOf: path, encoding: .utf8)
        #expect(text.split(separator: "\n").count == 2 && text.hasSuffix("\n"))
        // What another writer added is taken up.
        await again.append([record(3)], by: "a tool")
        #expect(await log.all().map(\.reason) == ["number 1", "number 2", "number 3"])
    }

    @Test func aTornLineIsSkippedAndTheNextOneStartsAfreshLine() async throws {
        defer { cleanUp() }
        let path = folder.appendingPathComponent("Changes.jsonl")
        let log = ChangeLog(file: path)
        await log.append([record(1)], by: "explorer")
        // A crash in the middle of a line.
        let handle = try FileHandle(forWritingTo: path)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"id":"half","time":"#.utf8))
        try handle.close()
        await ChangeLog(file: path).append([record(2)], by: "explorer")
        let read = await ChangeLog(file: path).all()
        #expect(read.map(\.reason) == ["number 1", "number 2"])
    }

    @Test func twoWritersAtOnceNeverMixTheirLines() async throws {
        defer { cleanUp() }
        let path = folder.appendingPathComponent("Changes.jsonl")
        let first = ChangeLog(file: path), second = ChangeLog(file: path)
        await withTaskGroup(of: Void.self) { group in
            for writer in [first, second] {
                group.addTask {
                    for number in 0..<500 { await writer.append([FileChange(action: .move, from: nil, to: URL(fileURLWithPath: "/x/\(number)"), run: "r")], by: "w") }
                }
            }
        }
        let text = try String(contentsOf: path, encoding: .utf8)
        let lines = text.split(separator: "\n")
        #expect(lines.count == 1_000)
        let read = await ChangeLog(file: path).all()
        #expect(read.count == 1_000 && Set(read.map(\.id)).count == 1_000)
    }

    @Test func aLargeRecordIsWrittenAndReadQuickly() async throws {
        defer { cleanUp() }
        let path = folder.appendingPathComponent("Changes.jsonl")
        let log = ChangeLog(file: path)
        let changes = (0..<20_000).map { record($0) }
        let started = Date()
        await log.append(changes, by: "explorer")
        let wrote = Date().timeIntervalSince(started)
        let reading = Date()
        let read = await ChangeLog(file: path).all()
        let readTime = Date().timeIntervalSince(reading)
        let oneStart = Date()
        await log.append([record(20_001)], by: "explorer")
        let one = Date().timeIntervalSince(oneStart)
        print("change record: 20,000 lines written in \(Int(wrote * 1000)) ms, read in \(Int(readTime * 1000)) ms; one more appended in \(String(format: "%.2f", one * 1000)) ms")
        #expect(read.count == 20_000)
        #expect(readTime < 2)
    }

    // MARK: Finding an item again

    @Test func anItemIsFoundAgainAfterARenameAMoveTheTrashASaveOverAndADelete() async throws {
        defer { cleanUp() }
        let original = try file("report.txt")
        let identity = try #require(ChangedItem.read(original)?.identity)
        #expect(ItemFinder.whereabouts(path: original, identity: identity) == .there)

        // Renamed, then moved: found by its file number.
        let renamed = folder.appendingPathComponent("report final.txt")
        try FileManager.default.moveItem(at: original, to: renamed)
        let elsewhere = try subfolder("Elsewhere").appendingPathComponent("report final.txt")
        try FileManager.default.moveItem(at: renamed, to: elsewhere)
        guard case .movedTo(let found) = ItemFinder.whereabouts(path: original, identity: identity) else {
            Issue.record("expected it to be found elsewhere, got \(ItemFinder.whereabouts(path: original, identity: identity))")
            return
        }
        #expect(FileChanges.isSameItem(found, elsewhere))

        // In the Trash.
        let inTrash = trash.folder.appendingPathComponent("report final.txt")
        try FileManager.default.moveItem(at: elsewhere, to: inTrash)
        let trashFolders = [trash.folder.resolvingSymlinksInPath()]
        guard case .inTrash = ItemFinder.whereabouts(path: original, identity: identity, trashFolders: trashFolders) else {
            Issue.record("expected the Trash, got \(ItemFinder.whereabouts(path: original, identity: identity, trashFolders: trashFolders))")
            return
        }

        // Saved over the safe way at the recorded place (another file number there), the old one gone.
        try FileManager.default.removeItem(at: inTrash)
        _ = try file("report.txt", text: "saved again")
        #expect(ItemFinder.whereabouts(path: original, identity: identity) == .changedSince)

        // Nothing there and nowhere else.
        try FileManager.default.removeItem(at: original)
        #expect(ItemFinder.whereabouts(path: original, identity: identity) == .gone)

        // A disk that is not connected.
        #expect(ItemFinder.whereabouts(path: original, identity: FileIdentity(volume: "00000000-0000-0000-0000-000000000000", file: 1)) == .diskNotConnected)
    }
}
