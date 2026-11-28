import Foundation
import Testing
@testable import ExplorerCore

/// The filing assistant on a made-up home in a scratch folder, with a stand-in model: what it is shown, and
/// what of its answers becomes proposals.
@Suite struct FilingAssistantTests {
    /// A small home: two clients' folders, a bills folder, and loose files in Downloads and on the Desktop.
    final class Home {
        let root: URL
        let home: URL
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("filing-assistant-\(UUID().uuidString)", isDirectory: true)
            home = root.appendingPathComponent("alex", isDirectory: true)
            let day = Date(timeIntervalSince1970: 1_790_000_000)
            func make(_ path: String, _ text: String?, data: Data? = nil, age: Double = 0) throws {
                let url = home.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try (data ?? Data((text ?? "").utf8)).write(to: url)
                try FileManager.default.setAttributes([.modificationDate: day.addingTimeInterval(age)], ofItemAtPath: url.path)
            }
            try make("Clients/Birch Dental/Invoices/Invoice 101 Birch Dental.pdf", "Invoice 101 for Birch Dental, logo work", age: -300)
            try make("Clients/Birch Dental/Invoices/Invoice 102 Birch Dental.pdf", "Invoice 102 for Birch Dental, signage", age: -200)
            try make("Clients/Willow Press/Projects/mural/brief.pdf", "Willow Press mural brief", age: -100)
            try make("Home/Bills/Water bill 2026-09.pdf", "Water bill for September", age: -50)
            try make("Library/Caches/thing.txt", "not filing")
            try make(".hidden/secret.txt", "hidden")
            try make("Downloads/Invoice 103 Birch Dental.pdf", "Invoice 103 for Birch Dental, brochure")
            try make("Downloads/Water bill 2026-10.pdf", "Water bill for October")
            try make("Downloads/Water bill 2026-09 (1).pdf", "Water bill for September")
            try make("Downloads/empty.txt", "")
            try make("Downloads/scan0042.pdf", nil, data: Data([0, 1, 2, 3]))
            try make("Desktop/notes.txt", "  some\n\n  jottings  ")
            try make("Downloads/Subfolder/inside.txt", "a folder among the loose files")
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        func survey() -> HomeSurvey { HomeSurvey.make(home: home, reading: .bytes) }
    }

    /// A model that answers from a list, one reply per request, and keeps what it was asked.
    final class StandIn: FilingModel, @unchecked Sendable {
        let name = "stand-in"
        let price: (input: Double, cached: Double, output: Double)? = (2.0, 0.1, 10.0)
        var replies: [[[String: String]]]
        var asked: [String] = []
        let pause: Duration
        init(_ replies: [[[String: String]]], pause: Duration = .zero) {
            self.replies = replies
            self.pause = pause
        }

        func answer(_ request: String, schema: Data) async throws -> FilingReply {
            asked.append(request)
            if pause > .zero { try await Task.sleep(for: pause) }
            let files = replies.isEmpty ? [] : replies.removeFirst()
            let text = String(decoding: try JSONSerialization.data(withJSONObject: ["files": files]), as: UTF8.self)
            return FilingReply(text: text, model: name, inputTokens: 1_000_000, cachedTokens: 0, outputTokens: 100_000)
        }
    }

    static func answer(_ file: String, _ action: String, _ to: String = "", _ reason: String = "why") -> [String: String] {
        ["file": file, "action": action, "to": to, "reason": reason]
    }

    @Test func wordsAreTheLabsWords() {
        #expect(FolderShortlist.words("Invoice 18946 Fallow-Outfitters.pdf, the NEW one") == ["invoice", "18946", "fallow", "outfitters", "one"])
        #expect(FolderShortlist.words("Ünïcode café ab") == ["code", "caf"])
    }

    @Test func theSurveyReadsKeptFoldersAndLooseFilesOnly() throws {
        let home = try Home()
        let survey = home.survey()
        #expect(survey.order == ["Clients", "Clients/Birch Dental", "Clients/Birch Dental/Invoices", "Clients/Willow Press",
                                 "Clients/Willow Press/Projects", "Clients/Willow Press/Projects/mural", "Home", "Home/Bills"])
        // Desktop before Downloads, then in order of name without regard to case; the folder in Downloads is loose too.
        #expect(survey.loose.map(\.path) == ["Downloads/empty.txt", "Downloads/Invoice 103 Birch Dental.pdf", "Desktop/notes.txt",
                                            "Downloads/scan0042.pdf", "Downloads/Subfolder", "Downloads/Water bill 2026-09 (1).pdf",
                                            "Downloads/Water bill 2026-10.pdf"])
        let byName = Dictionary(uniqueKeysWithValues: survey.loose.map { ($0.name, $0) })
        #expect(byName["Water bill 2026-09 (1).pdf"]?.identicalTo == "Home/Bills/Water bill 2026-09.pdf")
        #expect(byName["Water bill 2026-10.pdf"]?.identicalTo == nil)
        #expect(byName["scan0042.pdf"]?.unreadable == true)
        #expect(byName["empty.txt"]?.unreadable == false)
        #expect(byName["notes.txt"]?.text == "some jottings")
    }

    @Test func thePromptIsTheLabsPrompt() throws {
        let home = try Home()
        let survey = home.survey()
        let text = FilingPrompt.text(for: survey.loose, survey: survey, shortlist: FolderShortlist(survey), proposed: ["Clients/Oak Cafe"])
        #expect(text.hasPrefix(FilingPrompt.bare + "\n\n" + FilingPrompt.rules + "\n\n" + FilingPrompt.format + "\n\nTHE TOP OF THE HOME FOLDER"))
        #expect(FilingPrompt.rules.components(separatedBy: "\n").count == 5)
        #expect(text.contains("\nClients/  (no files of its own, 2 folders in it)\n"))
        #expect(text.contains("\nHome/Bills/  (1 file, newest: Water bill 2026-09.pdf)\n"))
        #expect(text.contains("\nClients/Birch Dental/Invoices/  (2 files)\n    Invoice 102 Birch Dental.pdf\n    Invoice 101 Birch Dental.pdf\n"))
        #expect(text.contains("\nNEW FOLDERS ALREADY PROPOSED FOR EARLIER FILES (use one of these when a file belongs in it)\nClients/Oak Cafe\n\nLOOSE FILES\n"))
        #expect(text.contains("\nDownloads/Water bill 2026-09 (1).pdf\n    changed "))
        #expect(text.contains("\n    identical to the filed file Home/Bills/Water bill 2026-09.pdf\n"))
        #expect(text.contains("; empty file\n"))
        #expect(text.contains("; nothing in it could be read (a scan or a picture)\n"))
        #expect(text.hasSuffix("    says: Water bill for October"))
        #expect(text.contains("\nDownloads/Subfolder/\n    changed "))
        #expect(text.contains("; a folder holding 1 file\n    holds: inside.txt\n"))
        #expect(!text.contains("Library") && !text.contains("hidden"))
    }

    @Test func answersBecomeProposalsAfterTheProgramsOwnChecks() async throws {
        let home = try Home()
        let survey = home.survey()
        let model = StandIn([
            [Self.answer("Downloads/empty.txt", "trash", "", "empty"),
             Self.answer("Downloads/Invoice 103 Birch Dental.pdf", "move", "clients/birch dental/invoices/", "invoice"),
             Self.answer("Downloads/notes.txt", "move", "Clients/Oak Cafe/Notes", "a new client")],
            [Self.answer("Downloads/scan0042.pdf", "move", "Downloads/Scans", "scans"),
             Self.answer("Downloads/Water bill 2026-09 (1).pdf", "trash", "", "a copy"),
             Self.answer("Downloads/Water bill 2026-10.pdf", "move", "../Bills", "bill"),
             Self.answer("Downloads/nothing.pdf", "leave", "", "?")],
        ])
        let run = await FilingAssistant.run(survey: survey, model: model, batchSize: 3)
        #expect(model.asked.count == 3)
        // The new folder of the first batch is listed for the second.
        #expect(!model.asked[0].contains("NEW FOLDERS ALREADY PROPOSED"))
        #expect(model.asked[1].contains("NEW FOLDERS ALREADY PROPOSED FOR EARLIER FILES (use one of these when a file belongs in it)\nClients/Oak Cafe/Notes\n"))
        let byName = Dictionary(uniqueKeysWithValues: run.proposals.map { ($0.itemURL.lastPathComponent, $0) })
        // No Trash for a file that is no copy; a kept folder written in another case is that folder.
        #expect(byName["empty.txt"]?.action == .leave)
        #expect(byName["Invoice 103 Birch Dental.pdf"]?.to == home.home.appendingPathComponent("Clients/Birch Dental/Invoices").standardized.path)
        // Desktop/notes.txt was answered as Downloads/notes.txt: the only loose file of that name.
        #expect(byName["notes.txt"]?.to == home.home.appendingPathComponent("Clients/Oak Cafe/Notes").standardized.path)
        #expect(byName["Water bill 2026-09 (1).pdf"]?.action == .trash)
        #expect(byName["scan0042.pdf"] == nil && byName["Water bill 2026-10.pdf"] == nil)
        #expect(run.proposals.allSatisfy { $0.by == "stand-in" && $0.batch == run.id })
        #expect(Set(run.setAside.map(\.why)) == ["The Trash is only for exact copies of kept files", "Not a folder files can be filed in",
                                               "No loose file has that name"])
        #expect(run.setAside.count == 4)
        // Three requests of a million tokens in and 100,000 out, at $2 and $10 a million.
        #expect(abs((run.cost ?? 0) - 9.0) < 0.0001)
        #expect(!run.stopped && run.failedCalls == 0)
    }

    @Test func droppedFilesAreLooseWhereverTheyAre() throws {
        let home = try Home()
        let outside = home.root.appendingPathComponent("Elsewhere/Invoice 104 Birch Dental.pdf")
        try FileManager.default.createDirectory(at: outside.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("Invoice 104 for Birch Dental".utf8).write(to: outside)
        let kept = home.home.appendingPathComponent("Home/Bills/Water bill 2026-09.pdf")
        let survey = HomeSurvey.make(home: home.home, extra: [kept, outside, home.home.appendingPathComponent("Home")], reading: .bytes)
        let byPath = Dictionary(uniqueKeysWithValues: survey.loose.map { ($0.path, $0) })
        // Inside the home: its path from the home, and not a copy of itself (its twin in Downloads still is one).
        #expect(byPath["Home/Bills/Water bill 2026-09.pdf"]?.identicalTo == nil)
        #expect(byPath["Downloads/Water bill 2026-09 (1).pdf"]?.identicalTo == "Home/Bills/Water bill 2026-09.pdf")
        // Outside it: its whole path. A dropped folder is placed whole.
        #expect(byPath[outside.standardized.path]?.text == "Invoice 104 for Birch Dental")
        #expect(byPath["Home"]?.isFolder == true && byPath["Home"]?.files == 1)
        #expect(survey.loose.count == 10)
        #expect(survey.url(of: byPath[outside.standardized.path]!) == outside.standardized)
    }

    @Test func aLooseFolderIsShownWithWhatItHoldsAndPlacedWhole() async throws {
        let home = try Home()
        let trip = home.home.appendingPathComponent("Downloads/Lisbon trip")
        try FileManager.default.createDirectory(at: trip.appendingPathComponent("Day 2"), withIntermediateDirectories: true)
        for name in ["Hotel booking.pdf", "Map.pdf", "Day 2/Tram.jpg"] { try Data("x".utf8).write(to: trip.appendingPathComponent(name)) }
        let survey = home.survey()
        let folder = try #require(survey.loose.first { $0.path == "Downloads/Lisbon trip" })
        #expect(folder.isFolder && folder.files == 3 && folder.text == "Day 2, Hotel booking.pdf, Map.pdf")
        let text = FilingPrompt.looseFiles([folder])
        #expect(text.hasSuffix("\nDownloads/Lisbon trip/\n    changed \(FilingPrompt.day(folder.modified)); a folder holding 3 files\n    holds: Day 2, Hotel booking.pdf, Map.pdf"))
        // Moved whole; never to the Trash; never into itself.
        for (answer, expected) in [(Self.answer("Downloads/Lisbon trip/", "move", "Travel/Lisbon"), Proposal.Action.move),
                                   (Self.answer("Downloads/Lisbon trip", "trash"), .leave)] {
            let run = await FilingAssistant.run(survey: survey, model: StandIn([[answer]]), only: ["Downloads/Lisbon trip"])
            #expect(run.proposals.map(\.action) == [expected])
        }
        let inside = await FilingAssistant.run(survey: survey, model: StandIn([[Self.answer("Downloads/Lisbon trip", "move", "Downloads/Lisbon trip/Day 2")]]),
                                               only: ["Downloads/Lisbon trip"])
        #expect(inside.proposals.isEmpty && inside.setAside.count == 1)
    }

    @Test func stoppingEndsTheRunBetweenRequests() async throws {
        let home = try Home()
        let survey = home.survey()
        let model = StandIn([], pause: .milliseconds(200))
        let task = Task { await FilingAssistant.run(survey: survey, model: model, batchSize: 1) }
        task.cancel()
        let run = await task.value
        #expect(run.stopped)
        #expect(run.calls.count < survey.loose.count)
    }

    @Test func aRunIsKeptWholeInAFileOfItsOwn() async throws {
        let home = try Home()
        let folder = home.root.appendingPathComponent("Filing Runs", isDirectory: true)
        let store = FilingRunStore(folder: folder)
        let run = await FilingAssistant.run(survey: home.survey(), model: StandIn([[Self.answer("Downloads/empty.txt", "leave")]]))
        let file = try #require(await store.keep(run))
        #expect(store.file(of: run) == file)
        let read = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        let calls = read?["calls"] as? [[String: Any]]
        #expect((calls?.first?["request"] as? String)?.hasPrefix(FilingPrompt.bare) == true)
        #expect(((calls?.first?["reply"] as? [String: Any])?["text"] as? String)?.contains("empty.txt") == true)
    }
}
