import ExplorerCore
import Foundation
import Testing
@testable import ExplorerApp

/// What the asking has cost and the month's limit: the record in a scratch file, the limit in memory.
@Suite struct FilingMoneyTests {
    /// A run of `requests` requests that cost `cost` dollars (nil: a model with no listed price).
    nonisolated final class Priced: FilingModel, @unchecked Sendable {
        let name: String
        let price: (input: Double, cached: Double, output: Double)?
        init(_ name: String, dollarsARequest: Double?) {
            self.name = name
            // One request of a million fresh tokens in, none out.
            price = dollarsARequest.map { ($0, 0, 0) }
        }
        /// "Leave" for every loose file the request names.
        func answer(_ request: String, schema: Data) async throws -> FilingReply {
            let files = request.components(separatedBy: "LOOSE FILES\n").last?.split(separator: "\n").filter { !$0.hasPrefix(" ") } ?? []
            let items = files.map { "{\"file\":\"\($0)\",\"action\":\"leave\",\"to\":\"\",\"reason\":\"\"}" }
            return FilingReply(text: "{\"files\":[" + items.joined(separator: ",") + "]}", model: name, inputTokens: 1_000_000)
        }
    }

    /// A run about `files` loose files.
    private func run(_ model: Priced, files: Int = 1) async throws -> FilingRun {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("filing-money-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Downloads"), withIntermediateDirectories: true)
        for number in 1...files { try Data("a".utf8).write(to: home.appendingPathComponent("Downloads/file \(number).pdf")) }
        return await FilingAssistant.run(survey: HomeSurvey.make(home: home, reading: .bytes), model: model)
    }

    @Test func whatRunsCostIsWrittenDownAndAddedUpByMonth() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("filing-spend-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let money = FilingMoney(file: file, limit: { 10 }, saveLimit: { _ in })
        let january = Date(timeIntervalSince1970: 1_800_000_000)
        let march = january.addingTimeInterval(60 * 24 * 3600)
        let sol = Priced("gpt-6.2-sol", dollarsARequest: 0.06)
        money.record(try await run(sol), automatic: true, at: january)
        money.record(try await run(sol), automatic: false, at: january)
        money.record(try await run(sol), automatic: true, at: march)
        #expect(abs(money.spent(inMonthOf: january) - 0.12) < 0.0001)
        #expect(abs(money.spent(inMonthOf: january, automaticOnly: true) - 0.06) < 0.0001)
        #expect(abs(money.spent(inMonthOf: march) - 0.06) < 0.0001)
        // Read again from the file (Explorer started again).
        let again = FilingMoney(file: file, limit: { 10 }, saveLimit: { _ in })
        #expect(abs(again.spent(inMonthOf: january) - 0.12) < 0.0001)
        #expect(try String(contentsOf: file, encoding: .utf8).split(separator: "\n").count == 3)
    }

    /// Answers its first request and fails every later one, as when a run is stopped or the server goes away.
    nonisolated final class FirstOnly: FilingModel, @unchecked Sendable {
        let name: String
        let price: (input: Double, cached: Double, output: Double)?
        // The lock guards `count`.
        private let lock = NSLock()
        private var count = 0
        init(_ name: String, dollarsARequest: Double?) {
            self.name = name
            price = dollarsARequest.map { ($0, 0, 0) }
        }
        func answer(_ request: String, schema: Data) async throws -> FilingReply {
            let first = lock.withLock { () -> Bool in
                count += 1
                return count == 1
            }
            guard first else { throw CocoaError(.fileReadUnknown) }
            let files = request.components(separatedBy: "LOOSE FILES\n").last?.split(separator: "\n").filter { !$0.hasPrefix(" ") } ?? []
            let items = files.map { "{\"file\":\"\($0)\",\"action\":\"leave\",\"to\":\"\",\"reason\":\"\"}" }
            return FilingReply(text: "{\"files\":[" + items.joined(separator: ",") + "]}", model: name, inputTokens: 1_000_000)
        }
    }

    /// A run whose later requests were never answered asked about what the answered ones asked about, not about
    /// every loose file it set out with: that many are counted for a model with no listed price, and that many
    /// teach what an item costs.
    @Test func aRunCutShortIsCountedForWhatWasAnswered() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("filing-money-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Downloads"), withIntermediateDirectories: true)
        for number in 1...100 { try Data("a".utf8).write(to: home.appendingPathComponent("Downloads/file \(number).pdf")) }
        let survey = HomeSurvey.make(home: home, reading: .bytes)
        // A model asked 40 at a time: the first request is answered, the others fail.
        let unpriced = await FilingAssistant.run(survey: survey, model: FirstOnly("some/other-model", dollarsARequest: nil))
        let answered = Set(unpriced.calls.filter { $0.reply != nil }.flatMap(\.files)).count
        #expect(unpriced.looseFiles == 100 && answered == FilingAssistant.batchSize && unpriced.calls.contains { $0.reply == nil })
        let money = FilingMoney.inMemory()
        let january = Date(timeIntervalSince1970: 1_800_000_000)
        money.record(unpriced, automatic: false, at: january)
        // No listed price: what asking about that many usually costs, not about all hundred.
        #expect(abs(money.spent(inMonthOf: january) - Double(answered) * 0.002) < 0.000001)
        // A priced model: its cost is for the answered request, and so is what an item is taken to cost.
        let priced = await FilingAssistant.run(survey: survey, model: FirstOnly("some/priced-model", dollarsARequest: 0.08))
        let learning = FilingMoney.inMemory()
        learning.record(priced, automatic: false, at: january)
        #expect(abs(learning.perItem(model: "some/priced-model") - 0.08 / Double(answered)) < 0.000001)
    }

    /// Writes one answer of each request and then loses the connection.
    nonisolated final class PartWay: FilingModel, @unchecked Sendable {
        let name = "gpt-6.2-sol"
        let price: (input: Double, cached: Double, output: Double)? = (2.0, 0.1, 10.0)
        func answer(_ request: String, schema: Data) async throws -> FilingReply { throw URLError(.networkConnectionLost) }
        func answering(_ request: String, schema: Data) -> AsyncThrowingStream<FilingPiece, Error> {
            let files = request.components(separatedBy: "LOOSE FILES\n").last?.split(separator: "\n").filter { !$0.hasPrefix(" ") } ?? []
            return AsyncThrowingStream { continuation in
                if let first = files.first {
                    continuation.yield(.text("{\"files\":[{\"file\":\"\(first)\",\"action\":\"leave\",\"to\":\"\",\"reason\":\"\"},"))
                }
                continuation.finish(throwing: URLError(.networkConnectionLost))
            }
        }
    }

    /// A run none of whose requests got a reply, though each had begun to be answered, was paid for: it is written
    /// down, at what the lengths tell, and counts toward the month's limit. (It was not written down at all.) As
    /// an estimate it teaches nothing about what an item costs.
    @Test func aRunWhoseRequestsEndedPartWayIsWrittenDown() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("filing-money-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Downloads"), withIntermediateDirectories: true)
        for number in 1...30 { try Data("a".utf8).write(to: home.appendingPathComponent("Downloads/file \(number).pdf")) }
        let run = await FilingAssistant.run(survey: HomeSurvey.make(home: home, reading: .bytes), model: PartWay(), deliver: { _ in })
        #expect(!run.calls.isEmpty && run.calls.allSatisfy { $0.reply == nil && $0.partial != nil })
        let estimated = try #require(run.estimatedPart)
        #expect(estimated > 0 && run.cost == estimated)
        let money = FilingMoney.inMemory(limit: estimated / 2)
        let january = Date(timeIntervalSince1970: 1_800_000_000)
        money.record(run, automatic: false, at: january)
        #expect(abs(money.spent(inMonthOf: january) - estimated) < 0.0000001 && money.isReached(inMonthOf: january))
        #expect(money.perItem(model: "gpt-6.2-sol") == 0.0012)
    }

    /// Answers with something that cannot be used, as a server does that cut the answer off, and says what the
    /// request used.
    nonisolated final class CutOff: FilingModel, @unchecked Sendable {
        struct Unusable: FilingFailurePaid, CustomStringConvertible {
            let used: FilingUsed?
            var description: String { "The answer could not be read: it was cut off" }
        }
        let name = "some/short-model"
        let price: (input: Double, cached: Double, output: Double)? = (2.0, 0.1, 10.0)
        func answer(_ request: String, schema: Data) async throws -> FilingReply {
            throw Unusable(used: FilingUsed(inputTokens: 3_000, cachedTokens: 1_000, outputTokens: 500))
        }
    }

    /// A run whose requests were answered with something that could not be used (cut off at the model's limit) was
    /// paid for: it is written down at what the server said it used and counts toward the month's limit. (It was
    /// not written down, and Explorer, asking again by itself every half hour, never reached its limit.)
    @Test func aRunWhoseAnswersCouldNotBeUsedIsWrittenDownAtWhatItUsed() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("filing-money-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Downloads"), withIntermediateDirectories: true)
        for number in 1...30 { try Data("a".utf8).write(to: home.appendingPathComponent("Downloads/file \(number).pdf")) }
        let run = await FilingAssistant.run(survey: HomeSurvey.make(home: home, reading: .bytes), model: CutOff(), deliver: { _ in })
        #expect(!run.calls.isEmpty && run.calls.allSatisfy { $0.reply == nil && $0.used != nil })
        let cost = try #require(run.cost)
        #expect(cost > 0 && run.estimatedPart == nil)
        let money = FilingMoney.inMemory(limit: cost / 2)
        let january = Date(timeIntervalSince1970: 1_800_000_000)
        money.record(run, automatic: true, at: january)
        #expect(abs(money.spent(inMonthOf: january) - cost) < 0.0000001 && money.isReached(inMonthOf: january))
    }

    @Test func whatAnItemCostsIsLearntFromTheLargerRunsHere() async throws {
        let money = FilingMoney.inMemory()
        // Before any run: what the lab measured, for the model asked 200 items a request (under any server's name
        // for it), for a model asked 40, and for the cheap one.
        #expect(money.perItem(model: "gpt-6.2-sol") == 0.0012 && money.perItem(model: "openai/gpt-6.2-sol") == 0.0012)
        #expect(money.perItem(model: "some/other-model") == 0.002 && money.perItem(model: "gpt-6-luna") == 0.0001)
        #expect(abs(money.estimate(items: 1_000, model: "gpt-6.2-sol") - 1.2) < 0.0001 && money.estimate(items: -3, model: "gpt-6.2-sol") == 0)
        // A run about one file teaches nothing: a file asked about alone costs far more than one of many.
        money.record(try await run(Priced("gpt-6.2-sol", dollarsARequest: 0.03)), automatic: false)
        #expect(money.perItem(model: "gpt-6.2-sol") == 0.0012)
        // Runs about 25 and 75 files, a request each, that cost 3 and 5 cents: 0.08 cents a file.
        money.record(try await run(Priced("gpt-6.2-sol", dollarsARequest: 0.03), files: 25), automatic: false)
        money.record(try await run(Priced("gpt-6.2-sol", dollarsARequest: 0.05), files: 75), automatic: false)
        #expect(abs(money.perItem(model: "gpt-6.2-sol") - 0.0008) < 0.00001 && money.perItem(model: "openai/gpt-6.2-sol") == 0.0012)
        // A model with no listed price is counted at the usual price for what it asked about, and teaches nothing.
        money.record(try await run(Priced("local-model", dollarsARequest: nil), files: 30), automatic: true)
        #expect(abs(money.spent(automaticOnly: true) - 0.06) < 0.0001 && money.perItem(model: "local-model") == 0.002)
    }

    @Test func aLineWrittenBeforeItemsWereCountedIsStillRead() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("filing-spend-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("{\"automatic\":false,\"cost\":0.94,\"items\":480,\"model\":\"gpt-6.2-sol\",\"requests\":13,\"time\":\"2026-11-29T03:50:00Z\"}\n".utf8).write(to: file)
        let money = FilingMoney(file: file, limit: { 10 }, saveLimit: { _ in })
        // What it cost counts; what an item costs is not learnt from it (its requests were of another size).
        #expect(abs(money.spent(inMonthOf: Date(timeIntervalSince1970: 1_795_924_200)) - 0.94) < 0.0001)
        #expect(money.perItem(model: "gpt-6.2-sol") == 0.0012)
    }

    @Test func theLimitIsKeptAndSaidInDollars() {
        let money = FilingMoney.inMemory(limit: 5)
        #expect(money.limit == 5)
        money.limit = 20
        #expect(money.limit == 20)
        money.limit = -3
        #expect(money.limit == 0)
        #expect(FilingMoney.said(1.2) == "$1.20" && FilingMoney.said(0.004) == "under 1¢" && FilingMoney.said(0) == "$0" && FilingMoney.said(10) == "$10")
        #expect(FilingMoney.limits.contains(FilingMoney.defaultLimit) && FilingMoney.limits.last == 0)
    }
}
