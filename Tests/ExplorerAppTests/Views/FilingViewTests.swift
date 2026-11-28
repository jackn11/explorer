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

            // The photo is unticked: it stays, and is not suggested again.
            let photoID = try #require(page.proposals.first { $0.itemURL.lastPathComponent == "photo.jpg" }?.id)
            page.setTicked([photoID], false)
            #expect(page.fileButton.title == "File 3 Items")
            page.fileTicked(nil)
            await page.working?.value
            #expect(names(in: bills) == ["invoice.pdf"])
            #expect(names(in: taxes) == ["receipt.pdf"])
            #expect(names(in: downloads) == ["photo.jpg", "notes.txt"])
            #expect(world.trash.names == ["Setup.dmg"])
            #expect(page.bannerLabel.stringValue.hasPrefix("Filed 3 items. Made 1 new folder."))
            #expect(!page.banner.isHidden && page.canUndoLastFiling)
            let decided = await records.proposals.all()
            #expect(decided.first { $0.proposal.id == photoID }?.decided?.decision == .declined)
            #expect(await records.proposals.pending().isEmpty)
            let declinedAgain = await records.proposals.add([Proposal(by: "test model", item: photo, action: .move, to: bills, reason: "again")])
            #expect(declinedAgain.isEmpty)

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
            let (world, page, scratch, records) = try setUp()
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

            // Put Back one: it goes back to Downloads, written down as a change of its own.
            let q1 = try #require(moves.first { $0.toURL.lastPathComponent == "q1.pdf" })
            let row = try #require(page.historyRows.firstIndex(of: .record(q1.id)))
            page.historyTable.selectRowIndexes([row], byExtendingSelection: false)
            #expect(page.putBackButton.isEnabled)
            page.putBackSelected(nil)
            await page.working?.value
            #expect(names(in: downloads) == ["q1.pdf"])
            #expect(page.records.count == 4)
            #expect(page.records.first?.reason?.hasPrefix("Put back") == true)

            // Undo Whole Filing for the rest: q2 back, and the folder the filing made goes to the Trash.
            let q2 = try #require(page.records.first { $0.action == .move && $0.toURL.lastPathComponent == "q2.pdf" && $0.reason == "quarterly report" })
            let other = try #require(page.historyRows.firstIndex(of: .record(q2.id)))
            page.historyTable.selectRowIndexes([other], byExtendingSelection: false)
            #expect(page.undoFilingButton.isEnabled)
            page.undoSelectedFiling(nil)
            await page.working?.value
            #expect(names(in: downloads) == ["q1.pdf", "q2.pdf"])
            #expect(!FileManager.default.fileExists(atPath: reports.path))
            #expect(world.trash.names == ["Reports"])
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
    }
}
