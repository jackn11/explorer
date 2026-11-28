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
                                          setup: .inMemory(key: key), model: { _, _ in model })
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
            await page.suggesting?.value
            #expect(model.asked == 1)
            #expect(page.proposals.count == 2)
            let bill = try #require(page.proposals.first { $0.action == .move })
            #expect(bill.to == bills.standardized.path && bill.by == "gpt-6.2-sol")
            #expect(page.ticked == [bill.id])
            #expect(page.bannerLabel.stringValue.hasPrefix("Suggested places for 1 of 2 loose files; 1 best left where it is. gpt-6.2-sol"))
            #expect(page.bannerAction == .showRecord && !page.banner.isHidden)
            #expect(page.bannerUndo.title == "Show Record" && page.bannerUndo.isEnabled)
            let file = try #require(page.lastRunFile)
            #expect(FileManager.default.fileExists(atPath: file.path))
            #expect(page.progressBar.isHidden && page.stopButton.isHidden && page.suggestButton.isEnabled)
            // Nothing moved.
            #expect(names(in: scratch.url.appendingPathComponent("Downloads")) == ["Water bill.pdf", "jottings.txt"])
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
            #expect(page.bannerLabel.stringValue == "Suggest Places needs an OpenAI key." && !page.banner.isHidden)
        }

        @Test func theSheetAsksForAKeyOnlyWhenNoneIsKept() throws {
            let sheet = FilingAskSheet(choice: .cheaper, hasKey: false, looseCount: 3)
            sheet.loadViewIfNeeded()
            #expect(!sheet.suggestButton.isEnabled)
            #expect(sheet.modelPopup.indexOfSelectedItem == 1)
            var answer: FilingAskSheet.Answer?
            sheet.onDone = { answer = $0 }
            sheet.keyField.stringValue = "  sk-new  "
            sheet.keyChanged(nil)
            #expect(sheet.suggestButton.isEnabled)
            sheet.confirm(nil)
            #expect(answer?.key == "sk-new" && answer?.choice == .cheaper)

            let kept = FilingAskSheet(choice: .best, hasKey: true, looseCount: 3)
            kept.loadViewIfNeeded()
            #expect(kept.suggestButton.isEnabled)
            kept.onDone = { answer = $0 }
            kept.confirm(nil)
            #expect(answer?.key == nil && answer?.choice == .best)

            let none = FilingAskSheet(choice: .best, hasKey: true, looseCount: 0)
            none.loadViewIfNeeded()
            #expect(!none.suggestButton.isEnabled)
        }
    }
}
