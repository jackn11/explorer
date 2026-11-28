import Foundation
import Testing
@testable import ExplorerCore

/// Filing what was proposed, and keeping the proposals. Everything happens in a scratch folder with a
/// Trash of the test's own.
@MainActor @Suite(.serialized) struct FilingTests {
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
        var failures: [String] = []
    }

    private func makeOperations() -> (FileOperations, Told) {
        let operations = FileOperations(trash: trash.trasher)
        let told = Told()
        operations.onChanged = { told.changes.append(contentsOf: $0) }
        operations.onUndoFailure = { told.failures.append($0) }
        return (operations, told)
    }

    @discardableResult
    private func file(_ path: String, text: String = "words") throws -> URL {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: false, encoding: .utf8)
        return url
    }

    private func names(in relative: String) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent(relative).path)) ?? [])
            .subtracting([".DS_Store"])
    }

    private func exists(_ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(relative).path)
    }

    @Test func itemsAreFiledIntoFoldersOldAndNewAsOneStepThatUndoTakesBack() async throws {
        defer { cleanUp() }
        let (operations, told) = makeOperations()
        let invoice = try file("Downloads/invoice-0412.pdf")
        let photo = try file("Downloads/IMG_2041.jpg")
        let installer = try file("Downloads/Setup.dmg")
        try file("Documents/Bills/invoice-0301.pdf")
        // A name already taken where one goes.
        try file("Pictures/Trip/IMG_2041.jpg", text: "another picture")
        let bills = folder.appendingPathComponent("Documents/Bills", isDirectory: true)
        let trip = folder.appendingPathComponent("Pictures/Trip", isDirectory: true)
        let newFolder = folder.appendingPathComponent("Documents/Taxes/2026", isDirectory: true)
        let result = await operations.file([
            .init(item: invoice, kind: .move(into: bills, name: nil), reason: "a bill like the others", proposal: "p1"),
            .init(item: photo, kind: .move(into: trip, name: nil), reason: "from the trip", proposal: "p2"),
            .init(item: try file("Downloads/receipt.pdf"), kind: .move(into: newFolder, name: nil), reason: "tax receipt", proposal: "p3"),
            .init(item: installer, kind: .trash, reason: "installer, already installed", proposal: "p4"),
        ])
        #expect(result.skipped.isEmpty)
        #expect(result.filed.map(\.proposal) == ["p1", "p2", "p3", "p4"])
        #expect(names(in: "Documents/Bills") == ["invoice-0301.pdf", "invoice-0412.pdf"])
        // Nothing replaced: the second picture got the next free name.
        #expect(names(in: "Pictures/Trip") == ["IMG_2041.jpg", "IMG_2041 2.jpg"])
        #expect(names(in: "Documents/Taxes/2026") == ["receipt.pdf"])
        #expect(result.madeFolders.map(\.lastPathComponent) == ["Taxes", "2026"])
        #expect(names(in: "Downloads").isEmpty)
        #expect(trash.names == ["Setup.dmg"])
        #expect(operations.undoManager.undoActionName == "File 4 Items")

        // Every change is told under one run, with its reason and its proposal; the new folders first.
        #expect(told.changes.map(\.action) == [.newFolder, .newFolder, .move, .move, .move, .trash])
        #expect(Set(told.changes.map(\.run)) == [result.run])
        #expect(told.changes.compactMap(\.proposal) == ["p1", "p2", "p3", "p4"])
        #expect(told.changes.last?.reason == "installer, already installed")

        // Undo: everything back where it was, out of the Trash, the folders it made gone to the Trash.
        operations.undoManager.undo()
        await operations.idle()
        #expect(told.failures.isEmpty)
        #expect(names(in: "Downloads") == ["invoice-0412.pdf", "IMG_2041.jpg", "receipt.pdf", "Setup.dmg"])
        #expect(names(in: "Documents/Bills") == ["invoice-0301.pdf"])
        #expect(names(in: "Pictures/Trip") == ["IMG_2041.jpg"])
        #expect(!exists("Documents/Taxes"))
        #expect(trash.names == ["Taxes"])
        let undone = told.changes.dropFirst(6)
        #expect(undone.allSatisfy { $0.cause == .undo && $0.undoes == result.run })

        // Redo: filed again, the same way.
        operations.undoManager.redo()
        await operations.idle()
        #expect(told.failures.isEmpty)
        #expect(names(in: "Downloads").isEmpty)
        #expect(names(in: "Documents/Taxes/2026") == ["receipt.pdf"])
        #expect(names(in: "Pictures/Trip") == ["IMG_2041.jpg", "IMG_2041 2.jpg"])
        #expect(trash.names == ["Setup.dmg"])
    }

    @Test func anItemThatChangedOrWentIsSkippedAndTheRestFiled() async throws {
        defer { cleanUp() }
        let (operations, _) = makeOperations()
        let notes = try file("Inbox/notes.txt")
        let proposed = try #require(ChangedItem.read(notes)?.identity)
        // Saved over since it was proposed: another file now.
        try FileManager.default.removeItem(at: notes)
        try file("Inbox/notes.txt", text: "rewritten")
        let gone = folder.appendingPathComponent("Inbox/gone.txt")
        let fine = try file("Inbox/fine.txt")
        let target = folder.appendingPathComponent("Notes", isDirectory: true)
        let result = await operations.file([
            .init(item: notes, kind: .move(into: target, name: nil), expected: proposed, proposal: "a"),
            .init(item: gone, kind: .move(into: target, name: nil), proposal: "b"),
            .init(item: fine, kind: .move(into: target, name: nil), proposal: "c"),
        ])
        #expect(result.filed.map(\.proposal) == ["c"])
        #expect(result.skipped.map(\.proposal) == ["a", "b"])
        #expect(result.skipped.first?.sentence.contains("changed since it was proposed") == true)
        #expect(names(in: "Notes") == ["fine.txt"])
        #expect(names(in: "Inbox") == ["notes.txt"])
    }

    @Test func aFolderTheFilingMadeStaysWhenSomethingElseWasPutInIt() async throws {
        defer { cleanUp() }
        let (operations, told) = makeOperations()
        let paper = try file("Downloads/paper.pdf")
        let papers = folder.appendingPathComponent("Papers", isDirectory: true)
        _ = await operations.file([.init(item: paper, kind: .move(into: papers, name: nil))])
        try file("Papers/mine.pdf")
        operations.undoManager.undo()
        await operations.idle()
        #expect(told.failures.isEmpty)
        #expect(names(in: "Downloads") == ["paper.pdf"])
        #expect(names(in: "Papers") == ["mine.pdf"])
        #expect(trash.names.isEmpty)
    }

    // MARK: Proposals

    @Test func proposalsWaitUntilDecidedAndADeclinedOneIsNotProposedAgain() async throws {
        defer { cleanUp() }
        let path = folder.appendingPathComponent("Proposals.jsonl")
        let store = ProposalStore(file: path)
        let report = try file("Downloads/report.pdf")
        let photo = try file("Downloads/photo.jpg")
        let work = folder.appendingPathComponent("Work", isDirectory: true)
        let added = await store.add([
            Proposal(by: "model", item: report, action: .move, to: work, reason: "work report"),
            Proposal(by: "model", item: photo, action: .leave, reason: "can't tell"),
        ])
        #expect(added.count == 2)
        #expect(await store.pending().map(\.reason) == ["work report", "can't tell"])
        #expect(added[0].identity != nil && added[0].isCurrent)

        await store.decide([added[0].id], .declined)
        #expect(await store.pending().map(\.reason) == ["can't tell"])
        // The same proposal again: not added.
        let again = await store.add([Proposal(by: "model", item: report, action: .move, to: work, reason: "still a work report")])
        #expect(again.isEmpty)
        // A newer proposal for an item replaces the waiting one.
        let newer = await store.add([Proposal(by: "agent", item: photo, action: .move, to: folder.appendingPathComponent("Pictures"), reason: "a photo")])
        #expect(await store.pending().map(\.id) == newer.map(\.id))
        #expect(await store.all().first { $0.proposal.id == added[1].id }?.decided?.decision == .outOfDate)

        // Read back by another program, decisions and all.
        let other = ProposalStore(file: path)
        #expect(await other.pending().map(\.reason) == ["a photo"])
        await other.add([Proposal(by: "tool", item: try file("Downloads/new.txt"), action: .leave, reason: "added by a tool")])
        #expect(await store.pending().map(\.reason) == ["a photo", "added by a tool"])

        // A proposal for an item that changed since is no longer current.
        try "changed".write(to: photo, atomically: true, encoding: .utf8)
        #expect(await store.pending().first?.isCurrent == false)
    }
}
