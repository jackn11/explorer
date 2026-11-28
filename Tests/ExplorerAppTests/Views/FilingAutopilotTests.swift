import ExplorerCore
import ExplorerSystem
import Foundation
import Testing
@testable import ExplorerApp

/// Suggest Places without pressing it, and files dropped on the Filing page: a scratch home, a stand-in model,
/// records in memory.
@Suite struct FilingAutopilotTests {
    /// Answers "leave" for every loose file in each request, and keeps the requests; can be made to fail.
    nonisolated final class Model: FilingModel, @unchecked Sendable {
        let name = "stand-in"
        let price: (input: Double, cached: Double, output: Double)? = nil
        var asked: [String] = []
        var fails = false

        func answer(_ request: String, schema: Data) async throws -> FilingReply {
            asked.append(request)
            if fails { throw OpenAIFiling.Failure.refused(status: 401, detail: "Incorrect API key") }
            let files = Self.files(in: request).map { ["file": $0, "action": "leave", "to": "", "reason": "unclear"] }
            return FilingReply(text: String(decoding: try JSONSerialization.data(withJSONObject: ["files": files]), as: UTF8.self), model: name)
        }

        /// The loose files a request names.
        static func files(in request: String) -> [String] {
            guard let range = request.range(of: "LOOSE FILES\n") else { return [] }
            return request[range.upperBound...].split(separator: "\n").filter { !$0.hasPrefix(" ") }.map(String.init)
        }
    }

    final class Home {
        let url: URL
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        init() throws {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("filing-autopilot-\(UUID().uuidString)", isDirectory: true)
            for folder in ["Downloads", "Desktop", "Documents/Bills", "Documents/Misc"] {
                try FileManager.default.createDirectory(at: url.appendingPathComponent(folder), withIntermediateDirectories: true)
            }
            try make("Documents/Bills/Gas.pdf", "gas bill", age: 900)
            try make("Downloads/Water.pdf", "water bill", age: 600)
            try make("Desktop/notes.txt", "notes", age: 600)
            try make("Downloads/new.pdf", "just arrived", age: 30)
            try make("Downloads/film.mov.crdownload", "half", age: 600)
            try FileManager.default.createDirectory(at: url.appendingPathComponent("Downloads/Trip photos"), withIntermediateDirectories: true)
            try make("Downloads/Trip photos/IMG_1.jpg", "photo", age: 900)
            try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(-900)],
                                                  ofItemAtPath: url.appendingPathComponent("Downloads/Trip photos").path)
        }
        deinit { try? FileManager.default.removeItem(at: url) }

        @discardableResult
        func make(_ path: String, _ text: String, age: Double) throws -> URL {
            let file = url.appendingPathComponent(path)
            try Data(text.utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(-age)], ofItemAtPath: file.path)
            return file
        }
    }

    private func setUp(_ home: Home, key: String? = "sk-test", automatic: Bool = true) -> (FilingAutopilot, Model, FilingRecords) {
        let model = Model()
        var records = FilingRecords.inMemory()
        records.asking = FilingAsking(home: home.url, reading: .bytes, runs: FilingRunStore(), setup: .inMemory(key: key, automatic: automatic),
                                      model: { _, _ in model })
        return (FilingAutopilot(filing: records, asking: records.asking!), model, records)
    }

    @Test func newSettledFilesAreAskedAboutOnce() async throws {
        let home = try Home()
        let (autopilot, model, records) = setUp(home)
        let run = try #require(await autopilot.check(now: home.start))
        #expect(model.asked.count == 1)
        // Settled for two minutes, not still downloading.
        #expect(Model.files(in: model.asked[0]) == ["Desktop/notes.txt", "Downloads/Trip photos/", "Downloads/Water.pdf"])
        #expect(run.proposals.count == 3)
        #expect(await records.proposals.pending().count == 3)
        // Nothing new: nothing is asked.
        #expect(await autopilot.check(now: home.start.addingTimeInterval(60)) == nil)
        #expect(model.asked.count == 1)
        // Five minutes on, the new file has settled and only it is asked about.
        _ = await autopilot.check(now: home.start.addingTimeInterval(300))
        #expect(model.asked.count == 2)
        #expect(Model.files(in: model.asked[1]) == ["Downloads/new.pdf"])
        // A file changed since it was asked about is new again.
        try home.make("Downloads/Water.pdf", "water bill, corrected", age: 0)
        _ = await autopilot.check(now: home.start.addingTimeInterval(600))
        #expect(model.asked.count == 3)
        #expect(Model.files(in: model.asked[2]) == ["Downloads/Water.pdf"])
    }

    @Test func nothingIsSentWithoutAKeyOrWithTheBoxUnticked() async throws {
        let home = try Home()
        let (noKey, model, _) = setUp(home, key: nil)
        #expect(await noKey.check(now: home.start) == nil)
        let (unticked, other, _) = setUp(home, automatic: false)
        #expect(await unticked.check(now: home.start) == nil)
        #expect(model.asked.isEmpty && other.asked.isEmpty)
    }

    @Test func aFailurePausesTheAskingForHalfAnHour() async throws {
        let home = try Home()
        let (autopilot, model, _) = setUp(home)
        model.fails = true
        let run = try #require(await autopilot.check(now: home.start))
        #expect(run.failedCalls == 1)
        #expect(autopilot.lastFailure?.contains("401") == true)
        #expect(await autopilot.check(now: home.start.addingTimeInterval(60)) == nil)
        #expect(model.asked.count == 1)
        model.fails = false
        _ = await autopilot.check(now: home.start.addingTimeInterval(31 * 60))
        #expect(model.asked.count == 2)
        #expect(autopilot.lastFailure == nil)
    }

    @Test func aRunOnThePageAndOneInTheBackgroundNeverAskAtOnce() async throws {
        let home = try Home()
        let (autopilot, model, records) = setUp(home)
        #expect(records.asking!.gate.take())
        #expect(await autopilot.check(now: home.start) == nil)
        records.asking!.gate.release()
        #expect(await autopilot.check(now: home.start) != nil)
        #expect(model.asked.count == 1)
    }

    @Test func aFileDroppedOnThePageIsAskedAboutWhereverItIs() async throws {
        let home = try Home()
        let (_, model, records) = setUp(home, automatic: false)
        let dropped = try home.make("Documents/Misc/Electricity.pdf", "electricity bill", age: 5)
        let world = TestWorld()
        world.services.useFiling(records)
        let page = FilingViewController(services: world.services)
        page.loadViewIfNeeded()
        page.suggest(for: [dropped])
        await page.suggesting?.value
        #expect(model.asked.count == 1)
        #expect(Model.files(in: model.asked[0]) == ["Documents/Misc/Electricity.pdf"])
        #expect(page.proposals.map(\.itemURL.lastPathComponent) == ["Electricity.pdf"])
        #expect(page.bannerLabel.stringValue.hasPrefix("Suggested places for 0 of 1 file; 1 best left where it is."))

        // A folder is asked about whole, with what it holds.
        page.suggest(for: [home.url.appendingPathComponent("Documents/Misc")])
        await page.suggesting?.value
        #expect(model.asked.count == 2)
        #expect(model.asked[1].contains("\nDocuments/Misc/\n    changed "))
        #expect(model.asked[1].contains("; a folder holding 1 file\n    holds: Electricity.pdf"))
    }
}
