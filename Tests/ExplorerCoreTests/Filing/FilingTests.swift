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

    /// What a filing sends for before it moves anything: the items in iCloud whose contents are not on this Mac
    /// and that are about to leave iCloud. Not what stays in iCloud (a move within it downloads nothing), not what
    /// goes to the Trash (iCloud has its own), not what is on this Mac already. (Moved as they were, each was
    /// downloaded in its turn, most of a second for the smallest: a handful of them was a filing of many seconds.)
    /// Nothing in a scratch folder is in iCloud, so here the answers are given.
    @Test func whatIsAboutToLeaveICloudAndIsNotOnThisMacIsSentForFirst() throws {
        defer { cleanUp() }
        let cloud = folder.appendingPathComponent("Cloud", isDirectory: true)
        let documents = folder.appendingPathComponent("Documents", isDirectory: true)
        func inCloud(_ url: URL) -> Bool { url.path.hasPrefix(cloud.path + "/") || url.path == cloud.path }
        let away: Set<String> = ["letter.pdf", "scan.pdf", "old copy.pdf", "Trip"]
        func isAway(_ url: URL) -> Bool { inCloud(url) && away.contains(url.lastPathComponent) }
        let placements: [FileOperations.Placement] = [
            // Out of iCloud, not on this Mac: sent for.
            .init(item: cloud.appendingPathComponent("letter.pdf"), kind: .move(into: documents.appendingPathComponent("Letters"), name: nil)),
            // On this Mac already.
            .init(item: cloud.appendingPathComponent("notes.txt"), kind: .move(into: documents, name: nil)),
            // Stays in iCloud.
            .init(item: cloud.appendingPathComponent("scan.pdf"), kind: .move(into: cloud.appendingPathComponent("Scans"), name: nil)),
            // To the Trash.
            .init(item: cloud.appendingPathComponent("old copy.pdf"), kind: .trash),
            // Not in iCloud at all.
            .init(item: folder.appendingPathComponent("Downloads/bill.pdf"), kind: .move(into: cloud.appendingPathComponent("Bills"), name: nil)),
            // A folder not on this Mac that joins a place outside iCloud.
            .init(item: cloud.appendingPathComponent("Trip"), kind: .join(folder: documents.appendingPathComponent("Trip"))),
        ]
        let sentFor = FileOperations.leavingCloud(placements, isAway: isAway, isInCloud: inCloud)
        #expect(sentFor.map(\.lastPathComponent) == ["letter.pdf", "Trip"])
        // What the app asks of the system: nothing in a scratch folder is in iCloud, and nothing is sent for.
        let here = try file("Downloads/bill.pdf")
        #expect(!CloudItems.isAway(here) && !CloudItems.isInCloud(here.deletingLastPathComponent()))
        #expect(!CloudItems.isInCloud(folder.appendingPathComponent("Not/There/Yet", isDirectory: true)))
        #expect(FileOperations.leavingCloud([.init(item: here, kind: .move(into: documents, name: nil))]).isEmpty)
    }

    /// A filing is under way from the moment it is asked for until it is done, and so is what is held with a
    /// change (`FileOperations.Hold`): `idle` waits for both. (A filing, a move to the Trash and most other
    /// changes were under way with the count at nought: nothing could tell that files were still being moved,
    /// and Explorer quit in the middle of them.)
    @Test func aFilingIsUnderWayUntilItIsDoneAndSoIsWhatIsHeldWithIt() async throws {
        defer { cleanUp() }
        let gate = HeldTrasher(trash.trasher)
        defer { gate.letGo() }
        let operations = FileOperations(trash: gate.trasher)
        let old = try file("Downloads/old copy.pdf")
        #expect(operations.activeCount == 0)
        let filing = Task { await operations.file([.init(item: old, kind: .trash)]) }
        // Held at the Trash: the filing is under way, and nothing is idle.
        for _ in 0..<2000 where !gate.isReached { try await Task.sleep(for: .milliseconds(5)) }
        #expect(gate.isReached && operations.activeCount == 1)
        let seen = Seen()
        let waiting = Task {
            await operations.idle()
            seen.idle = true
        }
        try await Task.sleep(for: .milliseconds(40))
        #expect(!seen.idle)
        gate.letGo()
        let result = await filing.value
        #expect(result.filed.count == 1 && result.skipped.isEmpty)
        await waiting.value
        #expect(seen.idle && operations.activeCount == 0)
        // What is held with a change is under way until it is released; released again, nothing changes.
        let hold = operations.hold()
        #expect(operations.activeCount == 1)
        hold.release()
        hold.release()
        #expect(operations.activeCount == 0)
    }

    @MainActor final class Seen {
        var idle = false
    }

    /// A filing told to end (Explorer is quitting) stops after the item it is moving: that item goes and is on
    /// record, as one step that can be undone, and what it had not reached is left as it was and said so. (A
    /// filing writes its record when it ends: cut off in the middle, it left what it had moved with no record.)
    @Test func aFilingToldToEndStopsAfterTheItemItIsMovingAndWhatItMovedIsOnRecord() async throws {
        defer { cleanUp() }
        let gate = HeldTrasher(trash.trasher)
        defer { gate.letGo() }
        let operations = FileOperations(trash: gate.trasher)
        let told = Told()
        operations.onChanged = { told.changes.append(contentsOf: $0) }
        let old = try file("Downloads/old copy.pdf")
        let bill = try file("Downloads/bill.pdf")
        let letter = try file("Downloads/letter.pdf")
        let bills = folder.appendingPathComponent("Documents/Bills", isDirectory: true)
        let filing = Task {
            await operations.file([
                .init(item: old, kind: .trash, proposal: "p1"),
                .init(item: bill, kind: .move(into: bills, name: nil), proposal: "p2"),
                .init(item: letter, kind: .move(into: bills, name: nil), proposal: "p3"),
            ])
        }
        // Held at the Trash with the first item; told to end there.
        for _ in 0..<2000 where !gate.isReached { try await Task.sleep(for: .milliseconds(5)) }
        #expect(gate.isReached)
        operations.endFilingsAfterTheItemBeingMoved()
        gate.letGo()
        let result = await filing.value
        #expect(result.filed.map(\.proposal) == ["p1"])
        #expect(result.skipped.map(\.proposal) == ["p2", "p3"])
        #expect(result.skipped.map(\.sentence) == ["“bill.pdf” was left as it is: Explorer was quitting.",
                                                    "“letter.pdf” was left as it is: Explorer was quitting."])
        #expect(exists("Downloads/bill.pdf") && exists("Downloads/letter.pdf") && !exists("Documents/Bills"))
        #expect(!exists("Downloads/old copy.pdf") && trash.names == ["old copy.pdf"])
        #expect(told.changes.map(\.action) == [.trash] && told.changes.first?.proposal == "p1")
        #expect(operations.undoManager.canUndo && operations.undoManager.undoActionName == "File “old copy.pdf”")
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

    /// A folder joins the folder that is there, and one thing in it cannot be moved (it is locked): the
    /// filing says so and leaves it where it is. It is not taken for moved.
    @Test func whatCannotBeMovedWhileAFolderJoinsIsSaidAndLeft() async throws {
        defer { cleanUp() }
        let (operations, _) = makeOperations()
        try file("Documents/Garden/2025/plan.pdf", text: "kept")
        let locked = try file("Downloads/Garden download/seeds.pdf")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.path) }
        let download = folder.appendingPathComponent("Downloads/Garden download", isDirectory: true)
        let garden = folder.appendingPathComponent("Documents/Garden/2025", isDirectory: true)
        let result = await operations.file([.init(item: download, kind: .join(folder: garden), reason: "the garden", proposal: "p1")])
        #expect(result.filed.isEmpty && result.skipped.map(\.proposal) == ["p1"])
        #expect(result.skipped.first?.sentence.contains("could not be filed") == true)
        #expect(exists("Downloads/Garden download/seeds.pdf") && names(in: "Documents/Garden/2025") == ["plan.pdf"])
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

    /// A folder made for an item that then cannot be moved into it does not stay behind empty: nothing was done,
    /// and there is nothing to undo.
    @Test func aFolderMadeForAnItemThatCouldNotBeMovedIsTakenAwayAgain() async throws {
        defer { cleanUp() }
        let (operations, told) = makeOperations()
        let held = try file("Downloads/held.pdf")
        #expect(chflags(held.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { _ = chflags(held.path, 0) }
        let free = try file("Downloads/free.pdf")
        let deep = folder.appendingPathComponent("Papers/2026/Spring", isDirectory: true)
        let result = await operations.file([.init(item: held, kind: .move(into: deep, name: nil), proposal: "p1")])
        #expect(result.filed.isEmpty && result.madeFolders.isEmpty && result.skipped.map(\.proposal) == ["p1"])
        #expect(!exists("Papers") && names(in: "Downloads") == ["held.pdf", "free.pdf"])
        #expect(!operations.undoManager.canUndo && told.changes.isEmpty)
        // A folder something did go into stays, and only the one nothing went into is taken away.
        let other = folder.appendingPathComponent("Papers/2026/Autumn", isDirectory: true)
        let second = await operations.file([.init(item: held, kind: .move(into: deep, name: nil), proposal: "p1"),
                                            .init(item: free, kind: .move(into: other, name: nil), proposal: "p2")])
        #expect(second.filed.map(\.proposal) == ["p2"] && second.skipped.map(\.proposal) == ["p1"])
        #expect(names(in: "Papers/2026") == ["Autumn"] && names(in: "Papers/2026/Autumn") == ["free.pdf"])
        #expect(Set(second.madeFolders.map(\.lastPathComponent)) == ["Papers", "2026", "Autumn"])
        operations.undoManager.undo()
        await operations.idle()
        #expect(told.failures.isEmpty && !exists("Papers") && names(in: "Downloads") == ["held.pdf", "free.pdf"])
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

    @Test func proposalsWaitUntilDecidedAndADeclinedOneIsLeftWhereItIsWhenProposedAgain() async throws {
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
        // The same proposal again: it stays where it is, and says what was suggested.
        let again = await store.add([Proposal(by: "model", item: report, action: .move, to: work, reason: "still a work report")])
        #expect(again.map(\.action) == [.leave] && again[0].to == nil)
        #expect(again[0].declined == Proposal.Declined(action: .move, to: work.standardized.path))
        #expect(await store.pending().map(\.reason) == ["can't tell", "still a work report"])
        await store.decide([again[0].id], .filed)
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

    @Test func aSuggestionUntickedAndNotFiledIsLeftWhereItIsWhenMadeAgain() async throws {
        defer { cleanUp() }
        let path = folder.appendingPathComponent("Proposals.jsonl")
        let store = ProposalStore(file: path)
        let report = try file("Downloads/report.pdf")
        let notes = try file("Downloads/notes.txt")
        let old = try file("Downloads/old.zip")
        let work = folder.appendingPathComponent("Work", isDirectory: true)
        let first = await store.add([
            Proposal(by: "model", item: report, action: .move, to: work, reason: "work report"),
            Proposal(by: "model", item: notes, action: .move, to: work, reason: "work notes"),
            Proposal(by: "model", item: old, action: .trash, reason: "an old download"),
        ])
        // The report and the download are unticked; the notes are unticked and ticked again. Only the last mark
        // counts, and the marks are read back by another program.
        await store.mark([first[0].id, first[1].id, first[2].id], ticked: false)
        await store.mark([first[1].id], ticked: true)
        #expect(await ProposalStore(file: path).untickedPending() == [first[0].id, first[2].id])

        // A new run makes the same suggestions before anything was filed, the place written in another case.
        let again = await store.add([
            Proposal(by: "model", item: report, action: .move, to: folder.appendingPathComponent("work", isDirectory: true), reason: "a report"),
            Proposal(by: "model", item: notes, action: .move, to: work, reason: "notes"),
            Proposal(by: "model", item: old, action: .trash, reason: "old"),
        ])
        #expect(again.map(\.action) == [.leave, .move, .leave])
        #expect(again[2].declined == Proposal.Declined(action: .trash, to: nil))
        // They take the place of what was waiting, which is out of date.
        #expect(await store.pending().map(\.id) == again.map(\.id))
        #expect(await store.untickedPending().isEmpty)

        // Another place for the report is a new suggestion, offered as any other.
        let elsewhere = await store.add([Proposal(by: "model", item: report, action: .move, to: folder.appendingPathComponent("Reports"), reason: "a report")])
        #expect(elsewhere.map(\.action) == [.move] && elsewhere[0].declined == nil)

        // A file put at the same place since is another file: what was said of the old one does not hold for it.
        try FileManager.default.removeItem(at: old)
        try file("Downloads/old.zip", text: "a new download with the old name")
        let newFile = await store.add([Proposal(by: "model", item: old, action: .trash, reason: "old")])
        #expect(newFile.map(\.action) == [.trash])

        // Something inside a loose folder that was turned down goes with its folder: no line of its own.
        let trip = folder.appendingPathComponent("Downloads/Trip", isDirectory: true)
        let map = try file("Downloads/Trip/map.pdf")
        var inside = Proposal(by: "model", item: map, action: .move, to: work, reason: "a map")
        inside.inside = trip.standardized.path
        let insideFirst = await store.add([inside])
        await store.mark(insideFirst.map(\.id), ticked: false)
        inside.id = UUID().uuidString.lowercased()
        #expect(await store.add([inside]).isEmpty)

        // A folder suggested under another name is another suggestion.
        var named = Proposal(by: "model", item: trip, action: .move, to: work, name: "Lisbon", reason: "a trip")
        let namedFirst = await store.add([named])
        await store.mark(namedFirst.map(\.id), ticked: false)
        named.id = UUID().uuidString.lowercased()
        #expect(await store.add([named]).first?.declined == Proposal.Declined(action: .move, to: work.standardized.path, name: "Lisbon"))
        named.id = UUID().uuidString.lowercased()
        named.name = "Lisbon 2026"
        #expect(await store.add([named]).first?.action == .move)
    }

    @Test func whatWasSuggestedBeforeIsKnownByItemAndByFile() async throws {
        defer { cleanUp() }
        let store = ProposalStore()
        let report = try file("Downloads/report.pdf")
        let photo = try file("Downloads/photo.jpg")
        let fresh = try file("Downloads/fresh.txt")
        let trip = folder.appendingPathComponent("Downloads/Trip", isDirectory: true)
        try FileManager.default.createDirectory(at: trip, withIntermediateDirectories: true)
        await store.add([Proposal(by: "model", item: report, action: .leave, reason: "can't tell"),
                         Proposal(by: "model", item: photo, action: .move, to: folder.appendingPathComponent("Pictures"), reason: "a photo"),
                         Proposal(by: "model", item: trip, action: .leave, reason: "a trip")])
        #expect(await store.suggestedBefore([report, photo, fresh, trip]) == [report.standardized.path, photo.standardized.path, trip.standardized.path])
        // A new file with an old name has not been suggested.
        try FileManager.default.removeItem(at: photo)
        try file("Downloads/photo.jpg", text: "another picture")
        #expect(await store.suggestedBefore([photo]).isEmpty)
    }

    @Test func aChosenPlaceIsWrittenDownAndKeptWhileItsSuggestionWaits() async throws {
        defer { cleanUp() }
        let path = folder.appendingPathComponent("Proposals.jsonl")
        let store = ProposalStore(file: path)
        let report = try file("Downloads/report.pdf")
        let notes = try file("Downloads/notes.txt")
        let work = folder.appendingPathComponent("Work", isDirectory: true)
        let added = await store.add([Proposal(by: "model", item: report, action: .leave, reason: "can't tell"),
                                     Proposal(by: "model", item: notes, action: .move, to: work, reason: "work notes")])
        await store.chooseTrash([added[0].id])
        await store.choose([added[0].id, added[1].id], folder: work)
        await store.chooseTrash([added[1].id])
        // The last choice for each counts, and another program reads the same.
        let read = await ProposalStore(file: path).choicesPending()
        #expect(read[added[0].id]?.to == work.standardized.path && read[added[0].id]?.trash == nil)
        #expect(read[added[1].id]?.trash == true && read[added[1].id]?.to == nil)
        // Once its suggestion is decided, a choice is gone; one replaced by a new suggestion for the same item
        // gives its choice to that one.
        await store.decide([added[0].id], .filed)
        let again = await store.add([Proposal(by: "model", item: notes, action: .leave, reason: "again")])
        let now = await store.choicesPending()
        #expect(now.count == 1 && now[again[0].id]?.trash == true)
    }

    /// The folders turned down for an item, for Suggest Another Place: a suggestion left unticked (also once a
    /// newer one replaced it), one declined, and the place a "made again" suggestion names; not one that was filed,
    /// not one still ticked, and not another item's.
    @Test func theFoldersTurnedDownForAnItemAreNamedOnceEach() async throws {
        defer { cleanUp() }
        let store = ProposalStore(file: folder.appendingPathComponent("Proposals.jsonl"))
        let report = try file("Downloads/report.pdf")
        let other = try file("Downloads/other.pdf")
        let work = folder.appendingPathComponent("Work", isDirectory: true)
        let old = folder.appendingPathComponent("Old", isDirectory: true)
        let kept = folder.appendingPathComponent("Kept", isDirectory: true)
        #expect(await store.turnedDownPlaces(for: report).isEmpty)
        let first = await store.add([Proposal(by: "model", item: report, action: .move, to: work, reason: "work"),
                                     Proposal(by: "model", item: other, action: .move, to: kept, reason: "other")])
        await store.mark([first[0].id, first[1].id], ticked: false)
        // Replaced by a newer suggestion: still turned down.
        let second = await store.add([Proposal(by: "model", item: report, action: .move, to: old, reason: "old")])
        await store.decide([second[0].id], .declined)
        // The same place made again comes as a leave that names it; Work is still named once.
        let third = await store.add([Proposal(by: "model", item: report, action: .move, to: work, reason: "work again")])
        #expect(third[0].action == .leave && third[0].declined?.to == work.standardized.path)
        #expect(await store.turnedDownPlaces(for: report) == [work.standardized.path, old.standardized.path])
        // A ticked suggestion is not turned down.
        let fourth = await store.add([Proposal(by: "model", item: report, action: .move, to: kept, reason: "kept")])
        await store.mark([fourth[0].id], ticked: true)
        #expect(await store.turnedDownPlaces(for: report) == [work.standardized.path, old.standardized.path])
    }

    /// Four things a review found in the records. An untick goes over to a new suggestion that says what the user
    /// had chosen (it came back ticked). A place chosen for something inside a loose folder stands when the
    /// folder is asked about anew. What is decided cannot go out of date afterwards (a page that had not heard
    /// of a filing wrote "out of date" over it, and its Undo brought no suggestion back). And the row for a file
    /// that was put back is for that file, not for another that has its old name by now.
    @Test func whatTheUserSaidOfAnItemOutlivesANewSuggestionAndALateWord() async throws {
        defer { cleanUp() }
        let store = ProposalStore(file: folder.appendingPathComponent("Proposals.jsonl"))
        let report = try file("Downloads/report.pdf")
        let work = folder.appendingPathComponent("Work", isDirectory: true)
        let first = await store.add([Proposal(by: "model", item: report, action: .leave, reason: "can't tell")])
        await store.choose([first[0].id], folder: work)
        await store.mark([first[0].id], ticked: false)
        // A later run says Work itself: no choice is needed, and the box stays unticked.
        let again = await store.add([Proposal(by: "model", item: report, action: .move, to: work, reason: "work report")])
        #expect(await store.choicesPending()[again[0].id] == nil)
        #expect(await store.untickedPending() == [again[0].id])

        // Inside a loose folder: the user chose a place for one file; the folder is asked about anew, and the new
        // answer says nothing of that file.
        let trip = folder.appendingPathComponent("Downloads/Trip", isDirectory: true)
        let map = try file("Downloads/Trip/map.pdf")
        let ticket = try file("Downloads/Trip/ticket.pdf")
        var forMap = Proposal(by: "model", item: map, action: .move, to: work, reason: "a map")
        forMap.inside = trip.standardized.path
        var forTicket = Proposal(by: "model", item: ticket, action: .move, to: work, reason: "a ticket")
        forTicket.inside = trip.standardized.path
        let inside = await store.add([forMap, forTicket])
        let travel = folder.appendingPathComponent("Travel", isDirectory: true)
        await store.choose([inside[0].id], folder: travel)
        _ = await store.add([Proposal(by: "model", item: trip, action: .leave, reason: "a trip")], insideAsked: [trip.standardized.path])
        let waiting = await store.pending().map(\.id)
        #expect(waiting.contains(inside[0].id) && !waiting.contains(inside[1].id))
        #expect(await store.choicesPending()[inside[0].id]?.to == travel.standardized.path)

        // Filed in a run; a late "out of date" for it changes nothing, and the run's undo brings it back.
        await store.decide([again[0].id], .filed, run: "filing-9")
        await store.decide([again[0].id], .outOfDate)
        #expect(await store.all().first { $0.proposal.id == again[0].id }?.decided?.decision == .filed)
        #expect(await store.undo(run: "filing-9") == [again[0].id])
        // What still waits does go out of date.
        await store.decide([again[0].id], .outOfDate)
        #expect(await store.all().first { $0.proposal.id == again[0].id }?.decided?.decision == .outOfDate)

        // Put back while another file has its old name: the row is for the file that came back, where it landed.
        let invoice = try file("Downloads/invoice.pdf")
        let filedOne = await store.add([Proposal(by: "model", item: invoice, action: .move, to: work, reason: "an invoice")])
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: invoice, to: work.appendingPathComponent("invoice.pdf"))
        await store.decide([filedOne[0].id], .filed, run: "filing-10")
        _ = try file("Downloads/invoice.pdf")
        let landed = folder.appendingPathComponent("Downloads/invoice 2.pdf")
        try FileManager.default.moveItem(at: work.appendingPathComponent("invoice.pdf"), to: landed)
        let left = try #require(await store.putBack(filedOne[0].id, from: work, to: [landed], run: "put-back-10"))
        #expect(left.itemURL.standardized.path == landed.standardized.path)
        // With nowhere named and another file at the old place, there is no row at all.
        let other = try file("Downloads/receipt.pdf")
        let filedTwo = await store.add([Proposal(by: "model", item: other, action: .move, to: work, reason: "a receipt")])
        try FileManager.default.removeItem(at: other)
        _ = try file("Downloads/receipt.pdf")
        await store.decide([filedTwo[0].id], .filed, run: "filing-11")
        #expect(await store.putBack(filedTwo[0].id, from: work, to: [], run: "put-back-11") == nil)
    }

    @Test func aChosenPlaceGoesOverToTheSuggestionThatReplacesItsOwn() async throws {
        defer { cleanUp() }
        let store = ProposalStore(file: folder.appendingPathComponent("Proposals.jsonl"))
        let report = try file("Downloads/report.pdf")
        let notes = try file("Downloads/notes.txt")
        let photo = try file("Downloads/photo.jpg")
        let draft = try file("Downloads/draft.txt")
        let work = folder.appendingPathComponent("Work", isDirectory: true)
        let garden = folder.appendingPathComponent("Garden", isDirectory: true)
        let first = await store.add([
            Proposal(by: "model", item: report, action: .move, to: work, reason: "work report"),
            Proposal(by: "model", item: notes, action: .leave, reason: "can't tell"),
            Proposal(by: "model", item: photo, action: .leave, reason: "a picture"),
            Proposal(by: "model", item: draft, action: .leave, reason: "a draft"),
        ])
        await store.choose([first[0].id], folder: garden)
        await store.chooseTrash([first[1].id, first[2].id])
        await store.choose([first[3].id], folder: work)
        await store.mark([first[2].id], ticked: false)
        // The draft is changed since it was suggested about: a new matter.
        try "rewritten".write(to: draft, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: draft.path)

        // A later run suggests something for each again; for the notes it now says what the user chose.
        let again = await store.add([
            Proposal(by: "model", item: report, action: .move, to: work, reason: "work report"),
            Proposal(by: "model", item: notes, action: .trash, reason: "an old note"),
            Proposal(by: "model", item: photo, action: .move, to: work, reason: "a work photo"),
            Proposal(by: "model", item: draft, action: .leave, reason: "a draft"),
        ])
        let choices = await store.choicesPending()
        // Same item, suggested anew: the choice goes over, and so does its tick (the photo was unticked).
        #expect(choices[again[0].id]?.to == garden.standardized.path)
        #expect(choices[again[2].id]?.trash == true)
        #expect(await store.untickedPending() == [again[2].id])
        // The model now agrees (the Trash for the notes): no choice is needed, and the suggestion stands, ticked.
        #expect(choices[again[1].id] == nil && again[1].action == .trash)
        // The changed draft gets no choice; the old choices went with their proposals.
        #expect(choices[again[3].id] == nil)
        #expect(Set(choices.keys) == [again[0].id, again[2].id])

        // A move that now names the folder chosen is agreement too.
        let agreeing = await store.add([Proposal(by: "model", item: report, action: .move, to: garden, reason: "a garden plan")])
        #expect(await store.choicesPending()[agreeing[0].id] == nil)
    }

    @Test func anUndoneFilingsSuggestionsWaitAgainAndItsRedoDecidesThemAgain() async throws {
        defer { cleanUp() }
        let path = folder.appendingPathComponent("Proposals.jsonl")
        let store = ProposalStore(file: path)
        let work = folder.appendingPathComponent("Work", isDirectory: true)
        let garden = folder.appendingPathComponent("Garden", isDirectory: true)
        let added = await store.add([
            Proposal(by: "model", item: try file("Downloads/report.pdf"), action: .move, to: work, reason: "work report"),
            Proposal(by: "model", item: try file("Downloads/notes.txt"), action: .move, to: work, reason: "work notes"),
            Proposal(by: "model", item: try file("Downloads/photo.jpg"), action: .move, to: work, reason: "a photo"),
            Proposal(by: "model", item: try file("Downloads/old.txt"), action: .move, to: work, reason: "old"),
        ])
        let ids = added.map(\.id)
        // Filed in one go: the report where it was suggested, the notes in a folder the user chose, the photo left
        // unticked; the old file had changed, so it was out of date.
        await store.choose([ids[1]], folder: garden)
        await store.mark([ids[2]], ticked: false)
        await store.decide([ids[0]], .filed, run: "filing-1")
        await store.filed(ids[1], to: garden, name: nil, run: "filing-1")
        await store.decide([ids[2]], .declined, run: "filing-1")
        await store.decide([ids[3]], .outOfDate)
        #expect(await store.pending().isEmpty)

        // Its undo: what it decided waits again, with the choice and the untick as they were; what was out of date
        // stays so. Another reader of the file sees the same.
        #expect(await store.undo(run: "filing-1") == [ids[0], ids[1], ids[2]])
        #expect(await store.pending().map(\.id) == [ids[0], ids[1], ids[2]])
        #expect(await ProposalStore(file: path).pending().map(\.id) == [ids[0], ids[1], ids[2]])
        #expect(await store.choicesPending()[ids[1]]?.to == garden.standardized.path)
        #expect(await store.untickedPending() == [ids[2]])
        // Undone twice, or a run the records do not name: nothing written, nothing changed.
        let size = try FileManager.default.attributesOfItem(atPath: path.path)[.size] as? Int
        // Nothing is undone twice, nor for a run the records do not name: nil, which is not "undone, and nothing waits again".
        #expect(await store.undo(run: "filing-1") == nil)
        #expect(await store.undo(run: "a move by hand") == nil)
        #expect(try FileManager.default.attributesOfItem(atPath: path.path)[.size] as? Int == size)

        // Its redo decides them again as they were.
        #expect(await store.redo(run: "filing-1"))
        #expect(await store.pending().isEmpty)
        let decided = await store.all()
        #expect(decided[1].decided?.to == garden.standardized.path && decided[2].decided?.decision == .declined)
        #expect(await ProposalStore(file: path).pending().isEmpty)
    }

    @Test func aPutBackTurnsTheSuggestionDownAndItsUndoTakesThatBack() async throws {
        defer { cleanUp() }
        let store = ProposalStore(file: folder.appendingPathComponent("Proposals.jsonl"))
        let work = folder.appendingPathComponent("Work", isDirectory: true)
        let report = try file("Downloads/report.pdf")
        let added = await store.add([Proposal(by: "model", item: report, action: .move, to: work, reason: "work report")])
        await store.decide([added[0].id], .filed, run: "filing-1")
        // Filed, then put back from Work (the file is at its place again): the suggestion is turned down, and the
        // file waits with what stays where it is, saying where it was put back from.
        let left = try #require(await store.putBack(added[0].id, from: work, to: [], run: "put-back-1"))
        #expect(left.action == .leave && left.itemURL.standardized.path == report.standardized.path && left.reason == "work report")
        #expect(left.declined?.putBack == work.standardized.path && left.declined?.to == work.standardized.path)
        #expect(await store.pending().map(\.id) == [left.id])
        #expect(await store.all().first { $0.proposal.id == added[0].id }?.decided?.decision == .declined)

        // The Put Back undone: filed again, and nothing waits; done again, as it was.
        #expect(await store.undo(run: "put-back-1") == [])
        #expect(await store.pending().isEmpty)
        #expect(await store.all().first { $0.proposal.id == added[0].id }?.decided?.decision == .filed)
        #expect(await store.redo(run: "put-back-1"))
        #expect(await store.pending().map(\.id) == [left.id])

        // Suggested again by a later run: it stays where it is, and still says it was put back.
        let again = await store.add([Proposal(by: "model", item: report, action: .move, to: work, reason: "a report")])
        #expect(again.map(\.action) == [.leave] && again[0].declined?.putBack == work.standardized.path)
    }
}

/// A Trash that takes nothing in until it is let go: a filing that sends something to it stays under way for as
/// long as a test wants. (Its own lock: the filing's moves are made off the main thread.)
final class HeldTrasher: @unchecked Sendable {
    private let lock = NSLock()
    private var reached = false
    private let go = DispatchSemaphore(value: 0)
    private let real: FileOperations.Trasher

    init(_ real: @escaping FileOperations.Trasher) { self.real = real }

    var isReached: Bool { lock.withLock { reached } }

    /// Lets the filing go on, and whatever comes to the Trash after it.
    func letGo() { go.signal() }

    var trasher: FileOperations.Trasher {
        { url in
            self.lock.withLock { self.reached = true }
            self.go.wait()
            self.go.signal()
            return try self.real(url)
        }
    }
}
