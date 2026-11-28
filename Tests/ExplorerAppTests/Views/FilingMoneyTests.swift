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
        func answer(_ request: String, schema: Data) async throws -> FilingReply {
            FilingReply(text: "{\"files\":[{\"file\":\"Downloads/a.pdf\",\"action\":\"leave\",\"to\":\"\",\"reason\":\"\"}]}", model: name, inputTokens: 1_000_000)
        }
    }

    private func run(_ model: Priced) async throws -> FilingRun {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("filing-money-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Downloads"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: home.appendingPathComponent("Downloads/a.pdf"))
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

    @Test func whatARequestCostsIsLearntFromTheRunsHere() async throws {
        let money = FilingMoney.inMemory()
        // Before any run: what the lab measured.
        #expect(money.perRequest(model: "gpt-6.2-sol") == 0.08 && money.perRequest(model: "gpt-6-luna") == 0.005)
        #expect(money.perRequest(model: "some/other-model") == 0.08)
        money.record(try await run(Priced("gpt-6.2-sol", dollarsARequest: 0.03)), automatic: false)
        money.record(try await run(Priced("gpt-6.2-sol", dollarsARequest: 0.05)), automatic: false)
        #expect(abs(money.perRequest(model: "gpt-6.2-sol") - 0.04) < 0.0001)
        // A model with no listed price is counted at the usual price, and teaches nothing.
        money.record(try await run(Priced("local-model", dollarsARequest: nil)), automatic: true)
        #expect(abs(money.spent(automaticOnly: true) - 0.08) < 0.0001 && money.perRequest(model: "local-model") == 0.08)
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
