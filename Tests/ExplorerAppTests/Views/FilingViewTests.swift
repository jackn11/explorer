import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// The Filing page: suggestions to review and file, and the record of changes with Put Back. Files are made
/// in a scratch folder; the Trash is the test world's own; the records are kept in memory.
extension UITests {
    @Suite struct FilingViewTests {
        /// A world with in-memory records, a page showing it, and a scratch home with a Downloads folder.
        private func setUp() throws -> (TestWorld, FilingViewController, BrowserScratch, FilingRecords) {
            let world = TestWorld()
            let records = FilingRecords.inMemory()
            world.services.useFiling(records)
            let scratch = try BrowserScratch()
            try scratch.makeFolder("Downloads")
            try scratch.makeFolder("Documents/Bills")
            let page = FilingViewController(services: world.services)
            page.loadViewIfNeeded()
            return (world, page, scratch, records)
        }

        private func names(in folder: URL) -> Set<String> {
            Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).subtracting([".DS_Store"])
        }

        private func show(_ page: FilingViewController) async {
            page.show(.filing, selecting: [])
            await page.loading?.value
        }

        /// A menu's titles, a separator as "-".
        static func titles(_ menu: NSMenu) -> [String] {
            menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
        }

        /// The heading of the first group of To Review that `matches`, and the buttons it shows, in order.
        private func heading(_ page: FilingViewController, _ matches: (FilingViewController.ReviewGroup.Kind) -> Bool) throws
            -> (group: FilingViewController.ReviewGroup, buttons: [NSButton]) {
            let found = page.reviewRows.enumerated().compactMap { index, row -> (Int, FilingViewController.ReviewGroup)? in
                if case .group(let group) = row, matches(group.kind) { return (index, group) }
                return nil
            }
            let (row, group) = try #require(found.first)
            let view = try #require(page.tableView(page.reviewTable, viewFor: nil, row: row))
            func buttons(_ view: NSView) -> [NSButton] {
                ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons)
            }
            return (group, buttons(view).filter { !$0.isHidden })
        }

        /// The trash button at the right end of the row of the suggestion for the file with this name; nil when
        /// the row shows none.
        private func trashButton(_ page: FilingViewController, file name: String) throws -> NSButton? {
            let row = try row(of: page, file: name)
            let column = try #require(page.reviewTable.tableColumns.last)
            #expect(column.identifier.rawValue == "trash")
            let cell = try #require(page.tableView(page.reviewTable, viewFor: column, row: row))
            return cell.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == "Move to Trash" }
        }

        private func changeFolderButton(_ buttons: [NSButton]) throws -> NSButton {
            try #require(buttons.first { $0.title == "Change Folder…" })
        }

        /// The row of the suggestion for the file with this name.
        private func row(of page: FilingViewController, file name: String) throws -> Int {
            try #require(page.reviewRows.firstIndex { row in
                if case .proposal(let id) = row { return page.proposal(id)?.itemURL.lastPathComponent == name }
                return false
            })
        }

        /// Whether the suggestion's row shows a box to tick.
        private func hasBox(_ page: FilingViewController, file name: String) throws -> Bool {
            let row = try row(of: page, file: name)
            let column = try #require(page.reviewTable.tableColumns.first { $0.identifier.rawValue == "tick" })
            let cell = try #require(page.tableView(page.reviewTable, viewFor: column, row: row))
            let box = try #require(cell.subviews.compactMap { $0 as? NSButton }.first)
            return !box.isHidden
        }

        private func choose(_ title: String, in menu: NSMenu) throws {
            let item = try #require(menu.item(withTitle: title))
            #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
        }

        /// A folder's heading shows the folder's name, and beside it in grey the folder's whole path, ending in
        /// that name: for a kept folder and for one the filing makes.
        /// A plain loose folder that is filed joins a folder of its name at the place it goes to. A repository
        /// lying loose never does: it is one item, moved as it is (were it poured into another folder of its name,
        /// its files would land among the other one's, ".git" in ".git").
        @Test func aLooseRepositoryIsMovedAsOneItemAndNeverJoinsAFolderOfItsName() throws {
            let scratch = try BrowserScratch()
            let code = try scratch.makeFolder("Code")
            try scratch.makeFolder("Code/lanternfish/.git")
            let clone = try scratch.makeFolder("Downloads/lanternfish")
            try scratch.makeFolder("Downloads/lanternfish/.git")
            scratch.makeFile("Downloads/lanternfish/README.md")
            let papers = try scratch.makeFolder("Downloads/Papers")
            scratch.makeFile("Downloads/Papers/Notes.txt")
            let proposals = [Proposal(by: "test", item: clone, action: .move, to: code, reason: "a clone"),
                             Proposal(by: "test", item: papers, action: .move, to: code, reason: "papers")]
            let kinds = FilingViewController.placements(for: proposals).map(\.kind)
            #expect(kinds == [.move(into: code, name: nil), .join(folder: code.appendingPathComponent("Papers", isDirectory: true))])
        }

        /// A press of File is answered at once: what it decides leaves the page, the next page shows with File ready
        /// for it, and the banner says what is being done. The files are moved and the records written behind the
        /// page, each press's after the one before. (The page stayed as it was, its button looking ready, until the
        /// moves, the records and the reading that follows were all done, and a press made meanwhile was dropped:
        /// with files that take time to move, or a long history behind them, a press looked as if it did
        /// nothing.) What could not be filed is back on the page shown when its press is done.
        @Test func aPressOfFileIsAnsweredAtOnceAndTheNextCanFollowStraightAway() async throws {
            let (world, page, scratch, records) = try setUp()
            let downloads = scratch.url.appendingPathComponent("Downloads")
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let letters = scratch.url.appendingPathComponent("Documents/Letters")
            let notes = scratch.url.appendingPathComponent("Documents/Notes")
            var made: [Proposal] = []
            for number in 1...3 {
                made.append(Proposal(by: "test model", item: scratch.makeFile("Downloads/bill \(number).pdf"), action: .move, to: bills, reason: "a bill"))
            }
            let held = scratch.makeFile("Downloads/held bill.pdf")
            #expect(chflags(held.path, UInt32(UF_IMMUTABLE)) == 0)
            defer { _ = chflags(held.path, 0) }
            made.append(Proposal(by: "test model", item: held, action: .move, to: bills, reason: "a bill"))
            for number in 1...20 {
                made.append(Proposal(by: "test model", item: scratch.makeFile("Downloads/letter \(number).pdf"), action: .move, to: letters, reason: "a letter"))
            }
            for number in 1...17 {
                made.append(Proposal(by: "test model", item: scratch.makeFile("Downloads/note \(number).txt"), action: .move, to: notes, reason: "a note"))
            }
            await records.proposals.add(made)
            await show(page)
            // The four bills are the page; neither the twenty letters nor the seventeen notes fit beside them.
            #expect(page.page.count == 4 && page.fileButton.title == "File 4 Items" && page.fileButton.isEnabled)

            page.fileTicked(nil)
            // At once, with nothing moved yet: the bills are off the page, the letters are the page with File ready
            // for them, and the banner says what is being done (it has no button for that).
            #expect(names(in: downloads).count == 41 && names(in: bills).isEmpty)
            #expect(page.page.count == 20 && page.reviewRows.count == 21)
            #expect(page.fileButton.title == "File 20 Items" && page.fileButton.isEnabled)
            #expect(page.bannerLabel.stringValue == "Filing 4 items…" && !page.banner.isHidden && page.bannerUndo.isHidden)

            page.fileTicked(nil)
            // The same again for the letters, though the bills are not filed yet: the notes are the page, and the
            // line still says what is being done now.
            #expect(names(in: downloads).count == 41)
            #expect(page.page.count == 17 && page.fileButton.title == "File 17 Items" && page.fileButton.isEnabled)
            #expect(page.bannerLabel.stringValue == "Filing 4 items…" && !page.banner.isHidden)

            await page.working?.value
            await page.loading?.value
            // Both were carried out, the first press first, each a step of its own on the undo list.
            #expect(names(in: bills) == ["bill 1.pdf", "bill 2.pdf", "bill 3.pdf"])
            #expect(names(in: letters).count == 20)
            #expect(names(in: downloads).count == 18 && names(in: downloads).contains("held bill.pdf"))
            let places = page.records.filter { $0.action == .move }.map { $0.toURL.deletingLastPathComponent().lastPathComponent }
            #expect(places == Array(repeating: "Letters", count: 20) + Array(repeating: "Bills", count: 3))
            #expect(world.services.operations.undoManager.undoActionName == "File 20 Items")
            // The banner says what the last press did, with its Undo. The bill that could not be moved is back
            // on the page shown, beside the notes; nothing is under way.
            #expect(page.bannerLabel.stringValue.hasPrefix("Filed 20 items.") && page.canUndoLastFiling)
            #expect(!page.banner.isHidden && !page.bannerUndo.isHidden && page.bannerUndo.isEnabled)
            #expect(page.noteLabel.stringValue.isEmpty && page.working == nil)
            #expect(page.proposals.count == 18 && page.proposals.contains { $0.itemURL.lastPathComponent == "held bill.pdf" })
            #expect(page.page.count == 18 && page.fileButton.isEnabled)

            // Move to Trash is answered at once too.
            let row = try row(of: page, file: "note 1.txt")
            page.reviewTable.selectRowIndexes([row], byExtendingSelection: false)
            page.trashSelected(nil)
            #expect(page.bannerLabel.stringValue == "Moving 1 item to the Trash…" && !page.banner.isHidden && page.bannerUndo.isHidden)
            #expect(page.proposals.count == 17 && !page.proposals.contains { $0.itemURL.lastPathComponent == "note 1.txt" })
            #expect(names(in: downloads).contains("note 1.txt"))
            await page.working?.value
            await page.loading?.value
            #expect(page.bannerLabel.stringValue.hasPrefix("Moved 1 item to the Trash.") && page.noteLabel.stringValue.isEmpty)
            #expect(names(in: downloads).count == 17 && names(in: world.trash.folder) == ["note 1.txt"])
        }

        /// What a press took off the page stays off it while its files are moved, whatever is read meanwhile: the
        /// records say it waits until the press's work is done, and the end of a run, another page's word or a
        /// look at History reads them. Suggestions that arrive meanwhile show, and can be filed: the page is not
        /// held up by a filing that takes long. (Nothing arrived on the page while its own work was under way.)
        @Test func whatAPressTookOffThePageStaysOffItWhileItsFilesAreMoved() async throws {
            let world = TestWorld()
            let trash = HeldTrash()
            defer { trash.letGo() }
            world.services.operations = FileOperations(trash: trash.trasher(world.trash.trasher))
            let records = FilingRecords.inMemory()
            world.services.useFiling(records)
            let scratch = try BrowserScratch()
            try scratch.makeFolder("Downloads")
            try scratch.makeFolder("Documents/Bills")
            let page = FilingViewController(services: world.services)
            page.loadViewIfNeeded()
            let downloads = scratch.url.appendingPathComponent("Downloads")
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            await records.proposals.add([
                Proposal(by: "test model", item: scratch.makeFile("Downloads/bill 1.pdf"), action: .move, to: bills, reason: "a bill"),
                Proposal(by: "test model", item: scratch.makeFile("Downloads/bill 2.pdf"), action: .move, to: bills, reason: "a bill"),
                Proposal(by: "test model", item: scratch.makeFile("Downloads/old copy.pdf"), action: .trash, reason: "a copy"),
            ])
            await show(page)
            #expect(page.fileButton.title == "File 3 Items")
            page.fileTicked(nil)
            // The filing is under way: at the Trash, which holds it.
            #expect(await eventually { trash.isReached })
            #expect(await records.proposals.pending().count == 3)
            page.reload()
            await page.loading?.value
            #expect(page.proposals.isEmpty && page.reviewRows.isEmpty && page.bannerLabel.stringValue == "Filing 3 items…")
            page.setMode(.history)
            page.setMode(.review)
            await page.loading?.value
            #expect(page.proposals.isEmpty)

            // A suggestion arrives meanwhile: it shows, and File takes it.
            await records.proposals.add([Proposal(by: "test model", item: scratch.makeFile("Downloads/late bill.pdf"), action: .move, to: bills, reason: "a bill")])
            NotificationCenter.default.post(name: FilingAutopilot.proposalsChanged, object: records.proposals)
            #expect(await eventually { page.proposals.map { $0.itemURL.lastPathComponent } == ["late bill.pdf"] })
            #expect(page.fileButton.title == "File 1 Item" && page.fileButton.isEnabled)
            page.fileTicked(nil)
            #expect(page.proposals.isEmpty && page.working != nil && page.bannerLabel.stringValue == "Filing 3 items…")
            #expect(names(in: downloads).contains("late bill.pdf") && names(in: world.trash.folder).isEmpty)

            trash.letGo()
            await page.working?.value
            await page.loading?.value
            #expect(names(in: bills) == ["bill 1.pdf", "bill 2.pdf", "late bill.pdf"])
            #expect(names(in: downloads).isEmpty && names(in: world.trash.folder) == ["old copy.pdf"])
            #expect(page.proposals.isEmpty && page.working == nil && page.noteLabel.stringValue.isEmpty)
            #expect(page.bannerLabel.stringValue.hasPrefix("Filed 1 item."))
            #expect(await records.proposals.pending().isEmpty)
        }

        /// Before Explorer quits, what it was asked to do with files is finished and written down (`FileWorkQuit`).
        /// A press of File is under way from the press: its files are moved, the record of each change is written
        /// and what it decided about the suggestions is noted before the quitting goes on. (Quitting let go of
        /// all of it: a filing stopped where it was with nothing on record of what it had moved, and the record
        /// of a change made a moment before, which is written just after the change, could be lost.) A filing
        /// that takes longer than the patience is told to end after the item it is moving.
        @Test func whatIsBeingDoneToFilesIsFinishedBeforeExplorerQuits() async throws {
            let world = TestWorld()
            let trash = HeldTrash()
            defer { trash.letGo() }
            world.services.operations = FileOperations(trash: trash.trasher(world.trash.trasher))
            let records = FilingRecords.inMemory()
            world.services.useFiling(records)
            let scratch = try BrowserScratch()
            try scratch.makeFolder("Downloads")
            try scratch.makeFolder("Documents/Bills")
            let page = FilingViewController(services: world.services)
            page.loadViewIfNeeded()
            let downloads = scratch.url.appendingPathComponent("Downloads")
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let operations = world.services.operations
            // Nothing under way: nothing is waited for, and Explorer quits at once.
            #expect(!FileWorkQuit.isNeeded(operations))
            await FileWorkQuit.finish(operations)
            #expect(FileWorkQuit.beforeQuitting(asking: nil, autopilot: nil, operations: operations) == nil)

            await records.proposals.add([
                Proposal(by: "test model", item: scratch.makeFile("Downloads/bill 1.pdf"), action: .move, to: bills, reason: "a bill"),
                Proposal(by: "test model", item: scratch.makeFile("Downloads/bill 2.pdf"), action: .move, to: bills, reason: "a bill"),
            ])
            await show(page)
            page.fileTicked(nil)
            // Under way from the press, with nothing moved yet. Quitting waits: when it goes on, the files are
            // where they belong, each change is on record and nothing waits to be decided.
            #expect(FileWorkQuit.isNeeded(operations) && names(in: bills).isEmpty)
            let wait = try #require(FileWorkQuit.beforeQuitting(asking: nil, autopilot: nil, operations: operations))
            await wait()
            #expect(!FileWorkQuit.isNeeded(operations))
            #expect(names(in: bills) == ["bill 1.pdf", "bill 2.pdf"])
            #expect(await records.changes.all().filter { $0.action == .move }.count == 2)
            #expect(await records.proposals.pending().isEmpty)
            await page.working?.value
            await page.loading?.value

            // A filing that does not end in time (here the Trash holds its first item): the patience is waited,
            // then the filing is told to end after the item it is moving and is given the grace; no longer.
            await records.proposals.add([
                Proposal(by: "test model", item: scratch.makeFile("Downloads/old copy.pdf"), action: .trash, reason: "a copy"),
                Proposal(by: "test model", item: scratch.makeFile("Downloads/bill 3.pdf"), action: .move, to: bills, reason: "a bill"),
            ])
            page.reload()
            await page.loading?.value
            #expect(page.fileButton.title == "File 2 Items")
            page.fileTicked(nil)
            #expect(await eventually { trash.isReached })
            let clock = Date()
            await FileWorkQuit.finish(operations, patience: .milliseconds(200), grace: .milliseconds(200))
            let waited = Date().timeIntervalSince(clock)
            #expect(waited >= 0.3 && waited < 20 && FileWorkQuit.isNeeded(operations))
            #expect(names(in: world.trash.folder).isEmpty)
            // When the item being moved has gone, the filing ends there: that item is on record and decided,
            // and the one it had not reached is as it was, its suggestion still waiting.
            trash.letGo()
            await FileWorkQuit.finish(operations)
            #expect(!FileWorkQuit.isNeeded(operations) && names(in: world.trash.folder) == ["old copy.pdf"])
            #expect(names(in: downloads) == ["bill 3.pdf"] && names(in: bills) == ["bill 1.pdf", "bill 2.pdf"])
            #expect(await records.changes.all().filter { $0.action == .trash }.count == 1)
            #expect(await records.proposals.pending().map { $0.itemURL.lastPathComponent } == ["bill 3.pdf"])
            await page.working?.value
            await page.loading?.value
            #expect(page.bannerLabel.stringValue == "Filed 1 item. 1 left as it was: “bill 3.pdf” was left as it is: Explorer was quitting.")
        }

        /// Put Back says what it did in the banner, with Undo, whatever the banner's button was for before; and a
        /// Put Back that could put nothing back says why, in the note. (The line went into the banner as it was:
        /// after a run it stood beside Show Record, and with Undo and nothing to take back the banner hides, so
        /// nothing was said at all.)
        @Test func aPutBackSaysWhatItDidWhateverTheBannerSaidBefore() async throws {
            let (_, page, scratch, records) = try setUp()
            let downloads = scratch.url.appendingPathComponent("Downloads")
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            await records.proposals.add([
                Proposal(by: "test model", item: scratch.makeFile("Downloads/invoice.pdf"), action: .move, to: bills, reason: "a bill"),
                Proposal(by: "test model", item: scratch.makeFile("Downloads/receipt.pdf"), action: .move, to: bills, reason: "a bill"),
            ])
            await show(page)
            page.fileTicked(nil)
            await page.working?.value
            page.setMode(.history)
            await page.loading?.value
            // (As after a run of the assistant: its line, with the button for its record.)
            page.showBannerMessage("Asked about 2 files.", action: .showRecord)
            func select(_ name: String) throws {
                let record = try #require(page.records.first { $0.action == .move && $0.toURL.lastPathComponent == name })
                let row = try #require(page.historyRows.firstIndex(of: .record(record.id)))
                page.historyTable.selectRowIndexes([row], byExtendingSelection: false)
            }
            try select("invoice.pdf")
            page.putBackSelected(nil)
            // At once: the banner says what is being done.
            #expect(page.bannerLabel.stringValue == "Putting 1 item back…" && !page.banner.isHidden && page.bannerUndo.isHidden)
            await page.working?.value
            #expect(names(in: downloads) == ["invoice.pdf"])
            #expect(page.bannerLabel.stringValue == "Put back 1 item." && !page.banner.isHidden)
            #expect(page.bannerUndo.title == "Undo" && !page.bannerUndo.isHidden && page.bannerUndo.isEnabled)
            #expect(page.noteLabel.stringValue.isEmpty)

            // The other is deleted behind the page's back: nothing is put back, and the note says why.
            try select("receipt.pdf")
            try FileManager.default.removeItem(at: bills.appendingPathComponent("receipt.pdf"))
            page.putBackSelected(nil)
            await page.working?.value
            #expect(page.banner.isHidden && page.noteLabel.stringValue == "1 left: “receipt.pdf” is no longer there.")
        }

        /// A suggestion File could not carry out (its file is locked) stays on the page as it was. It does not count
        /// against the page's size: counted, it kept a group that did not fit beside it off the page for good,
        /// until it was declined.
        @Test func whatAFilingLeftAsItWasDoesNotKeepTheNextGroupOffThePage() async throws {
            let (_, page, scratch, records) = try setUp()
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let letters = scratch.url.appendingPathComponent("Documents/Letters")
            let held = scratch.makeFile("Downloads/held letter.pdf")
            #expect(chflags(held.path, UInt32(UF_IMMUTABLE)) == 0)
            defer { _ = chflags(held.path, 0) }
            var made = [Proposal(by: "test model", item: held, action: .move, to: letters, reason: "a letter")]
            for number in 1...25 {
                made.append(Proposal(by: "test model", item: scratch.makeFile("Downloads/bill \(number).pdf"), action: .move, to: bills, reason: "a bill"))
            }
            await records.proposals.add(made)
            await show(page)
            // The letter came first and is a page with nothing beside it: the 25 bills are more than fit with it.
            #expect(page.page.count == 1 && page.tickedProposals().count == 1)
            page.fileTicked(nil)
            await page.working?.value
            await page.loading?.value
            // The letter could not be moved and waits as it was; the bills are on the page with it now.
            #expect(FileManager.default.fileExists(atPath: held.path))
            #expect(page.leftAsTheyWere.count == 1 && page.page.count == 26)
            #expect(await records.proposals.pending().count == 26)
        }

        @Test func aFolderHeadingShowsItsNameAndItsWholePath() async throws {
            let (_, page, scratch, records) = try setUp()
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let trips = scratch.url.appendingPathComponent("Documents/Trips")
            await records.proposals.add([
                Proposal(by: "test model", item: scratch.makeFile("Downloads/invoice.pdf"), action: .move, to: bills, reason: "a bill"),
                Proposal(by: "test model", item: scratch.makeFile("Downloads/ticket.pdf"), action: .move, to: trips, reason: "a trip"),
            ])
            await show(page)
            func labels(_ view: NSView) -> [String] {
                ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(labels)
            }
            func headingLabels(_ folder: URL) throws -> [String] {
                let row = try #require(page.reviewRows.firstIndex { row in
                    if case .group(let group) = row, case .move(let to) = group.kind { return to.standardized.path == folder.standardized.path }
                    return false
                })
                return labels(try #require(page.tableView(page.reviewTable, viewFor: nil, row: row)))
            }
            let kept = try headingLabels(bills)
            #expect(kept == ["Bills", Paths.display(bills.standardized.path), "· 1 item"])
            #expect(kept[1].hasSuffix("/Documents/Bills"))
            let made = try headingLabels(trips)
            #expect(made == ["Trips", "New Folder", Paths.display(trips.standardized.path), "· 1 item"])
            #expect(made[2].hasSuffix("/Documents/Trips"))
        }

        /// What is left where it is is not what the page is opened for: its group shows its heading and how
        /// many files it holds, and lists them only when its triangle is clicked, or while a search is
        /// narrowing the page (a file found there must be seen).
        @Test func whatIsLeftWhereItIsStaysClosedUntilAsked() async throws {
            let (_, page, scratch, records) = try setUp()
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let invoice = scratch.makeFile("Downloads/invoice.pdf")
            let notes = scratch.makeFile("Downloads/notes.txt")
            let jottings = scratch.makeFile("Downloads/jottings.txt")
            await records.proposals.add([
                Proposal(by: "test model", item: invoice, action: .move, to: bills, reason: "a bill"),
                Proposal(by: "test model", item: notes, action: .leave, reason: "can't tell"),
                Proposal(by: "test model", item: jottings, action: .leave, reason: "unclear"),
            ])
            await show(page)
            func leftGroup() -> (row: Int, group: FilingViewController.ReviewGroup)? {
                for (index, row) in page.reviewRows.enumerated() {
                    if case .group(let group) = row, group.kind == .leave { return (index, group) }
                }
                return nil
            }
            func listed() -> [String] {
                page.reviewRows.compactMap { row -> String? in
                    if case .proposal(let id) = row { return page.proposals.first { $0.id == id }?.itemURL.lastPathComponent }
                    return nil
                }
            }
            func triangle() throws -> NSButton {
                let row = try #require(leftGroup()?.row)
                let view = try #require(page.tableView(page.reviewTable, viewFor: nil, row: row))
                func find(_ view: NSView) -> NSButton? {
                    if let button = view as? NSButton, button.identifier == FilingViewController.leftTriangleIdentifier { return button }
                    return view.subviews.lazy.compactMap(find).first
                }
                return try #require(find(view))
            }
            // Closed to begin with: the heading is the last row, it counts both files, and neither is listed.
            #expect(!page.showsLeft)
            #expect(leftGroup()?.group.ids.count == 2)
            #expect(leftGroup()?.row == page.reviewRows.count - 1)
            #expect(listed() == ["invoice.pdf"])
            #expect(try triangle().state == .off && !triangle().isHidden)
            #expect(page.reviewTable.numberOfRows == page.reviewRows.count)
            // What can be filed is as before.
            #expect(page.fileButton.title == "File 1 Item")

            // The triangle opens it, and closes it again.
            try triangle().performClick(nil)
            #expect(page.showsLeft)
            #expect(listed() == ["invoice.pdf", "jottings.txt", "notes.txt"])
            #expect(try triangle().state == .on)
            try triangle().performClick(nil)
            #expect(!page.showsLeft)
            #expect(listed() == ["invoice.pdf"])

            // A search that finds a file among what stays shows it, closed or not; cleared, the group is
            // closed as it was left.
            page.searchField.stringValue = "jottings"
            page.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: page.searchField))
            #expect(listed() == ["jottings.txt"])
            #expect(page.isShowingLeft && !page.showsLeft)
            page.searchField.stringValue = ""
            page.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: page.searchField))
            #expect(listed() == ["invoice.pdf"])
        }

        @Test func suggestionsAreGroupedByWhereTheyGoAndFiledAsOneStep() async throws {
            let (world, page, scratch, records) = try setUp()
            let downloads = scratch.url.appendingPathComponent("Downloads")
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let taxes = scratch.url.appendingPathComponent("Documents/Taxes")
            let invoice = scratch.makeFile("Downloads/invoice.pdf")
            let receipt = scratch.makeFile("Downloads/receipt.pdf")
            let photo = scratch.makeFile("Downloads/photo.jpg")
            let setup = scratch.makeFile("Downloads/Setup.dmg")
            let notes = scratch.makeFile("Downloads/notes.txt")
            await records.proposals.add([
                Proposal(by: "test model", item: invoice, action: .move, to: bills, reason: "a bill like the others"),
                Proposal(by: "test model", item: receipt, action: .move, to: taxes, reason: "tax receipt"),
                Proposal(by: "test model", item: photo, action: .move, to: bills, reason: "wrong, as it happens"),
                Proposal(by: "test model", item: setup, action: .trash, reason: "installer, already installed"),
                Proposal(by: "test model", item: notes, action: .leave, reason: "can't tell"),
            ])
            await show(page)
            #expect(page.mode == .review)
            // Groups: the existing folder, the new one, then the Trash and what is left.
            let groups = page.reviewRows.compactMap { row -> FilingViewController.ReviewGroup? in
                if case .group(let group) = row { return group }
                return nil
            }
            #expect(groups.map(\.isNew) == [false, true, false, false])
            #expect(groups.map(\.ids.count) == [2, 1, 1, 1])
            #expect(groups.last?.kind == .leave)
            // Everything that can be filed is ticked to begin with; leave rows are not.
            #expect(page.tickedProposals().count == 4)
            #expect(page.fileButton.title == "File 4 Items")
            #expect(page.footLabel.stringValue.contains("4 of 4 ticked") && page.footLabel.stringValue.contains("1 new folder"))
            // The bar at the foot has one button, File. Suggestions that are not filed simply wait: no button is
            // needed to leave them, and none takes the page to History.
            let footButtons = page.bottomBar.subviews.compactMap { $0 as? NSButton }
            #expect(footButtons.map(\.title) == ["File 4 Items"])
            #expect(page.mode == .review)

            // The photo is unticked: it stays, and is not suggested again.
            let photoID = try #require(page.proposals.first { $0.itemURL.lastPathComponent == "photo.jpg" }?.id)
            page.setTicked([photoID], false)
            #expect(page.fileButton.title == "File 3 Items")
            page.fileTicked(nil)
            await page.working?.value
            #expect(names(in: bills) == ["invoice.pdf"])
            #expect(names(in: taxes) == ["receipt.pdf"])
            #expect(names(in: downloads) == ["photo.jpg", "notes.txt"])
            #expect(names(in: world.trash.folder) == ["Setup.dmg"])
            #expect(page.bannerLabel.stringValue.hasPrefix("Filed 3 items. Made 1 new folder."))
            #expect(!page.banner.isHidden && page.canUndoLastFiling)
            let decided = await records.proposals.all()
            #expect(decided.first { $0.proposal.id == photoID }?.decided?.decision == .declined)
            #expect(await records.proposals.pending().isEmpty)
            // Suggested again, it stays where it is, with what was suggested.
            let declinedAgain = await records.proposals.add([Proposal(by: "test model", item: photo, action: .move, to: bills, reason: "again")])
            #expect(declinedAgain.map(\.action) == [.leave] && declinedAgain[0].declined?.to == bills.standardized.path)

            // The record has every change, with its reason.
            let changes = await records.changes.all()
            #expect(changes.map(\.action) == [.newFolder, .move, .move, .trash])
            #expect(changes.compactMap(\.reason) == ["a bill like the others", "tax receipt", "installer, already installed"])

            // The banner's Undo takes the filing back, the new folder too.
            page.undoLastFiling(nil)
            await world.operations.idle()
            #expect(names(in: downloads) == ["invoice.pdf", "receipt.pdf", "photo.jpg", "Setup.dmg", "notes.txt"])
            #expect(!FileManager.default.fileExists(atPath: taxes.path))
        }

        @Test func anUntickHoldsOnTheNextPageAndTheSameSuggestionAgainIsLeftWhereItIs() async throws {
            let (world, page, scratch, records) = try setUp()
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let invoice = scratch.makeFile("Downloads/invoice.pdf")
            let photo = scratch.makeFile("Downloads/photo.jpg")
            await records.proposals.add([
                Proposal(by: "test model", item: invoice, action: .move, to: bills, reason: "a bill"),
                Proposal(by: "test model", item: photo, action: .move, to: bills, reason: "wrong, as it happens"),
            ])
            await show(page)
            let photoID = try #require(page.proposals.first { $0.itemURL.lastPathComponent == "photo.jpg" }?.id)
            page.setTicked([photoID], false)
            await page.marking?.value
            // The page is made anew each time it is shown: the photo stays unticked.
            func newPage() async -> FilingViewController {
                let fresh = FilingViewController(services: world.services)
                fresh.loadViewIfNeeded()
                await show(fresh)
                return fresh
            }
            var next = await newPage()
            #expect(next.tickedProposals().map(\.itemURL.lastPathComponent) == ["invoice.pdf"])

            // Ticked and unticked again on that page, then suggested again by a run before anything was filed: it
            // is with what stays where it is, and says where it was to go.
            next.setTicked([photoID], true)
            next.setTicked([photoID], false)
            await next.marking?.value
            await records.proposals.add([Proposal(by: "test model", item: photo, action: .move, to: bills, reason: "a bill?")])
            next = await newPage()
            let left = try #require(next.proposals.first { $0.itemURL.lastPathComponent == "photo.jpg" })
            #expect(left.action == .leave && left.declined?.to == bills.standardized.path)
            #expect(next.tickedProposals().map(\.itemURL.lastPathComponent) == ["invoice.pdf"])
            next.setShowsLeft(true)
            let row = try #require(next.reviewRows.firstIndex { if case .proposal(let id) = $0 { return id == left.id }; return false })
            let why = try #require(next.reviewTable.tableColumns.first { $0.identifier.rawValue == "why" })
            let cell = next.tableView(next.reviewTable, viewFor: why, row: row) as? NSTableCellView
            #expect(cell?.textField?.stringValue == "Unticked before: Bills · a bill?")
            #expect(next.fileButton.title == "File 1 Item")
        }

        @Test func aSuggestionForAnItemThatChangedSinceIsNeverFiled() async throws {
            let (_, page, scratch, records) = try setUp()
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let draft = scratch.makeFile("Downloads/draft.pdf")
            await records.proposals.add([Proposal(by: "test model", item: draft, action: .move, to: bills, reason: "a bill")])
            // Saved over since (a new file at the same place).
            try FileManager.default.removeItem(at: draft)
            scratch.makeFile("Downloads/draft.pdf", contents: "rewritten")
            await show(page)
            #expect(page.tickedProposals().isEmpty)
            #expect(!page.fileButton.isEnabled)
            #expect(names(in: bills).isEmpty)
        }

        @Test func historyShowsEachChangeAndPutsBackOneOrAWholeFiling() async throws {
            let (world, page, scratch, _) = try setUp()
            let downloads = scratch.url.appendingPathComponent("Downloads")
            let reports = scratch.url.appendingPathComponent("Documents/Reports")
            let first = scratch.makeFile("Downloads/q1.pdf")
            let second = scratch.makeFile("Downloads/q2.pdf")
            _ = await world.operations.file([
                .init(item: first, kind: .move(into: reports, name: nil), reason: "quarterly report"),
                .init(item: second, kind: .move(into: reports, name: nil), reason: "quarterly report"),
            ])
            await world.operations.idle()
            page.setMode(.history)
            await show(page)
            #expect(page.historyRows.first == .day("Today"))
            #expect(page.records.count == 3)
            let moves = page.records.filter { $0.action == .move }
            #expect(moves.allSatisfy { FilingViewController.now(page.whereabouts[$0.id], record: $0) == "Still there" })
            // An item that cannot be found any more (deleted, or its Trash emptied) is said in one word.
            #expect(try FilingViewController.now(.gone, record: #require(moves.first)) == "Gone")

            // Put Back one: it goes back to Downloads, written down as a change of its own.
            let q1 = try #require(moves.first { $0.toURL.lastPathComponent == "q1.pdf" })
            let row = try #require(page.historyRows.firstIndex(of: .record(q1.id)))
            page.historyTable.selectRowIndexes([row], byExtendingSelection: false)
            #expect(page.putBackButton.isEnabled)
            // Put Back All says how many items were filed together with it, and the right-click menu has the same
            // words, with Show in Enclosing Folder and Get Info (which have no button).
            #expect(page.putBackAllButton.isEnabled && page.putBackAllButton.title == "Put Back All 2")
            let menu = try #require(page.historyTable.onMenu?() ?? nil)
            #expect(Self.titles(menu) == ["Show in Enclosing Folder", "Put Back", "Put Back All 2", "-", "Get Info"])
            #expect(menu.items.filter { !$0.isSeparatorItem && $0.isEnabled }.count == 4)
            page.putBackSelected(nil)
            await page.working?.value
            #expect(names(in: downloads) == ["q1.pdf"])
            #expect(page.records.count == 4)
            #expect(page.records.first?.reason?.hasPrefix("Put back") == true)

            // Put Back All for the rest: q2 back, and the folder the filing made goes to the Trash. Only q2 is
            // left to put back, so the button has no number; it still does more than Put Back (the folder).
            let q2 = try #require(page.records.first { $0.action == .move && $0.toURL.lastPathComponent == "q2.pdf" && $0.reason == "quarterly report" })
            let other = try #require(page.historyRows.firstIndex(of: .record(q2.id)))
            page.historyTable.selectRowIndexes([other], byExtendingSelection: false)
            #expect(page.putBackAllButton.isEnabled && page.putBackAllButton.title == "Put Back All")
            page.putBackAll(nil)
            await page.working?.value
            #expect(names(in: downloads) == ["q1.pdf", "q2.pdf"])
            #expect(!FileManager.default.fileExists(atPath: reports.path))
            #expect(names(in: world.trash.folder) == ["Reports"])
        }

        @Test func withoutRecordsThePageSaysSoAndTheSidebarHasNoRow() async throws {
            let world = TestWorld()
            let page = FilingViewController(services: world.services)
            page.loadViewIfNeeded()
            page.show(.filing, selecting: [])
            #expect(page.messageLabel.stringValue == FilingViewController.Wording.noRecords)
            #expect(!page.modeControl.isEnabled)
            let snapshot = SidebarSnapshot(sections: [SidebarSection(kind: .top, title: "Favorites", items: [
                SidebarItem(id: "recents", title: "Recents", kind: .recents),
            ])])
            #expect(SidebarViewController.withFiling(snapshot, shown: false) == snapshot)
            let shown = SidebarViewController.withFiling(snapshot, shown: true)
            #expect(shown.sections[0].items.map(\.title) == ["Recents", "Filing"])
        }
    
        /// A model that answers every request with the same list, and counts the requests.
        nonisolated final class PageModel: FilingModel, @unchecked Sendable {
            let name = "gpt-6.2-sol"
            let price: (input: Double, cached: Double, output: Double)? = (2.0, 0.1, 10.0)
            let files: [[String: String]]
            var asked = 0
            init(_ files: [[String: String]]) { self.files = files }
            func answer(_ request: String, schema: Data) async throws -> FilingReply {
                asked += 1
                let text = String(decoding: try JSONSerialization.data(withJSONObject: ["files": files]), as: UTF8.self)
                return FilingReply(text: text, model: name, inputTokens: 20_000, cachedTokens: 0, outputTokens: 2_000)
            }
        }

        private func asking(_ scratch: BrowserScratch, model: PageModel, key: String?) -> FilingRecords {
            var records = FilingRecords.inMemory()
            records.asking = FilingAsking(home: scratch.url, reading: .bytes, runs: FilingRunStore(folder: scratch.url.appendingPathComponent("Library/Runs")),
                                          setup: .inMemory(key: key), model: { _ in model })
            return records
        }

        @Test func suggestPlacesAsksTheModelAndItsSuggestionsWaitInToReview() async throws {
            let world = TestWorld()
            let scratch = try BrowserScratch()
            try scratch.makeFolder("Downloads")
            let bills = try scratch.makeFolder("Documents/Bills")
            scratch.makeFile("Documents/Bills/Gas bill.pdf", contents: "Gas bill for October")
            scratch.makeFile("Downloads/Water bill.pdf", contents: "Water bill for November")
            scratch.makeFile("Downloads/jottings.txt", contents: "some jottings")
            let model = PageModel([["file": "Downloads/Water bill.pdf", "action": "move", "to": "Documents/Bills", "reason": "A household bill"],
                                   ["file": "Downloads/jottings.txt", "action": "leave", "to": "", "reason": "Unclear"]])
            world.services.useFiling(asking(scratch, model: model, key: "sk-test"))
            let page = FilingViewController(services: world.services)
            page.loadViewIfNeeded()
            await show(page)
            #expect(!page.suggestButton.isHidden && page.suggestButton.isEnabled)
            #expect(page.messageLabel.stringValue == FilingViewController.Wording.nothingToReviewAsk)

            page.startSuggesting()
            #expect(!page.progressBar.isHidden && !page.stopButton.isHidden && !page.suggestButton.isEnabled)
            // While it asks, the line under the switch, the progress bar and Stop are side by side inside the page,
            // in a wide page and in a narrow one (the line gives way, not the bar or Stop).
            for width in [900.0, 380.0] {
                page.view.frame = NSRect(x: 0, y: 0, width: width, height: 500)
                page.view.layoutSubtreeIfNeeded()
                #expect(page.infoLabel.frame.width > 0 && page.progressBar.frame.minX >= page.infoLabel.frame.maxX)
                #expect(page.progressBar.frame.width == 140 && page.stopButton.frame.minX >= page.progressBar.frame.maxX)
                #expect(page.stopButton.frame.maxX <= width - 16)
            }
            await page.suggesting?.value
            #expect(model.asked == 1)
            #expect(page.proposals.count == 2)
            let bill = try #require(page.proposals.first { $0.action == .move })
            #expect(bill.to == bills.standardized.path && bill.by == "gpt-6.2-sol")
            #expect(page.ticked == [bill.id])
            #expect(page.bannerLabel.stringValue.hasPrefix("Suggested places for 1 of 2 files; 1 best left where it is. gpt-6.2-sol"))
            #expect(page.bannerAction == .showRecord && !page.banner.isHidden)
            #expect(page.bannerUndo.title == "Show Record" && page.bannerUndo.isEnabled)
            let file = try #require(page.lastRunFile)
            #expect(FileManager.default.fileExists(atPath: file.path))
            #expect(page.progressBar.isHidden && page.stopButton.isHidden && page.suggestButton.isEnabled)
            // Nothing moved.
            #expect(names(in: scratch.url.appendingPathComponent("Downloads")) == ["Water bill.pdf", "jottings.txt"])
        }

        @Test func withNothingTickedDoneLeavesEverythingWhereItIsAndClearsTheSuggestions() async throws {
            let (world, page, scratch, records) = try setUp()
            let downloads = scratch.url.appendingPathComponent("Downloads")
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let invoice = scratch.makeFile("Downloads/invoice.pdf")
            let scan = scratch.makeFile("Downloads/scan.pdf")
            let notes = scratch.makeFile("Downloads/notes.txt")
            await records.proposals.add([
                Proposal(by: "test", item: invoice, action: .move, to: bills, reason: "An invoice"),
                Proposal(by: "test", item: scan, action: .move, to: bills, reason: "A scan"),
                Proposal(by: "test", item: notes, action: .leave, reason: "Unclear"),
            ])
            await show(page)
            // Something is ticked: the button files it.
            #expect(page.fileButton.title == "File 2 Items" && page.fileButton.isEnabled)
            // Nothing is ticked: the button is Done and can be pressed.
            page.setTicked(page.proposals.map(\.id), false)
            #expect(page.tickedProposals().isEmpty)
            #expect(page.fileButton.title == "Done" && page.fileButton.isEnabled && !page.bottomBar.isHidden)
            page.fileTicked(nil)
            await page.working?.value
            // No file moved; nothing waits any more; the two that could have been filed are written down as declined.
            #expect(names(in: downloads) == ["invoice.pdf", "scan.pdf", "notes.txt"])
            #expect(names(in: bills).isEmpty && names(in: world.trash.folder).isEmpty)
            #expect(await records.proposals.pending().isEmpty)
            let decided = await records.proposals.all().compactMap { $0.decided?.decision }
            #expect(decided.filter { $0 == .declined }.count == 2 && decided.count == 3)
            #expect(page.proposals.isEmpty && page.bottomBar.isHidden)
            // Said on the line under Suggest Places: it needs no button.
            // (All three stay: the two unticked, and the one suggested to stay.)
            #expect(page.noteLabel.stringValue == "Left 3 items where they are." && page.banner.isHidden)
            #expect(world.operations.undoManager.canUndo == false)
        }

        /// The groups of To Review on the page shown: each folder's name (or "Trash") and how many it holds.
        private func pageGroups(_ page: FilingViewController) -> [String] {
            page.reviewRows.compactMap { row -> String? in
                guard case .group(let group) = row else { return nil }
                switch group.kind {
                case .move(let folder): return "\(folder.lastPathComponent) \(group.ids.count)"
                case .trash: return "Trash \(group.ids.count)"
                case .leave: return "Leave \(group.ids.count)"
                }
            }
        }

        /// Suggestions come a page at a time: whole groups, in the order their first suggestion came, up to twenty
        /// a page (a smaller group that fits is taken past one that does not). File files and declines only what is
        /// on the page; what waits for a later page is untouched, and comes next.
        @Test func aPageHoldsWholeGroupsUpToTwentyAndFileDecidesOnlyThatPage() async throws {
            let (_, page, scratch, records) = try setUp()
            let documents = scratch.url.appendingPathComponent("Documents")
            let bills = documents.appendingPathComponent("Bills")
            let taxes = documents.appendingPathComponent("Taxes")
            let garden = documents.appendingPathComponent("Garden")
            // Arriving mixed: twelve for Bills, nine for Taxes, four for Garden.
            var made: [Proposal] = []
            for number in 1...12 {
                made.append(Proposal(by: "test", item: scratch.makeFile("Downloads/bill \(number).pdf"), action: .move, to: bills, reason: "a bill"))
                if number <= 9 {
                    made.append(Proposal(by: "test", item: scratch.makeFile("Downloads/tax \(number).pdf"), action: .move, to: taxes, reason: "a tax form"))
                }
                if number <= 4 {
                    made.append(Proposal(by: "test", item: scratch.makeFile("Downloads/seed \(number).pdf"), action: .move, to: garden, reason: "seeds"))
                }
            }
            await records.proposals.add(made)
            await show(page)
            // Bills came first (12); Taxes (9) would make 21, so it waits; Garden (4) fits.
            #expect(pageGroups(page) == ["Bills 12", "Garden 4"])
            #expect(page.footLabel.stringValue.hasPrefix("16 of 16 ticked · 9 more after these"))
            #expect(page.fileButton.title == "File 16 Items")
            // The tab counts everything waiting, not only this page.
            #expect(page.modeControl.label(forSegment: 0) == "To Review  25")

            // One bill unticked: the page's fifteen are filed, that bill is declined, the tax forms still wait.
            let bill = try #require(page.proposals.first { $0.itemURL.lastPathComponent == "bill 1.pdf" })
            page.setTicked([bill.id], false)
            page.fileTicked(nil)
            await page.working?.value
            #expect(names(in: bills).count == 11 && names(in: garden).count == 4 && !FileManager.default.fileExists(atPath: taxes.path))
            let pending = await records.proposals.pending()
            #expect(pending.count == 9 && pending.allSatisfy { $0.toURL?.lastPathComponent == "Taxes" })
            let decided = await records.proposals.all().first { $0.proposal.id == bill.id }?.decided?.decision
            #expect(decided == .declined)
            // The next page: the tax forms, nothing after them.
            #expect(pageGroups(page) == ["Taxes 9"])
            #expect(page.footLabel.stringValue.hasPrefix("9 of 9 ticked") && !page.footLabel.stringValue.contains("more after"))
            #expect(page.fileButton.title == "File 9 Items")
        }

        /// Waits for what the page shows to come true: an undo or a redo reaches the page through the records.
        private func eventually(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<250 {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return condition()
        }

        /// Undo takes a filing back and To Review with it: the page that was filed is shown again, as it was before
        /// File (the box left unticked is still unticked), on this page and on one made anew. Redo files it again.
        @Test func anUndoneFilingPutsItsPageBackAndARedoFilesItAgain() async throws {
            let (world, page, scratch, records) = try setUp()
            let downloads = scratch.url.appendingPathComponent("Downloads")
            let documents = scratch.url.appendingPathComponent("Documents")
            let bills = documents.appendingPathComponent("Bills")
            let taxes = documents.appendingPathComponent("Taxes")
            let garden = documents.appendingPathComponent("Garden")
            var made: [Proposal] = []
            for number in 1...12 {
                made.append(Proposal(by: "test", item: scratch.makeFile("Downloads/bill \(number).pdf"), action: .move, to: bills, reason: "a bill"))
                if number <= 9 {
                    made.append(Proposal(by: "test", item: scratch.makeFile("Downloads/tax \(number).pdf"), action: .move, to: taxes, reason: "a tax form"))
                }
                if number <= 4 {
                    made.append(Proposal(by: "test", item: scratch.makeFile("Downloads/seed \(number).pdf"), action: .move, to: garden, reason: "seeds"))
                }
            }
            await records.proposals.add(made)
            await show(page)
            #expect(pageGroups(page) == ["Bills 12", "Garden 4"])
            let bill = try #require(page.proposals.first { $0.itemURL.lastPathComponent == "bill 1.pdf" })
            page.setTicked([bill.id], false)
            await page.marking?.value
            page.fileTicked(nil)
            await page.working?.value
            #expect(pageGroups(page) == ["Taxes 9"] && names(in: bills).count == 11)

            // Undone: the files are back where they were, and so is the page that was filed.
            page.undoLastFiling(nil)
            await world.operations.idle()
            #expect(await eventually { pageGroups(page) == ["Bills 12", "Garden 4"] })
            #expect(names(in: bills).isEmpty && names(in: downloads).count == 25)
            #expect(page.footLabel.stringValue.hasPrefix("15 of 16 ticked · 9 more after these"))
            #expect(page.fileButton.title == "File 15 Items")
            let fresh = FilingViewController(services: world.services)
            fresh.loadViewIfNeeded()
            await show(fresh)
            #expect(pageGroups(fresh) == ["Bills 12", "Garden 4"] && fresh.fileButton.title == "File 15 Items")

            // Redone: filed again as it was, the unticked bill declined again, and the next page is the tax forms.
            world.operations.undoManager.redo()
            await world.operations.idle()
            #expect(await eventually { pageGroups(page) == ["Taxes 9"] })
            #expect(names(in: bills).count == 11 && names(in: garden).count == 4)
            #expect(await records.proposals.all().first { $0.proposal.id == bill.id }?.decided?.decision == .declined)
        }

        /// A filed item put back from History was not wanted there: it waits under what stays where it is, saying
        /// where it was put back from, and the suggestion is not made again. Undoing the Put Back files it again.
        @Test func aFiledItemPutBackWaitsUnderLeaveAndItsUndoFilesItAgain() async throws {
            let (world, page, scratch, records) = try setUp()
            let downloads = scratch.url.appendingPathComponent("Downloads")
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let invoice = scratch.makeFile("Downloads/invoice.pdf")
            await records.proposals.add([Proposal(by: "test model", item: invoice, action: .move, to: bills, reason: "a bill like the others")])
            await show(page)
            page.fileTicked(nil)
            await page.working?.value
            #expect(names(in: bills) == ["invoice.pdf"])

            page.setMode(.history)
            #expect(await eventually { page.records.contains { $0.action == .move && $0.proposal != nil } })
            let move = try #require(page.records.first { $0.action == .move && $0.proposal != nil })
            let row = try #require(page.historyRows.firstIndex(of: .record(move.id)))
            page.historyTable.selectRowIndexes([row], byExtendingSelection: false)
            page.putBackSelected(nil)
            await page.working?.value
            #expect(names(in: downloads) == ["invoice.pdf"] && names(in: bills).isEmpty)

            page.setMode(.review)
            #expect(await eventually { pageGroups(page) == ["Leave 1"] })
            page.setShowsLeft(true)
            let left = try #require(page.proposals.first)
            #expect(left.action == .leave && left.itemURL.lastPathComponent == "invoice.pdf")
            let index = try #require(page.reviewRows.firstIndex { if case .proposal(let id) = $0 { return id == left.id }; return false })
            let why = try #require(page.reviewTable.tableColumns.first { $0.identifier.rawValue == "why" })
            let cell = page.tableView(page.reviewTable, viewFor: why, row: index) as? NSTableCellView
            #expect(cell?.textField?.stringValue == "Put back from Bills · a bill like the others")

            // Put back from the Trash, it says so in the Mac's word.
            #expect(FilingViewController.turnedDown(Proposal.Declined(action: .trash, to: nil, putBack: "/Volumes/Garden/.Trashes/501")) == "Put back from Trash")

            // The banner's Undo takes the Put Back back: filed again, and nothing waits.
            page.undoLastFiling(nil)
            await world.operations.idle()
            #expect(await eventually { page.proposals.isEmpty })
            #expect(names(in: bills) == ["invoice.pdf"] && names(in: downloads).isEmpty)
        }

        /// Three things a review found on the page. What is selected in History stays selected when the lists are
        /// laid out again (an arrival of a run under way took it away about once a second). The banner's Undo is
        /// for the page's own step, not for another that is called the same and was made since. And what a page
        /// decides is told to any other page showing the suggestions.
        @Test func historyKeepsItsSelectionAndTheBannersUndoIsForItsOwnStep() async throws {
            let (world, page, scratch, records) = try setUp()
            defer { withExtendedLifetime(world) {} }
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let one = scratch.makeFile("Downloads/one.pdf")
            let two = scratch.makeFile("Downloads/two.pdf")
            await records.proposals.add([Proposal(by: "test model", item: one, action: .move, to: bills, reason: "a bill"),
                                         Proposal(by: "test model", item: two, action: .move, to: bills, reason: "a bill")])
            await show(page)
            // Another page (of another window) hears of what this one decides. (With no queue named, the
            // listener is called where the word is given: on the main thread, as this test is.)
            nonisolated(unsafe) var heard = 0
            let listener = NotificationCenter.default.addObserver(forName: FilingAutopilot.proposalsChanged, object: records.proposals, queue: nil) { _ in heard += 1 }
            defer { NotificationCenter.default.removeObserver(listener) }
            page.fileTicked(nil)
            await page.working?.value
            #expect(heard >= 1)
            #expect(page.canUndoLastFiling)

            // History: a change selected stays selected when the page reads the records again.
            page.setMode(.history)
            #expect(await eventually { page.records.count == 2 })
            let row = try #require(page.historyRows.firstIndex { if case .record = $0 { return true }; return false })
            let chosen = page.historyRows[row]
            page.historyTable.selectRowIndexes([row], byExtendingSelection: false)
            page.reload()
            await page.loading?.value
            #expect(page.historyTable.selectedRowIndexes.map { page.historyRows[$0] } == [chosen])
            page.showArrivals()
            await page.loading?.value
            #expect(page.historyTable.selectedRowIndexes.map { page.historyRows[$0] } == [chosen])

            // Another step called the same is made elsewhere: the banner's Undo is not for that one.
            let stepName = world.operations.undoManager.undoActionName
            let three = scratch.makeFile("Downloads/three.pdf")
            let four = scratch.makeFile("Downloads/four.pdf")
            _ = await world.operations.file([.init(item: three, kind: .move(into: bills, name: nil)), .init(item: four, kind: .move(into: bills, name: nil))],
                                            actionName: stepName)
            #expect(world.operations.undoManager.undoActionName == stepName)
            #expect(!page.canUndoLastFiling)
            // That step undone from the Edit menu, the page's own is next again: but whether it is cannot be told
            // any more, so the banner leaves it to the Edit menu.
            world.operations.undoManager.undo()
            await world.operations.idle()
            #expect(!page.canUndoLastFiling)
        }

        /// A Put Back undone from the Edit menu (not with the page's own button): the page hears of it, and the
        /// item it listed under Leave Where They Are is gone from it. (The undo brings no suggestion back, and the
        /// page was told only when one did.)
        @Test func aPutBackUndoneFromTheEditMenuIsSeenOnThePage() async throws {
            let (world, page, scratch, records) = try setUp()
            let downloads = scratch.url.appendingPathComponent("Downloads")
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let invoice = scratch.makeFile("Downloads/invoice.pdf")
            await records.proposals.add([Proposal(by: "test model", item: invoice, action: .move, to: bills, reason: "a bill like the others")])
            await show(page)
            page.fileTicked(nil)
            await page.working?.value
            page.setMode(.history)
            #expect(await eventually { page.records.contains { $0.action == .move && $0.proposal != nil } })
            let move = try #require(page.records.first { $0.action == .move && $0.proposal != nil })
            let row = try #require(page.historyRows.firstIndex(of: .record(move.id)))
            page.historyTable.selectRowIndexes([row], byExtendingSelection: false)
            page.putBackSelected(nil)
            await page.working?.value
            page.setMode(.review)
            #expect(await eventually { pageGroups(page) == ["Leave 1"] })

            world.operations.undoManager.undo()
            await world.operations.idle()
            #expect(await eventually { page.proposals.isEmpty })
            #expect(names(in: bills) == ["invoice.pdf"] && names(in: downloads).isEmpty)
            #expect(await records.proposals.pending().isEmpty)
        }

        /// An item the Trash would not take is as it was: its suggestion goes on waiting, and the page says what
        /// happened. (It was written down as out of date, like an item that is gone, and nothing was said: with
        /// nothing moved there is no banner.) An item that is gone is out of date, as before.
        @Test func anItemThatCouldNotBeMovedKeepsItsSuggestionAndThePageSaysSo() async throws {
            let (world, page, scratch, records) = try setUp()
            defer { withExtendedLifetime(world) {} }
            let downloads = scratch.url.appendingPathComponent("Downloads")
            let old = scratch.makeFile("Downloads/old installer.dmg")
            await records.proposals.add([Proposal(by: "test model", item: old, action: .trash, reason: "an old installer")])
            await show(page)
            // Nothing can be taken out of the folder: the Trash cannot take the file.
            #expect(chmod(downloads.path, 0o555) == 0)
            defer { chmod(downloads.path, 0o755) }
            let said = "1 left as it was: “old installer.dmg” could not be moved to the Trash."

            // Move to Trash from the menu or with Command-Delete.
            page.reviewTable.selectRowIndexes([try row(of: page, file: "old installer.dmg")], byExtendingSelection: false)
            page.trashSelected(nil)
            await page.working?.value
            #expect(names(in: downloads) == ["old installer.dmg"] && names(in: world.trash.folder).isEmpty)
            #expect(await records.proposals.pending().count == 1 && page.proposals.count == 1)
            #expect(page.banner.isHidden && page.noteLabel.stringValue == said)

            // File, with its box ticked.
            page.showBannerMessage("")
            #expect(page.tickedProposals().count == 1)
            page.fileTicked(nil)
            await page.working?.value
            #expect(names(in: downloads) == ["old installer.dmg"])
            #expect(await records.proposals.pending().count == 1 && page.proposals.count == 1)
            #expect(page.banner.isHidden && page.noteLabel.stringValue == said)

            // Gone in the meantime: that suggestion is out of date.
            #expect(chmod(downloads.path, 0o755) == 0)
            try FileManager.default.removeItem(at: old)
            page.fileTicked(nil)
            await page.working?.value
            #expect(await records.proposals.pending().isEmpty)
        }

        /// What comes out of one loose folder is on one page, with every group its items go to, and so is a group
        /// larger than a page. Suggestions that arrive while a page is shown join its groups and fill its room, but
        /// never take a row away from it; what does not fit waits.
        @Test func groupsAreNeverSplitAndArrivalsFillThePageWithoutTakingRowsAway() async throws {
            let (_, page, scratch, records) = try setUp()
            let documents = scratch.url.appendingPathComponent("Documents")
            let bills = documents.appendingPathComponent("Bills")
            let travel = documents.appendingPathComponent("Travel")
            let garden = documents.appendingPathComponent("Garden")
            // A trip's folder, split up: its map to Travel, its receipt to Bills. A bill of its own goes to Bills too.
            let trip = try scratch.makeFolder("Downloads/Lisbon trip")
            var map = Proposal(by: "test", item: scratch.makeFile("Downloads/Lisbon trip/Map.pdf"), action: .move, to: travel, reason: "a map")
            map.inside = trip.standardized.path
            let loose = Proposal(by: "test", item: scratch.makeFile("Downloads/water bill.pdf"), action: .move, to: bills, reason: "a bill")
            var receipt = Proposal(by: "test", item: scratch.makeFile("Downloads/Lisbon trip/Receipt.pdf"), action: .move, to: bills, reason: "a receipt")
            receipt.inside = trip.standardized.path
            await records.proposals.add([map, loose])
            await show(page)
            #expect(pageGroups(page) == ["Bills 1", "Travel 1"])

            // Arriving now: the trip's receipt (its folder is on the page), a big group for Garden that cannot fit,
            // and Trash for one file, which can.
            var arriving = [receipt]
            for number in 1...25 {
                arriving.append(Proposal(by: "test", item: scratch.makeFile("Downloads/seed \(number).pdf"), action: .move, to: garden, reason: "seeds"))
            }
            arriving.append(Proposal(by: "test", item: scratch.makeFile("Downloads/copy.pdf"), action: .trash, reason: "an exact copy"))
            await records.proposals.add(arriving)
            page.reload()
            await page.loading?.value
            #expect(pageGroups(page) == ["Bills 2", "Travel 1", "Trash 1"])
            #expect(page.footLabel.stringValue.hasPrefix("4 of 4 ticked · 25 more after these"))

            // Filed, the next page is the whole Garden group, though it is more than a page holds.
            page.fileTicked(nil)
            await page.working?.value
            #expect(pageGroups(page) == ["Garden 25"])
            #expect(page.fileButton.title == "File 25 Items")
        }

        /// A row given another place stays on the page it is on, with its new group: sent to the Trash, it brings
        /// the Trash group onto this page with it, suggestions that were waiting for a later page included, so that
        /// the group is still shown on one page only.
        @Test func aRowGivenAnotherPlaceStaysOnItsPageWithItsNewGroup() async throws {
            let (_, page, scratch, records) = try setUp()
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            var made: [Proposal] = []
            for number in 1...12 {
                made.append(Proposal(by: "test", item: scratch.makeFile("Downloads/bill \(number).pdf"), action: .move, to: bills, reason: "a bill"))
            }
            for number in 1...9 {
                made.append(Proposal(by: "test", item: scratch.makeFile("Downloads/copy \(number).pdf"), action: .trash, reason: "an exact copy"))
            }
            await records.proposals.add(made)
            await show(page)
            // Twelve bills; the nine copies would make 21, so they wait.
            #expect(pageGroups(page) == ["Bills 12"])
            #expect(page.footLabel.stringValue.hasPrefix("12 of 12 ticked · 9 more after these"))

            let bill = try #require(page.proposals.first { $0.itemURL.lastPathComponent == "bill 3.pdf" })
            page.choose([bill.id], .trash)
            #expect(page.page.contains(bill.id))
            #expect(pageGroups(page) == ["Bills 11", "Trash 10"])
            #expect(page.fileButton.title == "File 21 Items" && !page.footLabel.stringValue.contains("more after"))
            _ = try row(of: page, file: "bill 3.pdf")
        }

        @Test func withoutAKeyNothingIsAsked() async throws {
            let world = TestWorld()
            let scratch = try BrowserScratch()
            try scratch.makeFolder("Downloads")
            scratch.makeFile("Downloads/a.pdf")
            let model = PageModel([])
            world.services.useFiling(asking(scratch, model: model, key: nil))
            let page = FilingViewController(services: world.services)
            page.loadViewIfNeeded()
            page.startSuggesting()
            #expect(page.suggesting == nil && model.asked == 0)
            #expect(page.noteLabel.stringValue == "Suggest Places needs credit or a key first." && page.banner.isHidden)
        }

        /// Answers only once it is let go, so that a test can do things while a run is under way.
        nonisolated final class WaitingModel: FilingModel, @unchecked Sendable {
            let name = "gpt-6.2-sol"
            let price: (input: Double, cached: Double, output: Double)? = (2.0, 0.1, 10.0)
            let files: [[String: String]]
            // The lock guards the three below.
            private let lock = NSLock()
            private var held: [CheckedContinuation<Void, Never>] = []
            private var open = false
            private var count = 0
            init(_ files: [[String: String]]) { self.files = files }

            var asked: Int {
                lock.lock(); defer { lock.unlock() }
                return count
            }

            func letGo() {
                lock.lock()
                open = true
                let waiting = held
                held = []
                lock.unlock()
                waiting.forEach { $0.resume() }
            }

            func answer(_ request: String, schema: Data) async throws -> FilingReply {
                await withCheckedContinuation { continuation in
                    lock.lock()
                    count += 1
                    let go = open
                    if !go { held.append(continuation) }
                    lock.unlock()
                    if go { continuation.resume() }
                }
                let text = String(decoding: try JSONSerialization.data(withJSONObject: ["files": files]), as: UTF8.self)
                return FilingReply(text: text, model: name, inputTokens: 20_000, cachedTokens: 0, outputTokens: 2_000)
            }
        }

        /// A home with one loose bill, the model that waits, and where the runs are kept.
        private func waitingRun() throws -> (TestWorld, BrowserScratch, WaitingModel, FilingRecords, URL) {
            let world = TestWorld()
            let scratch = try BrowserScratch()
            try scratch.makeFolder("Downloads")
            try scratch.makeFolder("Documents/Bills")
            scratch.makeFile("Documents/Bills/Gas bill.pdf", contents: "Gas bill for October")
            scratch.makeFile("Downloads/Water bill.pdf", contents: "Water bill for November")
            let model = WaitingModel([["file": "Downloads/Water bill.pdf", "action": "move", "to": "Documents/Bills", "reason": "A household bill"]])
            let runs = scratch.url.appendingPathComponent("Library/Runs")
            var records = FilingRecords.inMemory()
            records.asking = FilingAsking(home: scratch.url, reading: .bytes, runs: FilingRunStore(folder: runs), setup: .inMemory(key: "sk-test"),
                                          model: { _ in model })
            world.services.useFiling(records)
            return (world, scratch, model, records, runs)
        }

        @Test func aRunIsKeptAndTheGateGivenBackThoughThePageThatStartedItIsGone() async throws {
            // The scratch home lasts as long as it is held: it is named here so that it outlives the run.
            let (world, scratch, model, records, runs) = try waitingRun()
            defer { withExtendedLifetime(scratch) {} }
            let asking = try #require(records.asking)

            // A run is started on a page. While the model is still answering, the page goes: another place is shown
            // in its window, and the Filing page is made anew when it is shown again.
            var first: FilingViewController? = FilingViewController(services: world.services)
            first?.loadViewIfNeeded()
            await first?.loading?.value
            first?.show(.filing, selecting: [])
            await first?.loading?.value
            first?.startSuggesting()
            #expect(asking.runner.isRunning && asking.gate.isTaken)
            #expect(await HiddenWindows.waitUntil { model.asked == 1 })
            weak let gone = first
            first = nil
            #expect(await HiddenWindows.waitUntil { gone == nil })

            // The model answers with no page there: the run is kept all the same. Its suggestion waits, its record
            // is written, what it cost is counted, and the gate is given back.
            model.letGo()
            await asking.runner.finishing?.value
            #expect(await records.proposals.pending().count == 1)
            #expect(names(in: runs).count == 1)
            #expect(asking.money.spent() > 0)
            #expect(!asking.runner.isRunning && !asking.gate.isTaken)

            // The page shown next has the suggestion and says what the run did, once.
            let second = FilingViewController(services: world.services)
            second.loadViewIfNeeded()
            await show(second)
            #expect(second.proposals.count == 1 && second.suggesting == nil)
            #expect(second.bannerLabel.stringValue.hasPrefix("Suggested places for 1 of 1 file. gpt-6.2-sol"))
            #expect(second.bannerAction == .showRecord && !second.banner.isHidden)
            #expect(FileManager.default.fileExists(atPath: try #require(second.lastRunFile).path))
            #expect(second.suggestButton.isEnabled && second.progressBar.isHidden)
            let third = FilingViewController(services: world.services)
            third.loadViewIfNeeded()
            await show(third)
            #expect(third.proposals.count == 1 && third.bannerLabel.stringValue.isEmpty)

            // And the next run starts: nothing was left held.
            second.startSuggesting()
            #expect(asking.runner.isRunning)
            await second.suggesting?.value
            #expect(model.asked == 2 && !asking.gate.isTaken)
        }

        @Test func aPageShownWhileARunIsUnderWayShowsItAndCanStopIt() async throws {
            let (world, scratch, model, records, _) = try waitingRun()
            defer { withExtendedLifetime(scratch) {} }
            let asking = try #require(records.asking)
            var first: FilingViewController? = FilingViewController(services: world.services)
            first?.loadViewIfNeeded()
            first?.show(.filing, selecting: [])
            await first?.loading?.value
            first?.startSuggesting()
            #expect(await HiddenWindows.waitUntil { model.asked == 1 })
            first = nil

            // A page made while the run is under way shows it as its own would: the line, the bar, Stop, and no
            // second run.
            let second = FilingViewController(services: world.services)
            second.loadViewIfNeeded()
            await show(second)
            #expect(second.suggesting != nil)
            #expect(!second.progressBar.isHidden && !second.stopButton.isHidden && !second.suggestButton.isEnabled)
            #expect(second.infoLabel.stringValue == asking.runner.progress?.line && !second.infoLabel.stringValue.isEmpty)
            second.startSuggesting()
            #expect(model.asked == 1)

            // Stop from this page stops the run the other page started.
            second.stopSuggesting(nil)
            #expect(asking.runner.progress?.line == "Stopping…")
            #expect(await HiddenWindows.waitUntil { second.infoLabel.stringValue == "Stopping…" })
            model.letGo()
            await second.suggesting?.value
            #expect(second.suggesting == nil && !asking.runner.isRunning && !asking.gate.isTaken)
            #expect(second.progressBar.isHidden && second.stopButton.isHidden && second.suggestButton.isEnabled)
            #expect(!second.bannerLabel.stringValue.isEmpty && !second.banner.isHidden)
        }

        @Test func thePageOpensOnToReviewEvenWithNothingToReviewAndChangesInHistory() async throws {
            let (world, page, scratch, records) = try setUp()
            // A change is on record and nothing waits to be reviewed.
            let file = scratch.makeFile("Downloads/a.pdf")
            _ = await world.operations.file([.init(item: file, kind: .move(into: scratch.url.appendingPathComponent("Documents/Bills"), name: nil))])
            // The record is written just after the change is told.
            var waited = 0
            while await records.changes.all().isEmpty, waited < 200 {
                try await Task.sleep(for: .milliseconds(10))
                waited += 1
            }
            await show(page)
            #expect(!page.records.isEmpty && page.proposals.isEmpty)
            #expect(page.mode == .review && page.modeControl.selectedSegment == 0)
            #expect(page.messageLabel.stringValue == FilingViewController.Wording.nothingToReview && !page.messageLabel.isHidden)
            // Nothing to file: the bar at the foot, and the line along its top, are not there; nor are History's
            // buttons, which belong to its tab.
            #expect(page.bottomBar.isHidden)
            #expect(page.putBackButton.isHidden && page.putBackAllButton.isHidden)
            // History never has a bar at its foot: its buttons are in the row at the top, beside the switch, and
            // wait for a change to be selected.
            page.setMode(.history)
            page.render()
            #expect(page.bottomBar.isHidden)
            #expect(!page.putBackButton.isHidden && !page.putBackAllButton.isHidden)
            #expect(!page.putBackButton.isEnabled && !page.putBackAllButton.isEnabled)
            #expect(page.putBackButton.title == "Put Back" && page.putBackAllButton.title == "Put Back All")
            #expect(page.fileButton.superview === page.bottomBar && page.actionRow.views.contains(page.putBackButton))
            #expect(page.suggestButton.isHidden && page.optionsButton.isHidden)
            #expect(page.infoLabel.stringValue == "1 change · Put Back still works after a restart")
            let spy = ContentSpy()
            page.delegate = spy
            page.historyTable.selectRowIndexes([1], byExtendingSelection: false)
            #expect(page.infoLabel.stringValue == "1 change · 1 selected")
            // The one change of its move: Put Back All would do no more than Put Back, so it waits.
            #expect(page.putBackButton.isEnabled && !page.putBackAllButton.isEnabled && page.putBackAllButton.title == "Put Back All")
            // What is selected is the shown tab's: going back to To Review, the window is told the selection
            // changed (to nothing), so its path bar stops naming the change selected in History.
            #expect(page.selectedItems.map(\.name) == ["a.pdf"])
            let told = spy.selectionChanges
            page.setMode(.review)
            #expect(page.selectedItems.isEmpty && spy.selectionChanges == told + 1)
            page.setMode(.review)
            #expect(spy.selectionChanges == told + 1)
            page.setMode(.history)
            #expect(page.selectedItems.map(\.name) == ["a.pdf"] && spy.selectionChanges == told + 2)
            page.render()
            // With a suggestion waiting, To Review has the bar for filing it, and none of History's buttons.
            let other = scratch.makeFile("Downloads/b.pdf")
            await records.proposals.add([Proposal(by: "test model", item: other, action: .move, to: scratch.url.appendingPathComponent("Documents/Bills"), reason: "a bill")])
            page.setMode(.review)
            await show(page)
            #expect(!page.bottomBar.isHidden && page.fileButton.title == "File 1 Item")
            #expect(page.putBackButton.isHidden && page.putBackAllButton.isHidden)
        }

        /// What of the row's right-hand end is laid out in a page of that width, from the left.
        private func row(of page: FilingViewController, width: CGFloat) -> [String] {
            page.view.frame = NSRect(x: 0, y: 0, width: width, height: 500)
            page.view.layoutSubtreeIfNeeded()
            let names: [(NSView, String)] = [(page.putBackButton, "Put Back"), (page.putBackAllButton, "Put Back All"),
                                             (page.suggestButton, "Suggest Places"), (page.optionsButton, "options"), (page.searchField, "Filter")]
            let shown = names.filter { !$0.0.isHidden && $0.0.superview != nil && !page.actionRow.detachedViews.contains($0.0) }
            // What is laid out is whole: inside the row, which begins after the switch and ends 16 points from the
            // page's edge.
            #expect(shown.allSatisfy { $0.0.frame.minX >= 0 && $0.0.frame.maxX <= page.actionRow.bounds.width + 0.5 })
            #expect(page.actionRow.frame.minX == page.modeControl.frame.maxX + 12)
            #expect(width < 230 || page.actionRow.frame.maxX == width - 16)
            return shown.sorted { $0.0.frame.minX < $1.0.frame.minX }.map(\.1)
        }

        @Test func theTopRowShowsEachTabsOwnButtonsAndGivesWayInANarrowPage() async throws {
            // A page that can ask a model (so Suggest Places is there), with one change on record.
            let world = TestWorld()
            let scratch = try BrowserScratch()
            try scratch.makeFolder("Downloads")
            try scratch.makeFolder("Documents/Bills")
            let records = asking(scratch, model: PageModel([]), key: "sk-test")
            world.services.useFiling(records)
            let file = scratch.makeFile("Downloads/a.pdf")
            _ = await world.operations.file([.init(item: file, kind: .move(into: scratch.url.appendingPathComponent("Documents/Bills"), name: nil))])
            var waited = 0
            while await records.changes.all().isEmpty, waited < 200 {
                try await Task.sleep(for: .milliseconds(10))
                waited += 1
            }
            let page = FilingViewController(services: world.services)
            page.loadViewIfNeeded()
            await show(page)
            #expect(!page.records.isEmpty)
            // A page with room: To Review has Suggest Places, its options and the filter; History its two buttons
            // and the filter. Nothing lies over the switch, and the row ends 16 points from the page's edge.
            #expect(row(of: page, width: 900) == ["Suggest Places", "options", "Filter"])
            #expect(page.searchField.frame.width == 220 && page.actionRow.frame.maxX == 884)
            page.setMode(.history)
            page.render()
            #expect(row(of: page, width: 900) == ["Put Back", "Put Back All", "Filter"])
            #expect(page.searchField.frame.width == 220)
            // Narrower: the filter narrows first, and no button's title is cut short. (What the row needs: the two
            // buttons, 8 points between them, 10 before the filter, 16 to the page's edge.)
            let widths = [page.putBackButton, page.putBackAllButton].map(\.frame.width)
            let needed = page.modeControl.frame.maxX + 12 + widths.reduce(0, +) + 8 + 10 + 16
            #expect(row(of: page, width: needed + 150) == ["Put Back", "Put Back All", "Filter"])
            #expect(abs(page.searchField.frame.width - 150) < 1)
            #expect([page.putBackButton, page.putBackAllButton].map(\.frame.width) == widths)
            // Too narrow for a filter worth the name: the filter goes, the buttons stay whole.
            #expect(row(of: page, width: needed + 60) == ["Put Back", "Put Back All"])
            // Narrower still: Put Back All goes (it is in the right-click menu too), Put Back last.
            #expect(row(of: page, width: needed - 20) == ["Put Back"])
            #expect(row(of: page, width: page.modeControl.frame.maxX + 12 + widths[0] + 16 + 10) == ["Put Back"])
            #expect(row(of: page, width: 200) == [])
            // Room again: everything is back.
            #expect(row(of: page, width: 900) == ["Put Back", "Put Back All", "Filter"])
            page.setMode(.review)
            page.render()
            #expect(row(of: page, width: 900) == ["Suggest Places", "options", "Filter"])
            let justSuggest = page.modeControl.frame.maxX + 12 + page.suggestButton.frame.width + 16 + 10
            #expect(row(of: page, width: justSuggest) == ["Suggest Places"])

            // What one tab let go of for want of room never comes back on the other tab. History, too narrow for
            // Put Back All; then To Review, at that width and then with room to spare.
            page.setMode(.history)
            page.render()
            #expect(row(of: page, width: needed - 20) == ["Put Back"])
            page.setMode(.review)
            page.render()
            let reviewRow = row(of: page, width: needed - 20)
            #expect(reviewRow.first == "Suggest Places")
            #expect(Set(reviewRow).isSubset(of: ["Suggest Places", "options", "Filter"]))
            #expect(row(of: page, width: 900) == ["Suggest Places", "options", "Filter"])
            // And the other way: To Review too narrow for its options, then History in a wide page.
            #expect(row(of: page, width: justSuggest) == ["Suggest Places"])
            page.setMode(.history)
            page.render()
            #expect(row(of: page, width: justSuggest) == ["Put Back"])
            #expect(row(of: page, width: 900) == ["Put Back", "Put Back All", "Filter"])
            // A page with nothing at all in the row comes back whole.
            #expect(row(of: page, width: 200) == [])
            page.setMode(.review)
            page.render()
            #expect(row(of: page, width: 200) == [])
            #expect(row(of: page, width: 900) == ["Suggest Places", "options", "Filter"])
            page.setMode(.history)
            page.render()
            #expect(row(of: page, width: 900) == ["Put Back", "Put Back All", "Filter"])
            // The empty page's message keeps to a narrow page instead of running off both its sides: narrower than
            // its one line, it takes two. (A label's frame reaches 2 points past what its margins are measured from.)
            page.setMode(.review)
            page.render()
            _ = row(of: page, width: 300)
            #expect(!page.messageLabel.isHidden && !page.messageLabel.stringValue.isEmpty)
            #expect(page.messageLabel.frame.minX >= 14 && page.messageLabel.frame.maxX <= 300 - 14)
            #expect(page.messageLabel.frame.height > 20)
        }

        @Test func aFolderGoesToItsPlaceAfterWhatIsInItThatBelongsElsewhere() async throws {
            let (world, page, scratch, records) = try setUp()
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            // A trip's folder with a bill in it: the folder to a new place under a new name, the bill to the bills.
            let trip = try scratch.makeFolder("Downloads/Lisbon trip")
            scratch.makeFile("Downloads/Lisbon trip/Map.pdf")
            let bill = scratch.makeFile("Downloads/Lisbon trip/Water bill.pdf")
            let whole = Proposal(by: "test model", item: trip, action: .move, to: scratch.url.appendingPathComponent("Travel"), name: "Lisbon", reason: "the Lisbon trip")
            var inside = Proposal(by: "test model", item: bill, action: .move, to: bills, reason: "a bill")
            inside.inside = trip.standardized.path
            // The folder is listed first; filing still takes the bill out before the folder goes.
            await records.proposals.add([whole, inside])
            await show(page)
            #expect(page.tickedProposals().count == 2)
            page.fileTicked(nil)
            await page.working?.value
            #expect(names(in: scratch.url.appendingPathComponent("Travel/Lisbon")) == ["Map.pdf"])
            #expect(names(in: bills) == ["Water bill.pdf"])
            #expect(!FileManager.default.fileExists(atPath: trip.path))
            #expect(page.bannerLabel.stringValue == "Filed 2 items. Made 1 new folder.")
            // One step: undo puts the folder back with both files in it.
            page.undoLastFiling(nil)
            await world.operations.idle()
            #expect(names(in: trip) == ["Map.pdf", "Water bill.pdf"])
            #expect(!FileManager.default.fileExists(atPath: scratch.url.appendingPathComponent("Travel").path))
        }

        @Test func contentsJoinAKeptFolderAndAFolderEmptiedByFilingGoesToTheTrash() async throws {
            let (world, page, scratch, records) = try setUp()
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            scratch.makeFile("Documents/Bills/Gas.pdf", contents: "kept")
            // A folder of bills: what is in it joins the kept folder.
            let download = try scratch.makeFolder("Downloads/Bills download")
            scratch.makeFile("Downloads/Bills download/Gas.pdf", contents: "another")
            scratch.makeFile("Downloads/Bills download/Water.pdf")
            var join = Proposal(by: "test model", item: download, action: .move, to: bills, reason: "household bills")
            join.contents = true
            // A grab-bag whose one file goes elsewhere, and one with a file that stays.
            let bag = try scratch.makeFolder("Downloads/Unsorted")
            let stray = scratch.makeFile("Downloads/Unsorted/Electricity.pdf")
            var out = Proposal(by: "test model", item: stray, action: .move, to: bills, reason: "a bill")
            out.inside = bag.standardized.path
            let mixed = try scratch.makeFolder("Downloads/Mixed")
            let other = scratch.makeFile("Downloads/Mixed/Phone bill.pdf")
            scratch.makeFile("Downloads/Mixed/notes.txt")
            var partly = Proposal(by: "test model", item: other, action: .move, to: bills, reason: "a bill")
            partly.inside = mixed.standardized.path
            await records.proposals.add([join, out, partly])
            await show(page)
            // The foot says what else filing does: the folder all of whose files go is emptied.
            #expect(page.footLabel.stringValue == "3 of 3 ticked · 1 emptied folder to the Trash")
            #expect(page.foldersToBeEmptied(by: page.tickedProposals()) == [bag.standardized.path])
            page.fileTicked(nil)
            await page.working?.value
            // Nothing replaced: the second Gas.pdf got the next free name.
            #expect(names(in: bills) == ["Gas.pdf", "Gas 2.pdf", "Water.pdf", "Electricity.pdf", "Phone bill.pdf"])
            #expect(names(in: world.trash.folder) == ["Bills download", "Unsorted"])
            #expect(names(in: mixed) == ["notes.txt"])
            #expect(page.bannerLabel.stringValue == "Filed 3 items. 1 emptied folder moved to the Trash.")
            // Undo brings both folders back from the Trash with their files.
            page.undoLastFiling(nil)
            await world.operations.idle()
            #expect(names(in: world.trash.folder).isEmpty)
            #expect(names(in: download) == ["Gas.pdf", "Water.pdf"] && names(in: bag) == ["Electricity.pdf"] && names(in: bills) == ["Gas.pdf"])
        }

        @Test func aFlaggedSuggestionStartsUntickedAndIsTickedOnlyByItsOwnBox() async throws {
            let (world, page, scratch, records) = try setUp()
            let junk = scratch.makeFile("Downloads/old installer.dmg")
            let copy = scratch.makeFile("Downloads/copy.pdf")
            var flagged = Proposal(by: "test model", item: junk, action: .trash, reason: "an installer")
            flagged.flag = "Not a copy of anything you keep"
            let plain = Proposal(by: "test model", item: copy, action: .trash, reason: "a copy")
            await records.proposals.add([flagged, plain])
            await show(page)
            #expect(page.ticked == [plain.id])
            #expect(page.footLabel.stringValue == "1 of 2 ticked · 1 to the Trash")
            // The group's box ticks and unticks what is not flagged, and leaves the flagged one alone.
            func groupBox() throws -> NSButton {
                let view = try #require(page.tableView(page.reviewTable, viewFor: nil, row: 0))
                func find(_ view: NSView) -> NSButton? {
                    if let button = view as? NSButton, button.title.isEmpty { return button }
                    return view.subviews.lazy.compactMap(find).first
                }
                return try #require(find(view))
            }
            try groupBox().performClick(nil)
            #expect(page.ticked.isEmpty)
            try groupBox().performClick(nil)
            #expect(page.ticked == [plain.id])
            // Its own box ticks it, and then it is filed like any other.
            page.setTicked([flagged.id], true)
            #expect(page.ticked == [plain.id, flagged.id])
            page.fileTicked(nil)
            await page.working?.value
            #expect(names(in: world.trash.folder) == ["old installer.dmg", "copy.pdf"])
        }

        /// What was to stay where it is can be given a place: the heading's Change Folder… and trash button act on
        /// the whole group, its items move to that place's group, ticked, and File files them as one step, written
        /// down as the user's choice and put back like any other change.
        @Test func filesLeftWhereTheyAreCanBeGivenAFolderOrTheTrash() async throws {
            let (world, page, scratch, records) = try setUp()
            let downloads = scratch.url.appendingPathComponent("Downloads")
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let scan = scratch.makeFile("Downloads/scan.pdf")
            let disk = scratch.makeFile("Downloads/Setup.dmg")
            let leaveBoth = {
                [Proposal(by: "test model", item: scan, action: .leave, reason: "can't tell"),
                 Proposal(by: "test model", item: disk, action: .leave, reason: "unclear")]
            }
            await records.proposals.add(leaveBoth())
            await show(page)
            // Nothing can be filed yet: no box, and the bar at the foot holds Done alone.
            #expect(page.tickedProposals().isEmpty && !page.bottomBar.isHidden && page.footNote.isHidden)
            #expect(page.fileButton.title == "Done" && page.fileButton.isEnabled && !page.fileButton.isHidden)
            // The heading: its triangle, then, to the right of its count, Change Folder…. The Trash is chosen file
            // by file: each row, once listed, ends in its own trash button.
            let left = try heading(page) { $0 == .leave }
            #expect(left.buttons.count == 2)
            #expect(left.buttons[1].title == "Change Folder…")
            page.setShowsLeft(true)
            let rowButton = try #require(try trashButton(page, file: "scan.pdf"))
            #expect(rowButton.accessibilityLabel() == "Move to Trash" && rowButton.title.isEmpty)
            page.setShowsLeft(false)

            // Change Folder…: the whole group goes to the folder chosen, ticked, and the bar is back.
            world.windows.chosenFolders = [[bills]]
            try changeFolderButton(left.buttons).performClick(nil)
            await page.choosing?.value
            let toBills = try heading(page) { $0 == .move(bills) }
            #expect(toBills.group.ids.count == 2)
            #expect(!page.reviewRows.contains { row in
                if case .group(let group) = row { return group.kind == .leave }
                return false
            })
            #expect(try hasBox(page, file: "scan.pdf") && hasBox(page, file: "Setup.dmg"))
            #expect(page.tickedProposals().count == 2 && !page.bottomBar.isHidden && page.fileButton.title == "File 2 Items")
            #expect(names(in: bills).isEmpty)
            page.fileTicked(nil)
            await page.working?.value
            #expect(names(in: bills) == ["scan.pdf", "Setup.dmg"])
            // Written down as filed where the user chose; the moves carry no reason of the suggestion's.
            let decided = await records.proposals.all()
            #expect(decided.count == 2 && decided.allSatisfy { $0.decided?.decision == .filed && $0.decided?.to == bills.standardized.path })
            let moves = await records.changes.all().filter { $0.action == .move }
            #expect(moves.count == 2 && moves.allSatisfy { $0.reason == nil })
            // Put Back All, in History, takes both back.
            page.setMode(.history)
            page.render()
            let first = try #require(page.historyRows.firstIndex { row in
                if case .record(let id) = row { return page.record(id)?.action == .move }
                return false
            })
            page.historyTable.selectRowIndexes([first], byExtendingSelection: false)
            #expect(page.putBackAllButton.title == "Put Back All 2")
            page.putBackAll(nil)
            await page.working?.value
            #expect(names(in: downloads) == ["scan.pdf", "Setup.dmg"])

            // Suggested again to stay; each file's trash button sends it to the Trash group instead, ticked. (The
            // heading has Change Folder… only: the Trash is chosen file by file.)
            page.setMode(.review)
            await records.proposals.add(leaveBoth())
            page.reload()
            await page.loading?.value
            page.setShowsLeft(true)
            #expect(try heading(page) { $0 == .leave }.buttons.map(\.title).contains("Change Folder…"))
            #expect(try heading(page) { $0 == .leave }.buttons.allSatisfy { $0.toolTip != "Move to Trash" })
            try #require(try trashButton(page, file: "scan.pdf")).performClick(nil)
            #expect(try heading(page) { $0 == .trash }.group.ids.count == 1)
            try #require(try trashButton(page, file: "Setup.dmg")).performClick(nil)
            #expect(try heading(page) { $0 == .trash }.group.ids.count == 2)
            #expect(page.footLabel.stringValue == "2 of 2 ticked · 2 to the Trash")
            // Nothing goes to the Trash before File.
            #expect(names(in: downloads) == ["scan.pdf", "Setup.dmg"] && names(in: world.trash.folder).isEmpty)
            page.fileTicked(nil)
            await page.working?.value
            #expect(names(in: world.trash.folder) == ["scan.pdf", "Setup.dmg"])
            let trashed = await records.proposals.all().suffix(2)
            #expect(trashed.allSatisfy { $0.decided?.decision == .filed && $0.decided?.trash == true })
            // One step: Undo takes both out of the Trash.
            page.undoLastFiling(nil)
            await world.operations.idle()
            #expect(names(in: downloads) == ["scan.pdf", "Setup.dmg"] && names(in: world.trash.folder).isEmpty)
        }

        /// A place the user chose (a folder, or the Trash) holds when the page is made again, as it is each time
        /// it is shown, and when a new suggestion for the item replaces its own; filing writes it down as before.
        @Test func aChosenPlaceHoldsOnTheNextPageAndGoesWithItsSuggestion() async throws {
            let (world, page, scratch, records) = try setUp()
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let garden = scratch.url.appendingPathComponent("Documents/Garden")
            let scan = scratch.makeFile("Downloads/scan.pdf")
            let disk = scratch.makeFile("Downloads/Setup.dmg")
            let seeds = scratch.makeFile("Downloads/seeds.pdf")
            let photo = scratch.makeFile("Downloads/photo.jpg")
            await records.proposals.add([
                Proposal(by: "test model", item: scan, action: .leave, reason: "can't tell"),
                Proposal(by: "test model", item: disk, action: .leave, reason: "unclear"),
                Proposal(by: "test model", item: seeds, action: .move, to: bills, reason: "a bill?"),
                Proposal(by: "test model", item: photo, action: .leave, reason: "a picture"),
            ])
            await show(page)
            func id(_ name: String, on page: FilingViewController) throws -> String {
                try #require(page.proposals.first { $0.itemURL.lastPathComponent == name }?.id)
            }
            // The scan to a folder, the installer and the photo to the Trash, the seeds to the garden instead of the bills.
            let scanID = try id("scan.pdf", on: page), diskID = try id("Setup.dmg", on: page)
            let photoID = try id("photo.jpg", on: page), seedsID = try id("seeds.pdf", on: page)
            page.choose([scanID], .folder(bills))
            page.choose([diskID, photoID], .trash)
            page.choose([seedsID], .folder(garden))
            await page.marking?.value

            // Another place looked at, and back: a new page with every choice, each ticked and in its group.
            func newPage() async -> FilingViewController {
                let fresh = FilingViewController(services: world.services)
                fresh.loadViewIfNeeded()
                await show(fresh)
                return fresh
            }
            // Folders by their paths: one made later is written without the slash a folder that exists has.
            func place(_ choice: FilingViewController.Choice?) -> String? {
                switch choice {
                case .folder(let folder)?: folder.standardized.path
                case .trash?: "Trash"
                case nil: nil
                }
            }
            func isGroup(of folder: URL) -> (FilingViewController.ReviewGroup.Kind) -> Bool {
                { kind in
                    if case .move(let shown) = kind { return shown.standardized.path == folder.standardized.path }
                    return false
                }
            }
            var next = await newPage()
            #expect(place(next.choices[scanID]) == bills.standardized.path)
            #expect(place(next.choices[diskID]) == "Trash" && place(next.choices[photoID]) == "Trash")
            #expect(place(next.choices[seedsID]) == garden.standardized.path)
            #expect(Set(next.tickedProposals().map(\.itemURL.lastPathComponent)) == ["scan.pdf", "Setup.dmg", "seeds.pdf", "photo.jpg"])
            #expect(try heading(next) { $0 == .trash }.group.ids.count == 2)
            #expect(try heading(next, isGroup(of: bills)).group.ids == [scanID])
            #expect(try heading(next, isGroup(of: garden)).group.ids == [seedsID])
            // Unticked on that page, a chosen place stays chosen and the box stays off on the page after.
            next.setTicked([photoID], false)
            await next.marking?.value

            // A new suggestion for the scan takes the place of the one the choice was for: the choice is the user's
            // word about the scan, so it goes over to the new one, ticked as it was.
            await records.proposals.add([Proposal(by: "test model", item: scan, action: .move, to: garden, reason: "a garden plan")])
            next = await newPage()
            let newScanID = try id("scan.pdf", on: next)
            #expect(newScanID != scanID && place(next.choices[newScanID]) == bills.standardized.path)
            #expect(next.choices.count == 4)
            #expect(Set(next.tickedProposals().map(\.itemURL.lastPathComponent)) == ["scan.pdf", "Setup.dmg", "seeds.pdf"])

            // Filing writes down what was chosen, as before: the Trash, and a folder other than the suggested one.
            next.fileTicked(nil)
            await next.working?.value
            #expect(names(in: world.trash.folder) == ["Setup.dmg"] && names(in: garden) == ["seeds.pdf"] && names(in: bills) == ["scan.pdf"])
            let decided = await records.proposals.all()
            #expect(decided.first { $0.proposal.id == diskID }?.decided?.trash == true)
            #expect(decided.first { $0.proposal.id == seedsID }?.decided?.to == garden.standardized.path)
            #expect(await records.proposals.choicesPending().isEmpty)
        }

        /// One suggestion at a time, from the right-click menu: File Elsewhere… works whatever was suggested (a move,
        /// the Trash, or leaving it where it is), a later choice replacing an earlier one; what stays where it is has
        /// no box until it is given a place.
        @Test func oneSuggestionCanBeFiledElsewhereFromItsMenu() async throws {
            let (world, page, scratch, records) = try setUp()
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let taxes = scratch.url.appendingPathComponent("Documents/Taxes")
            let invoice = scratch.makeFile("Downloads/invoice.pdf")
            let scan = scratch.makeFile("Downloads/scan.pdf")
            let photo = scratch.makeFile("Downloads/photo.jpg")
            let copy = scratch.makeFile("Downloads/copy.pdf")
            await records.proposals.add([
                Proposal(by: "test model", item: invoice, action: .move, to: bills, reason: "a bill"),
                Proposal(by: "test model", item: scan, action: .leave, reason: "can't tell"),
                Proposal(by: "test model", item: photo, action: .leave, reason: "unclear"),
                Proposal(by: "test model", item: copy, action: .trash, reason: "a copy"),
            ])
            await show(page)
            page.setShowsLeft(true)
            #expect(try !hasBox(page, file: "scan.pdf") && !hasBox(page, file: "photo.jpg"))
            func select(_ name: String) throws -> NSMenu {
                page.reviewTable.selectRowIndexes([try row(of: page, file: name)], byExtendingSelection: false)
                return try #require(page.reviewTable.onMenu?() ?? nil)
            }
            let menu = try select("scan.pdf")
            #expect(Self.titles(menu) == ["Tick", "Untick", "File Elsewhere…", "Move to Trash", "-", "Open", "Show in Enclosing Folder", "Get Info"])
            // File Elsewhere… for the scan and the photo: a folder that is not there yet, ticked.
            world.windows.chosenFolders = [[taxes]]
            try choose("File Elsewhere…", in: menu)
            await page.choosing?.value
            #expect(try hasBox(page, file: "scan.pdf"))
            world.windows.chosenFolders = [[taxes]]
            try choose("File Elsewhere…", in: try select("photo.jpg"))
            await page.choosing?.value
            let toTaxes = try heading(page) { $0 == .move(taxes) }
            #expect(toTaxes.group.ids.count == 2 && toTaxes.group.isNew)
            // A suggested Trash filed into a folder instead.
            world.windows.chosenFolders = [[bills]]
            try choose("File Elsewhere…", in: try select("copy.pdf"))
            await page.choosing?.value
            #expect(try heading(page) { $0 == .move(bills) }.group.ids.count == 2)
            #expect(page.footLabel.stringValue == "4 of 4 ticked · 1 new folder")
            // A later choice replaces an earlier one: the scan, from the new folder to the bills.
            world.windows.chosenFolders = [[bills]]
            try choose("File Elsewhere…", in: try select("scan.pdf"))
            await page.choosing?.value
            #expect(try heading(page) { $0 == .move(taxes) }.group.ids.count == 1)
            page.fileTicked(nil)
            await page.working?.value
            #expect(names(in: bills) == ["invoice.pdf", "copy.pdf", "scan.pdf"])
            #expect(names(in: taxes) == ["photo.jpg"])
            #expect(names(in: world.trash.folder).isEmpty)
            #expect(await records.proposals.pending().isEmpty)
            // Undo puts all four back, and takes the new folder away.
            page.undoLastFiling(nil)
            await world.operations.idle()
            #expect(names(in: scratch.url.appendingPathComponent("Downloads")) == ["invoice.pdf", "scan.pdf", "photo.jpg", "copy.pdf"])
            #expect(!FileManager.default.fileExists(atPath: taxes.path))
        }

        /// File Elsewhere… asks in Explorer's own folder dialog, made as the app makes it: the dialog opens on the
        /// folder suggested, in columns from the home folder down, and the folder chosen there is where the item
        /// goes from then on. The dialog's window is parked outside every display.
        @Test func fileElsewhereAsksInExplorersOwnFolderDialog() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let records = FilingRecords.inMemory()
            world.services.useFiling(records)
            let scratch = try BrowserScratch()
            let bills = try scratch.makeFolder("Documents/Bills")
            let taxes = try scratch.makeFolder("Documents/Taxes")
            let invoice = scratch.makeFile("Downloads/invoice.pdf")
            // The dialog's parts are real ones (the column view, the disk's own listings), on the scratch folder
            // as the home folder.
            world.places.roots = [scratch.url]
            let volumes = VolumeMonitor()
            volumes.start()
            world.services.sources = LiveSources(volumes: volumes, tagColors: world.tagColors)
            world.services.components = LiveComponents(sidebarContent: FixtureSidebarContent(ReadmePictures.sidebar(), allTags: ReadmePictures.tags),
                                                       volumes: volumes, home: scratch.url)
            var places = SystemPlaces(home: scratch.url)
            places.computerName = { "Test Mac" }
            world.windows.folderDialogPlaces = places
            let page = FilingViewController(services: world.services)
            page.loadViewIfNeeded()
            await records.proposals.add([Proposal(by: "test model", item: invoice, action: .move, to: bills, reason: "a bill")])
            await show(page)
            func path(_ url: URL?) -> String? { url?.standardizedFileURL.path }

            page.reviewTable.selectRowIndexes([try row(of: page, file: "invoice.pdf")], byExtendingSelection: false)
            try choose("File Elsewhere…", in: try #require(page.reviewTable.onMenu?() ?? nil))
            #expect(await HiddenWindows.waitUntil(5) { world.windows.folderDialogs.count == 1 })
            let dialog = try #require(world.windows.folderDialogs.first)
            #expect(dialog.messageField.stringValue == "Choose where these go")
            #expect(path(dialog.browser.location.folderURL) == path(bills))
            // The columns: the home folder, Documents (Bills selected in it), Bills.
            let strip = try #require(dialog.browser.content as? ColumnStripViewController)
            #expect(await HiddenWindows.waitUntil(10) {
                strip.panes.count == 3 && strip.panes.allSatisfy { pane in
                    if case .loaded = pane.list.state { return true }
                    return false
                }
            })
            dialog.window?.contentView?.layoutSubtreeIfNeeded()
            let documents = strip.panes[1]
            #expect(documents.selectedItems.map(\.name) == ["Bills"])
            // Taxes, beside Bills, clicked; then Choose.
            let taxesRow = try #require((0..<documents.table.numberOfRows).first { documents.item(atRow: $0)?.name == "Taxes" })
            HiddenWindows.click(documents.table, at: documents.table.center(ofRow: taxesRow))
            #expect(dialog.chosenFolders.map { path($0) } == [path(taxes)])
            dialog.chooseButton.performClick(nil)
            await dialog.choosing?.value
            await page.choosing?.value
            #expect(dialog.isFinished)
            #expect(dialog.window?.isVisible != true)
            let id = try #require(page.proposals.first?.id)
            guard case .folder(let chosen) = page.choices[id] else {
                Issue.record("no folder was chosen for the invoice: \(String(describing: page.choices[id]))")
                return
            }
            #expect(path(chosen) == path(taxes))
            #expect(world.windows.problems.isEmpty)
            try HiddenWindows.checkNothingVisible()
        }

        /// The path of the folder the last folder dialog was to show to begin with; nil when it was given none.
        private func lastStart(_ world: TestWorld) -> String? {
            world.windows.folderStarts.last.flatMap { $0 }?.standardized.path
        }

        /// File Elsewhere… chosen with the rows of the files with these names selected, and the dialog cancelled:
        /// the folder the dialog was to show to begin with.
        private func startOfFileElsewhere(_ world: TestWorld, _ page: FilingViewController, _ names: String...) async throws -> String? {
            page.reviewTable.selectRowIndexes(IndexSet(try names.map { try row(of: page, file: $0) }), byExtendingSelection: false)
            let asked = world.windows.folderStarts.count
            try choose("File Elsewhere…", in: try #require(page.reviewTable.onMenu?() ?? nil))
            await page.choosing?.value
            #expect(world.windows.folderStarts.count == asked + 1)
            return lastStart(world)
        }

        /// The folder dialog of File Elsewhere… and of a heading's Change Folder… opens on the place the row names:
        /// the folder suggested, or the one chosen since; the nearest folder above it that is there, when it is one
        /// the filing would make; for what stays where it is or goes to the Trash, the folder the item is in; and
        /// for several suggestions, the deepest folder that holds all their places.
        @Test func theFolderDialogOpensOnThePlaceSuggested() async throws {
            let (world, page, scratch, records) = try setUp()
            let downloads = scratch.url.appendingPathComponent("Downloads")
            let documents = scratch.url.appendingPathComponent("Documents")
            let bills = documents.appendingPathComponent("Bills")
            let trips = try scratch.makeFolder("Pictures/Trips")
            let invoice = scratch.makeFile("Downloads/invoice.pdf")
            let receipt = scratch.makeFile("Downloads/receipt.pdf")
            let photo = scratch.makeFile("Downloads/photo.jpg")
            let scan = scratch.makeFile("Downloads/scan.pdf")
            let copy = scratch.makeFile("Downloads/copy.pdf")
            await records.proposals.add([
                Proposal(by: "test model", item: invoice, action: .move, to: bills, reason: "a bill"),
                // A folder the filing would make, inside another it would make.
                Proposal(by: "test model", item: receipt, action: .move, to: documents.appendingPathComponent("Taxes/2031"), reason: "a receipt"),
                Proposal(by: "test model", item: photo, action: .move, to: trips, reason: "a trip"),
                Proposal(by: "test model", item: scan, action: .leave, reason: "can't tell"),
                Proposal(by: "test model", item: copy, action: .trash, reason: "a copy"),
            ])
            await show(page)
            page.setShowsLeft(true)
            // The folder suggested, which is there.
            #expect(try await startOfFileElsewhere(world, page, "invoice.pdf") == bills.standardized.path)
            // A folder that is not there yet: the nearest one above it that is.
            #expect(try await startOfFileElsewhere(world, page, "receipt.pdf") == documents.standardized.path)
            // What stays where it is, and what goes to the Trash: the folder the item is in.
            #expect(try await startOfFileElsewhere(world, page, "scan.pdf") == downloads.standardized.path)
            #expect(try await startOfFileElsewhere(world, page, "copy.pdf") == downloads.standardized.path)
            // Several: the deepest folder that holds all their places.
            #expect(try await startOfFileElsewhere(world, page, "invoice.pdf", "receipt.pdf") == documents.standardized.path)
            #expect(try await startOfFileElsewhere(world, page, "invoice.pdf", "photo.jpg") == scratch.url.standardized.path)
            #expect(try await startOfFileElsewhere(world, page, "invoice.pdf", "scan.pdf") == scratch.url.standardized.path)
            // A heading's Change Folder…: the heading's folder; for what stays where it is, the folder it is in.
            try changeFolderButton(try heading(page) { $0 == .move(trips) }.buttons).performClick(nil)
            await page.choosing?.value
            #expect(lastStart(world) == trips.standardized.path)
            try changeFolderButton(try heading(page) { $0 == .leave }.buttons).performClick(nil)
            await page.choosing?.value
            #expect(lastStart(world) == downloads.standardized.path)
            // Every dialog was cancelled: nothing was given a place.
            #expect(page.choices.isEmpty)
            #expect(world.windows.folderQuestions.allSatisfy { $0 == "Choose where these go" })

            // A folder chosen for an item is its place from then on; the Trash chosen for it names no folder, and
            // the dialog opens on the suggested one again.
            let invoiceID = try #require(page.proposals.first { $0.itemURL.lastPathComponent == "invoice.pdf" }?.id)
            world.windows.chosenFolders = [[trips]]
            #expect(try await startOfFileElsewhere(world, page, "invoice.pdf") == bills.standardized.path)
            #expect(page.choices[invoiceID] == .folder(trips))
            #expect(try await startOfFileElsewhere(world, page, "invoice.pdf") == trips.standardized.path)
            page.choose([invoiceID], .trash)
            #expect(try await startOfFileElsewhere(world, page, "invoice.pdf") == bills.standardized.path)
            await page.marking?.value
        }

        /// For a suggestion turned down before, the folder dialog opens on what its row names: the folder suggested
        /// then, or the folder the item was put back from; and on the folder the item is in when that was the Trash.
        @Test func theFolderDialogOfASuggestionTurnedDownBeforeOpensOnThePlaceItNames() async throws {
            let (world, page, scratch, records) = try setUp()
            let downloads = scratch.url.appendingPathComponent("Downloads")
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let trips = try scratch.makeFolder("Pictures/Trips")
            var unticked = Proposal(by: "test model", item: scratch.makeFile("Downloads/invoice.pdf"), action: .leave, reason: "a bill?")
            unticked.declined = Proposal.Declined(action: .move, to: bills.standardized.path)
            // Suggested for the bills, filed with the trips by the user's choice, and put back from there.
            var putBack = Proposal(by: "explorer", item: scratch.makeFile("Downloads/photo.jpg"), action: .leave, reason: "a trip")
            putBack.declined = Proposal.Declined(action: .move, to: bills.standardized.path, putBack: trips.standardized.path)
            var fromTrash = Proposal(by: "explorer", item: scratch.makeFile("Downloads/copy.pdf"), action: .leave, reason: "a copy")
            fromTrash.declined = Proposal.Declined(action: .trash, to: nil, putBack: "/Volumes/Garden/.Trashes/501")
            var untickedTrash = Proposal(by: "test model", item: scratch.makeFile("Downloads/Setup.dmg"), action: .leave, reason: "used")
            untickedTrash.declined = Proposal.Declined(action: .trash, to: nil)
            await records.proposals.add([unticked, putBack, fromTrash, untickedTrash])
            await show(page)
            page.setShowsLeft(true)
            #expect(try await startOfFileElsewhere(world, page, "invoice.pdf") == bills.standardized.path)
            #expect(try await startOfFileElsewhere(world, page, "photo.jpg") == trips.standardized.path)
            #expect(try await startOfFileElsewhere(world, page, "copy.pdf") == downloads.standardized.path)
            #expect(try await startOfFileElsewhere(world, page, "Setup.dmg") == downloads.standardized.path)
            #expect(page.choices.isEmpty)
        }

        /// Move to Trash, from the right-click menu or from the window (Command-Delete), trashes the selected items at
        /// once, whatever was suggested for them, as one step Undo takes back; their suggestions are decided with it
        /// (the Trash the user chose written down as such), and the banner says what was done.
        @Test func moveToTrashFromTheMenuOrCommandDeleteTrashesAtOnce() async throws {
            let world = TestWorld()
            let records = FilingRecords.inMemory()
            world.services.useFiling(records)
            let scratch = try BrowserScratch()
            try scratch.makeFolder("Downloads")
            try scratch.makeFolder("Documents/Bills")
            let downloads = scratch.url.appendingPathComponent("Downloads")
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let invoice = scratch.makeFile("Downloads/invoice.pdf")
            let scan = scratch.makeFile("Downloads/scan.pdf")
            let copy = scratch.makeFile("Downloads/copy.pdf")
            let notes = scratch.makeFile("Downloads/notes.txt")
            await records.proposals.add([
                Proposal(by: "test model", item: invoice, action: .move, to: bills, reason: "a bill"),
                Proposal(by: "test model", item: scan, action: .leave, reason: "can't tell"),
                Proposal(by: "test model", item: copy, action: .trash, reason: "a copy"),
                Proposal(by: "test model", item: notes, action: .leave, reason: "unclear"),
            ])
            let controller = BrowserWindowController(services: world.services, location: .filing)
            defer { controller.window?.close() }
            let page = try #require(controller.content as? FilingViewController)
            page.reload()
            await page.loading?.value
            page.setShowsLeft(true)

            // The menu, for a suggested move and a file to leave where it is, selected together.
            let rows = IndexSet([try row(of: page, file: "invoice.pdf"), try row(of: page, file: "scan.pdf")])
            page.reviewTable.selectRowIndexes(rows, byExtendingSelection: false)
            let menu = try #require(page.reviewTable.onMenu?() ?? nil)
            try choose("Move to Trash", in: menu)
            await page.working?.value
            #expect(names(in: world.trash.folder) == ["invoice.pdf", "scan.pdf"])
            #expect(names(in: downloads) == ["copy.pdf", "notes.txt"])
            #expect(page.bannerLabel.stringValue == "Moved 2 items to the Trash." && !page.banner.isHidden)
            #expect(page.canUndoLastFiling && world.operations.undoManager.undoActionName == "Move of 2 Items")
            let decided = await records.proposals.all().filter { ["invoice.pdf", "scan.pdf"].contains($0.proposal.itemURL.lastPathComponent) }
            #expect(decided.count == 2 && decided.allSatisfy { $0.decided?.decision == .filed && $0.decided?.trash == true })
            let trashed = await records.changes.all().filter { $0.action == .trash }
            #expect(trashed.count == 2 && trashed.allSatisfy { $0.reason == nil })
            #expect(Set(page.proposals.map(\.itemURL.lastPathComponent)) == ["copy.pdf", "notes.txt"])
            // The banner's Undo brings both back, and their suggestions wait again.
            page.undoLastFiling(nil)
            await world.operations.idle()
            #expect(names(in: downloads) == ["invoice.pdf", "scan.pdf", "copy.pdf", "notes.txt"] && names(in: world.trash.folder).isEmpty)
            #expect(await eventually { Set(page.proposals.map(\.itemURL.lastPathComponent)) == ["invoice.pdf", "scan.pdf", "copy.pdf", "notes.txt"] })

            // Command-Delete, the window's Move to Trash, takes the same way: here for what was suggested for the
            // Trash, which keeps its reason.
            page.reload()
            await page.loading?.value
            page.reviewTable.selectRowIndexes([try row(of: page, file: "copy.pdf")], byExtendingSelection: false)
            controller.moveToTrash(nil)
            await page.working?.value
            #expect(names(in: world.trash.folder) == ["copy.pdf"])
            #expect(page.bannerLabel.stringValue == "Moved 1 item to the Trash.")
            #expect(world.operations.undoManager.undoActionName == "Move of “copy.pdf”")
            let copyDecided = await records.proposals.all().first { $0.proposal.itemURL.lastPathComponent == "copy.pdf" }?.decided
            #expect(copyDecided?.decision == .filed && copyDecided?.trash == nil)
            #expect(await records.changes.all().last { $0.action == .trash }?.reason == "a copy")
            #expect(Set(page.proposals.map(\.itemURL.lastPathComponent)) == ["invoice.pdf", "scan.pdf", "notes.txt"])
        }

        /// Every file's row ends in a trash button, at the page's right edge: that file goes to the Trash group,
        /// ticked, without the flag a suggestion carried (the user chose), and what it filed is put back from
        /// History like any change. A folder's heading has Change Folder… and no trash button.
        @Test func aFileSuggestedForAFolderCanBeSentToTheTrashInstead() async throws {
            let (world, page, scratch, records) = try setUp()
            let downloads = scratch.url.appendingPathComponent("Downloads")
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let old = scratch.makeFile("Downloads/old bill.pdf")
            let older = scratch.makeFile("Downloads/older bill.pdf")
            let plain = Proposal(by: "test model", item: old, action: .move, to: bills, reason: "a bill")
            var flagged = Proposal(by: "test model", item: older, action: .move, to: bills, reason: "a bill")
            flagged.flag = "Looks like a folder you keep"
            await records.proposals.add([plain, flagged])
            await show(page)
            #expect(page.ticked == [plain.id])
            let toBills = try heading(page) { $0 == .move(bills) }
            #expect(toBills.buttons.count == 2 && toBills.buttons[1].title == "Change Folder…")
            // The trash column is the last one, so the buttons sit at the right end of the rows.
            #expect(page.reviewTable.tableColumns.last?.identifier.rawValue == "trash")
            try #require(try trashButton(page, file: "old bill.pdf")).performClick(nil)
            // One file went; the other is still for Bills, with its own button.
            #expect(try heading(page) { $0 == .trash }.group.ids == [plain.id])
            #expect(try heading(page) { $0 == .move(bills) }.group.ids == [flagged.id])
            try #require(try trashButton(page, file: "older bill.pdf")).performClick(nil)
            let toTrash = try heading(page) { $0 == .trash }
            #expect(toTrash.group.ids.count == 2)
            // The Trash group's own heading has no button, and its rows no trash button: they are for the Trash already.
            #expect(toTrash.buttons.count == 1)
            #expect(try trashButton(page, file: "old bill.pdf") == nil)
            #expect(page.proposal(flagged.id).map { page.flag(of: $0) } == .some(nil))
            #expect(page.tickedProposals().count == 2 && page.footLabel.stringValue == "2 of 2 ticked · 2 to the Trash")
            page.fileTicked(nil)
            await page.working?.value
            #expect(names(in: world.trash.folder) == ["old bill.pdf", "older bill.pdf"])
            let trashes = await records.changes.all().filter { $0.action == .trash }
            #expect(trashes.count == 2 && trashes.allSatisfy { $0.reason == nil })
            // Put Back, in History, for both.
            page.setMode(.history)
            page.render()
            let rows = IndexSet(page.historyRows.indices.filter { index in
                if case .record = page.historyRows[index] { return true }
                return false
            })
            page.historyTable.selectRowIndexes(rows, byExtendingSelection: false)
            #expect(page.putBackButton.isEnabled)
            page.putBackSelected(nil)
            await page.working?.value
            #expect(names(in: downloads) == ["old bill.pdf", "older bill.pdf"] && names(in: world.trash.folder).isEmpty)
        }

        /// With only files to leave where they are there is nothing to tick: the bar at the foot holds Done alone,
        /// at its right-hand end, without the line about unticked suggestions. Once one has a place, the button
        /// files it and the line is there.
        @Test func withOnlyFilesLeftWhereTheyAreTheBarAtTheFootHoldsDoneAlone() async throws {
            let (_, page, scratch, records) = try setUp()
            let scan = scratch.makeFile("Downloads/scan.pdf")
            await records.proposals.add([Proposal(by: "test model", item: scan, action: .leave, reason: "can't tell")])
            await show(page)
            page.view.frame = NSRect(x: 0, y: 0, width: 900, height: 500)
            page.view.layoutSubtreeIfNeeded()
            let list = try #require(page.reviewTable.enclosingScrollView)
            #expect(!page.bottomBar.isHidden && page.footNote.isHidden && page.footLabel.stringValue.isEmpty)
            #expect(page.fileButton.title == "Done" && page.fileButton.isEnabled && !page.fileButton.isHidden)
            // In the bar, at its right-hand end; the list ends above the bar.
            #expect(page.bottomBar.frame.maxY > 0 && list.frame.minY == page.bottomBar.frame.maxY)
            #expect(page.fileButton.frame.maxX > page.view.bounds.width - 40 && page.fileButton.frame.maxY <= page.bottomBar.frame.maxY)
            page.choose(page.proposals.map(\.id), .trash)
            page.view.layoutSubtreeIfNeeded()
            #expect(!page.bottomBar.isHidden && page.fileButton.title == "File 1 Item" && !page.footNote.isHidden)
            #expect(list.frame.minY == page.bottomBar.frame.maxY && page.bottomBar.frame.maxY > 0)
        }

        /// Done, with only files suggested to stay where they are: nothing moves, the suggestions are finished
        /// with, and the page says so. (There was no button to press: the bar was not there.)
        @Test func doneFinishesWithSuggestionsThatOnlyLeaveFilesWhereTheyAre() async throws {
            let (world, page, scratch, records) = try setUp()
            defer { withExtendedLifetime(world) {} }
            let downloads = scratch.url.appendingPathComponent("Downloads")
            let research = try scratch.makeFolder("Downloads/Research")
            await records.proposals.add([Proposal(by: "test model", item: research, action: .leave, reason: "an active project")])
            await show(page)
            #expect(page.proposals.count == 1 && page.tickedProposals().isEmpty)
            #expect(page.fileButton.title == "Done" && page.fileButton.isEnabled && !page.bottomBar.isHidden)
            page.fileTicked(nil)
            await page.working?.value
            #expect(names(in: downloads) == ["Research"] && names(in: world.trash.folder).isEmpty)
            #expect(await records.proposals.pending().isEmpty)
            #expect(page.proposals.isEmpty && page.bottomBar.isHidden && page.fileButton.isHidden)
            #expect(page.messageLabel.stringValue == FilingViewController.Wording.nothingToReview && !page.messageLabel.isHidden)
            #expect(page.noteLabel.stringValue == "Left 1 item where it is." && page.banner.isHidden)
            #expect(world.operations.undoManager.canUndo == false)
        }

        /// Name and Why share the room the page has: a wider page shows more of each name, the other columns keep
        /// their widths, and the columns fit the list at every width, nothing running off its edge. History too.
        @Test func aWiderPageShowsMoreOfEachName() async throws {
            let (world, page, scratch, records) = try setUp()
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let long = scratch.makeFile("Downloads/A water bill with a rather long name, for the month of November.pdf")
            await records.proposals.add([Proposal(by: "test model", item: long, action: .move, to: bills, reason: "a bill")])
            let other = scratch.makeFile("Downloads/other.pdf")
            _ = await world.operations.file([.init(item: other, kind: .move(into: bills, name: nil), reason: "a bill")])
            await world.operations.idle()
            await show(page)
            /// The columns' widths in a page this wide; where the page has room for them, they fit the list.
            func widths(_ table: NSTableView, pageWidth: CGFloat, fits: Bool = true) -> [String: CGFloat] {
                page.view.frame = NSRect(x: 0, y: 0, width: pageWidth, height: 500)
                page.view.layoutSubtreeIfNeeded()
                let room = table.enclosingScrollView?.contentView.bounds.width ?? 0
                #expect(room > 0)
                if fits { #expect(table.frame.width <= room + 0.5) }
                return Dictionary(uniqueKeysWithValues: table.tableColumns.map { ($0.identifier.rawValue, $0.width) })
            }
            let lists: [(NSTableView, FilingViewController.Mode, [String])] = [
                (page.reviewTable, .review, ["tick", "from", "trash"]),
                (page.historyTable, .history, ["what", "from", "to", "now", "time"]),
            ]
            for (table, mode, fixed) in lists {
                page.setMode(mode)
                page.render()
                let wide = widths(table, pageWidth: 1100)
                let narrow = widths(table, pageWidth: 800)
                // 300 points narrower: Name and Why give them up between them, about half each; the rest keep theirs.
                let name = (wide["name"] ?? 0) - (narrow["name"] ?? 0)
                let why = (wide["why"] ?? 0) - (narrow["why"] ?? 0)
                #expect(abs(name + why - 300) < 2 && name > 100 && why > 100)
                #expect(fixed.allSatisfy { wide[$0] == narrow[$0] })
                // Narrower still, the columns that grow stop at their least widths (History's other columns then
                // run past a page this narrow, as they did before), and wide again they fill the list again.
                let least = widths(table, pageWidth: 560, fits: mode == .review)
                let minimum = Dictionary(uniqueKeysWithValues: table.tableColumns.map { ($0.identifier.rawValue, $0.minWidth) })
                #expect(["name", "why"].allSatisfy { (least[$0] ?? 0) >= (minimum[$0] ?? 0) - 0.5 })
                let again = widths(table, pageWidth: 1100)
                let grown = { (widths: [String: CGFloat]) in (widths["name"] ?? 0) + (widths["why"] ?? 0) }
                #expect(abs(grown(again) - grown(wide)) < 1 && fixed.allSatisfy { again[$0] == wide[$0] })
            }
        }

        /// Both lists' right-click menus have Get Info, which goes up to the window: Explorer's own Info window, for
        /// a suggestion's item, or for where a recorded item is now; for a change whose item is gone it is dimmed.
        /// To Review's menu has Show in Enclosing Folder too, as History's has.
        @Test func getInfoInEitherListIsExplorersOwnForTheSelectedItem() async throws {
            let world = TestWorld()
            let records = FilingRecords.inMemory()
            world.services.useFiling(records)
            let scratch = try BrowserScratch()
            try scratch.makeFolder("Downloads")
            try scratch.makeFolder("Documents/Bills")
            let bills = scratch.url.appendingPathComponent("Documents/Bills")
            let invoice = scratch.makeFile("Downloads/invoice.pdf")
            let moved = scratch.makeFile("Downloads/moved.pdf")
            let gone = scratch.makeFile("Downloads/gone.pdf")
            _ = await world.operations.file([.init(item: moved, kind: .move(into: bills, name: nil)), .init(item: gone, kind: .move(into: bills, name: nil))])
            await world.operations.idle()
            try FileManager.default.removeItem(at: bills.appendingPathComponent("gone.pdf"))
            await records.proposals.add([Proposal(by: "test model", item: invoice, action: .move, to: bills, reason: "a bill")])
            let controller = BrowserWindowController(services: world.services, location: .filing)
            defer { controller.window?.close() }
            let page = try #require(controller.content as? FilingViewController)
            page.reload()
            await page.loading?.value

            page.reviewTable.selectRowIndexes([try row(of: page, file: "invoice.pdf")], byExtendingSelection: false)
            let menu = try #require(page.reviewTable.onMenu?() ?? nil)
            #expect(menu.item(withTitle: "Show in Enclosing Folder") != nil)
            let info = try #require(menu.item(withTitle: "Get Info"))
            #expect(info.action == #selector(BrowserWindowController.getInfo(_:)) && info.target == nil)
            // Nothing between the list and the window answers Get Info: it reaches the window.
            var responder: NSResponder? = page.reviewTable
            while let at = responder, !(at is BrowserWindowController) {
                #expect(!at.responds(to: #selector(BrowserWindowController.getInfo(_:))))
                responder = at.nextResponder
            }
            #expect(responder === controller)
            #expect(controller.validateUserInterfaceItem(info))
            controller.getInfo(info)
            #expect(world.info.requests.last?.map(\.path) == [invoice.path])

            // History: the moved file, where it is now; for the one that is gone, dimmed.
            page.setMode(.history)
            page.render()
            func select(_ name: String) throws -> NSMenu {
                let row = try #require(page.historyRows.firstIndex { row in
                    guard case .record(let id) = row, let record = page.record(id) else { return false }
                    return record.action == .move && record.toURL.lastPathComponent == name
                })
                page.historyTable.selectRowIndexes([row], byExtendingSelection: false)
                return try #require(page.historyTable.onMenu?() ?? nil)
            }
            let historyInfo = try #require(try select("moved.pdf").item(withTitle: "Get Info"))
            #expect(historyInfo.isEnabled && historyInfo.target == nil)
            controller.getInfo(historyInfo)
            #expect(world.info.requests.last?.map(\.path) == [bills.appendingPathComponent("moved.pdf").path])
            let goneMenu = try select("gone.pdf")
            #expect(goneMenu.item(withTitle: "Get Info")?.isEnabled == false)
            #expect(goneMenu.item(withTitle: "Show in Enclosing Folder")?.isEnabled == false)
        }

        @Test func aRunThatWouldCostMoreThanALittleIsConfirmedFirst() async throws {
            let world = TestWorld()
            let scratch = try BrowserScratch()
            try scratch.makeFolder("Downloads")
            // 1,300 loose files: 7 requests of 200 to this model, about $1.56 at what a file usually costs with it.
            for number in 0..<1_300 { scratch.makeFile("Downloads/file \(number).txt") }
            let model = PageModel([])
            world.services.useFiling(asking(scratch, model: model, key: "sk-test"))
            let page = FilingViewController(services: world.services)
            page.loadViewIfNeeded()
            // Cancel: nothing is sent.
            world.windows.answers = [.alertSecondButtonReturn]
            page.startSuggesting()
            await page.suggesting?.value
            #expect(world.windows.asked.last?.messageText == "This takes about 7 requests: roughly $1.56")
            #expect(model.asked == 0 && page.noteLabel.stringValue == "Nothing was asked.")
            // Go ahead: it asks (and, getting no answers, asks once more).
            world.windows.answers = [.alertFirstButtonReturn]
            page.startSuggesting()
            await page.suggesting?.value
            #expect(model.asked == 14)
            #expect(page.bannerLabel.stringValue.contains("1300 got no answer") || page.bannerLabel.stringValue.contains("1,300 got no answer"))
        }
    }
}

/// A Trash that takes nothing in until it is let go: a filing that sends something to it stays under way for as
/// long as a test wants. (Its own lock, off the main thread: the filing's moves are made there.)
private nonisolated final class HeldTrash: @unchecked Sendable {
    private let lock = NSLock()
    private var reached = false
    private let go = DispatchSemaphore(value: 0)

    var isReached: Bool { lock.withLock { reached } }

    /// Lets the filing go on, and whatever comes to the Trash after it.
    func letGo() { go.signal() }

    func trasher(_ real: @escaping FileOperations.Trasher) -> FileOperations.Trasher {
        { url in
            self.lock.withLock { self.reached = true }
            self.go.wait()
            self.go.signal()
            return try real(url)
        }
    }
}
