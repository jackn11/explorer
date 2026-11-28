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

    @Test func aFolderBecomesThePlaceItShouldHaveWhenNothingIsThere() async throws {
        defer { cleanUp() }
        let (operations, told) = makeOperations()
        try file("Downloads/Garnet signage/Briefs/brief 1.pdf")
        try file("Downloads/Garnet signage/final.png")
        let loose = folder.appendingPathComponent("Downloads/Garnet signage", isDirectory: true)
        let place = folder.appendingPathComponent("Clients/Garnet/Projects/signage", isDirectory: true)
        let result = await operations.file([.init(item: loose, kind: .join(folder: place), reason: "a new project", proposal: "p1")])
        // One move of the folder, under the name the place ends in, into folders made for it.
        #expect(result.skipped.isEmpty && result.filed.map(\.proposal) == ["p1"])
        #expect(names(in: "Clients/Garnet/Projects/signage") == ["Briefs", "final.png"] && !exists("Downloads/Garnet signage"))
        #expect(result.madeFolders.map(\.lastPathComponent) == ["Clients", "Garnet", "Projects"])
        #expect(told.changes.map(\.action) == [.newFolder, .newFolder, .newFolder, .move] && trash.names.isEmpty)
        #expect(operations.undoManager.undoActionName == "File “Garnet signage”")
        operations.undoManager.undo()
        await operations.idle()
        #expect(told.failures.isEmpty)
        #expect(names(in: "Downloads/Garnet signage") == ["Briefs", "final.png"] && !exists("Clients"))
        operations.undoManager.redo()
        await operations.idle()
        #expect(told.failures.isEmpty && names(in: "Clients/Garnet/Projects/signage") == ["Briefs", "final.png"])
    }

    @Test func aFolderJoinsTheFolderThatIsThereAndUndoBringsItBackWhole() async throws {
        defer { cleanUp() }
        let (operations, told) = makeOperations()
        try file("Documents/School/2025/letter March.pdf", text: "kept")
        try file("Documents/School/2025/Reports/report.pdf", text: "kept report")
        try file("Downloads/School 2025 download/letter March.pdf", text: "another")
        try file("Downloads/School 2025 download/letter May.pdf")
        try file("Downloads/School 2025 download/Reports/report.pdf", text: "a newer report")
        try file("Downloads/School 2025 download/Reports/report 9.pdf")
        try file("Downloads/School 2025 download/Photos/class.jpg")
        try file("Downloads/School 2025 download/.DS_Store")
        let download = folder.appendingPathComponent("Downloads/School 2025 download", isDirectory: true)
        let school = folder.appendingPathComponent("Documents/School/2025", isDirectory: true)
        let result = await operations.file([.init(item: download, kind: .join(folder: school), reason: "school letters", proposal: "p1")])
        #expect(result.skipped.isEmpty)
        // Everything in it joined the folder: a folder into the folder of its name, a folder that is new as it
        // is, and nothing replaced.
        #expect(names(in: "Documents/School/2025") == ["letter March.pdf", "letter March 2.pdf", "letter May.pdf", "Reports", "Photos"])
        #expect(names(in: "Documents/School/2025/Reports") == ["report.pdf", "report 2.pdf", "report 9.pdf"])
        #expect(try String(contentsOf: school.appendingPathComponent("letter March.pdf"), encoding: .utf8) == "kept")
        #expect(names(in: "Documents/School/2025/Photos") == ["class.jpg"])
        // The folder, emptied, went to the Trash; it counts as one item filed.
        #expect(!exists("Downloads/School 2025 download") && trash.names == ["School 2025 download"])
        #expect(Set(result.filed.map(\.proposal)) == ["p1"] && operations.undoManager.undoActionName == "File “School 2025 download”")
        #expect(told.changes.filter { $0.action == .move }.count == 5 && told.changes.last?.action == .trash)

        // Undo: the folder is back from the Trash with everything in it where it was.
        operations.undoManager.undo()
        await operations.idle()
        #expect(told.failures.isEmpty && trash.names.isEmpty)
        #expect(names(in: "Downloads/School 2025 download") == ["letter March.pdf", "letter May.pdf", "Reports", "Photos"])
        #expect(names(in: "Downloads/School 2025 download/Reports") == ["report.pdf", "report 9.pdf"])
        #expect(try String(contentsOf: download.appendingPathComponent("Reports/report.pdf"), encoding: .utf8) == "a newer report")
        #expect(names(in: "Documents/School/2025") == ["letter March.pdf", "Reports"] && names(in: "Documents/School/2025/Reports") == ["report.pdf"])
        // Redo: joined again.
        operations.undoManager.redo()
        await operations.idle()
        #expect(told.failures.isEmpty && trash.names == ["School 2025 download"])
        #expect(names(in: "Documents/School/2025/Reports") == ["report.pdf", "report 2.pdf", "report 9.pdf"])
    }

    @Test func whatIsInAFolderIsFiledBeforeTheFolderAndAnEmptiedFolderGoesToTheTrash() async throws {
        defer { cleanUp() }
        let (operations, told) = makeOperations()
        // A trip's folder with one file that belongs with the bills: the file first, then the folder.
        let stray = try file("Downloads/Lisbon trip/Water bill.pdf")
        try file("Downloads/Lisbon trip/Map.pdf")
        let trip = folder.appendingPathComponent("Downloads/Lisbon trip", isDirectory: true)
        let bills = folder.appendingPathComponent("Home/Bills", isDirectory: true)
        var result = await operations.file([
            .init(item: stray, kind: .move(into: bills, name: nil), proposal: "p1"),
            .init(item: trip, kind: .join(folder: folder.appendingPathComponent("Travel/Lisbon", isDirectory: true)), proposal: "p2"),
        ])
        #expect(result.skipped.isEmpty && names(in: "Home/Bills") == ["Water bill.pdf"] && names(in: "Travel/Lisbon") == ["Map.pdf"])

        // A grab-bag whose files all went elsewhere holds no file any more (an empty folder inside it and Finder's
        // file aside): to the Trash with the filing. One with a file left stays.
        let one = try file("Downloads/Unsorted/a.pdf")
        let two = try file("Downloads/Unsorted/older/b.pdf")
        try file("Downloads/Unsorted/.DS_Store")
        let kept = try file("Downloads/Mixed/c.pdf")
        try file("Downloads/Mixed/deep/down/d.pdf")
        let unsorted = folder.appendingPathComponent("Downloads/Unsorted", isDirectory: true)
        let mixed = folder.appendingPathComponent("Downloads/Mixed", isDirectory: true)
        result = await operations.file([
            .init(item: two, kind: .move(into: bills, name: nil), proposal: "p3"),
            .init(item: one, kind: .move(into: bills, name: nil), proposal: "p4"),
            .init(item: kept, kind: .move(into: bills, name: nil), proposal: "p5"),
            .init(item: unsorted, kind: .trashIfEmpty),
            .init(item: mixed, kind: .trashIfEmpty),
        ])
        #expect(!exists("Downloads/Unsorted") && trash.names == ["Unsorted"])
        #expect(exists("Downloads/Mixed/deep/down/d.pdf"))
        #expect(result.skipped.map(\.sentence) == ["“Mixed” was left because something is in it."])
        #expect(result.filed.map(\.proposal) == ["p3", "p4", "p5", nil])
        // Undo: the folder comes back from the Trash first, and its files return to it.
        operations.undoManager.undo()
        await operations.idle()
        #expect(told.failures.isEmpty && trash.names.isEmpty)
        #expect(names(in: "Downloads/Unsorted") == ["a.pdf", "older"] && names(in: "Downloads/Unsorted/older") == ["b.pdf"])
        #expect(names(in: "Downloads/Mixed") == ["c.pdf", "deep"])
    }

    @Test func aFolderIsNeverJoinedIntoItselfOrOntoAFile() async throws {
        defer { cleanUp() }
        let (operations, _) = makeOperations()
        try file("Downloads/Trip/Map.pdf")
        let plain = try file("Travel/Lisbon")
        let trip = folder.appendingPathComponent("Downloads/Trip", isDirectory: true)
        let result = await operations.file([
            .init(item: trip, kind: .join(folder: trip.appendingPathComponent("Inner", isDirectory: true)), proposal: "p1"),
            .init(item: trip, kind: .join(folder: plain), proposal: "p2"),
            .init(item: folder.appendingPathComponent("Downloads/Trip/Map.pdf"), kind: .join(folder: folder.appendingPathComponent("Travel/Maps")), proposal: "p3"),
        ])
        #expect(result.filed.isEmpty && result.skipped.count == 3)
        #expect(names(in: "Downloads/Trip") == ["Map.pdf"] && !exists("Travel/Maps"))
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
