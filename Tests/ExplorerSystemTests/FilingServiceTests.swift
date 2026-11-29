import ExplorerCore
import Foundation
import Testing
@testable import ExplorerSystem

/// A server, a key and a model's name: how a typed address is read, which servers plain http may reach, and
/// which way each server is asked. Every address and key is made up.
@Suite struct FilingServiceTests {
    @Test func aTypedAddressIsTidiedAndCheckedBeforeAKeyIsSentThere() {
        #expect(FilingService.address("https://api.openai.com/v1") == FilingService.openAI)
        #expect(FilingService.address("  https://openrouter.ai/api/v1/ \n") == FilingService.openRouter)
        // A whole address pasted from a server's documentation.
        #expect(FilingService.address("https://models.example/v1/chat/completions")?.absoluteString == "https://models.example/v1")
        #expect(FilingService.address("https://models.example/v1/responses/")?.absoluteString == "https://models.example/v1")
        // A model on this Mac or its own network may speak plain http; nothing across the internet may.
        for local in ["http://localhost:11434/v1", "http://127.0.0.1:1234/v1", "http://studio.local:8080/v1", "http://192.168.1.20:8000/v1",
                      "http://10.0.0.7/v1", "http://172.20.1.1/v1", "http://mini:1234/v1"] {
            #expect(FilingService.address(local)?.absoluteString == local, "\(local)")
        }
        for refused in ["http://models.example/v1", "http://8.8.8.8/v1", "http://172.32.0.1/v1", "ftp://models.example/v1", "models.example/v1",
                        "https://", "", "not an address", "https://models.example/v1?key=abc", "file:///tmp/v1"] {
            #expect(FilingService.address(refused) == nil, "\(refused)")
        }
    }

    @Test func openAIsOwnServerIsAskedItsOwnWayAndEveryOtherThroughChatCompletions() {
        let own = FilingService(server: FilingService.openAI, key: "sk-made-up", model: "gpt-6.2-sol", price: FilingPrice.listed(for: "gpt-6.2-sol"))
        let direct = own.asker()
        #expect(direct is OpenAIFiling)
        #expect((direct as? OpenAIFiling)?.endpoint.absoluteString == "https://api.openai.com/v1/responses")
        #expect(direct.name == "gpt-6.2-sol" && direct.price?.input == OpenAIFiling.Choice.best.price.input)

        let routed = FilingService(server: FilingService.openRouter, key: "sk-made-up", model: "openai/gpt-6.2-sol").asker()
        #expect((routed as? ChatFiling)?.endpoint.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
        #expect(routed.name == "openai/gpt-6.2-sol" && routed.price == nil)
        let local = FilingService(server: URL(string: "http://localhost:11434/v1")!, key: "none", model: "some-model").asker()
        #expect((local as? ChatFiling)?.endpoint.absoluteString == "http://localhost:11434/v1/chat/completions")
        #expect((routed as? ChatFiling)?.extra == nil && (local as? ChatFiling)?.extra == nil)

        // On bought credit a refusal for want of credit is told at once; only with credit bought in the last
        // minutes is the first one waited out.
        let onCredit = FilingService(server: FilingService.openRouter, key: "sk-made-up", model: "maker/small-model", onCredit: true)
        #expect((onCredit.asker() as? CreditFiling)?.waits == [])
        var justBought = onCredit
        justBought.awaitsCredit = true
        #expect((justBought.asker() as? CreditFiling)?.waits == CreditFiling.whileCreditArrives && CreditFiling.whileCreditArrives == [10, 15, 20])
        #expect(!onCredit.awaitsCredit && onCredit != justBought)

        // What else a request carries goes to the asker as it is.
        let more = #"{"provider":{"data_collection":"deny"}}"#
        let told = FilingService(server: FilingService.openRouter, key: "sk-made-up", model: "maker/small-model", request: more).asker()
        #expect((told as? ChatFiling)?.extra == more)
    }

    /// Answers with what it is given to throw, or with an empty list of files.
    struct Fixed: FilingModel {
        let name = "stand-in"
        let price: (input: Double, cached: Double, output: Double)? = (3.0, 0.15, 15.0)
        var failure: ChatFiling.Failure?
        func answer(_ request: String, schema: Data) async throws -> FilingReply {
            if let failure { throw failure }
            return FilingReply(text: #"{"files":[]}"#, model: name)
        }
    }

    /// Refuses for want of credit while its list of refusals lasts, then answers; counts what it was asked.
    final class Arriving: FilingModel, @unchecked Sendable {
        let name = "stand-in"
        let price: (input: Double, cached: Double, output: Double)? = nil
        // The lock guards both.
        private let lock = NSLock()
        private var refusals: Int
        private var count = 0
        init(refusals: Int) { self.refusals = refusals }
        var asked: Int { lock.lock(); defer { lock.unlock() }; return count }
        func refuse(_ more: Int) { lock.lock(); refusals = more; lock.unlock() }
        func answer(_ request: String, schema: Data) async throws -> FilingReply {
            let refused: Bool = {
                lock.lock(); defer { lock.unlock() }
                count += 1
                if refusals > 0 { refusals -= 1; return true }
                return false
            }()
            if refused { throw ChatFiling.Failure.noCredit("Key limit exceeded") }
            return FilingReply(text: #"{"files":[]}"#, model: name)
        }
    }

    /// Writes its answer in pieces, after refusing for want of credit as often as it is told to.
    final class Writing: FilingModel, @unchecked Sendable {
        let name = "stand-in"
        let price: (input: Double, cached: Double, output: Double)? = nil
        // The lock guards both.
        private let lock = NSLock()
        private var refusals: Int
        private var count = 0
        init(refusals: Int = 0) { self.refusals = refusals }
        var asked: Int { lock.withLock { count } }
        func answer(_ request: String, schema: Data) async throws -> FilingReply { FilingReply(text: "whole", model: name) }
        func answering(_ request: String, schema: Data) -> AsyncThrowingStream<FilingPiece, Error> {
            let refused = lock.withLock { () -> Bool in
                count += 1
                if refusals > 0 { refusals -= 1; return true }
                return false
            }
            return AsyncThrowingStream { continuation in
                if refused {
                    continuation.finish(throwing: ChatFiling.Failure.noCredit("Key limit exceeded"))
                    return
                }
                continuation.yield(.text("{\"files\":"))
                continuation.yield(.text("[]}"))
                continuation.yield(.reply(FilingReply(text: #"{"files":[]}"#, model: "stand-in")))
                continuation.finish()
            }
        }
    }

    /// On credit the answer is shown as it is written, as with a key of one's own: the pieces are passed on, not
    /// only the answer whole. A refusal for want of credit is waited out, or said, as for an answer asked whole.
    @Test func onCreditTheAnswerComesAsItIsWritten() async throws {
        func pieces(_ model: CreditFiling) async throws -> [FilingPiece] {
            var got: [FilingPiece] = []
            for try await piece in model.answering("ask", schema: Data()) { got.append(piece) }
            return got
        }
        let written = try await pieces(CreditFiling(Writing()))
        #expect(written == [.text("{\"files\":"), .text("[]}"), .reply(FilingReply(text: #"{"files":[]}"#, model: "stand-in"))])
        // Credit just bought: refused twice, then written.
        let arriving = Writing(refusals: 2)
        #expect(try await pieces(CreditFiling(arriving, waits: [0, 0, 0])).count == 3 && arriving.asked == 3)
        // None bought lately: said at the first refusal.
        let empty = Writing(refusals: 100)
        await #expect(throws: CreditFiling.Failure.usedUp) { _ = try await pieces(CreditFiling(empty)) }
        #expect(empty.asked == 1)
        // Never honoured: asked once more after each wait, then said.
        let never = Writing(refusals: 100)
        await #expect(throws: CreditFiling.Failure.usedUp) { _ = try await pieces(CreditFiling(never, waits: [0, 0, 0])) }
        #expect(never.asked == 4)
    }

    @Test func creditThatIsUsedUpIsSaidAtTheFirstRefusalWhereNoneWasBoughtLately() async throws {
        // No purchase lately: nothing to wait for. Asked once, told at once, at the start of a run and later.
        let empty = Arriving(refusals: 100)
        let spent = CreditFiling(empty)
        let started = Date()
        await #expect(throws: CreditFiling.Failure.usedUp) { try await spent.answer("first", schema: Data()) }
        await #expect(throws: CreditFiling.Failure.usedUp) { try await spent.answer("second", schema: Data()) }
        #expect(empty.asked == 2 && Date().timeIntervalSince(started) < 2)
        #expect("\(CreditFiling.Failure.usedUp)".hasPrefix("Your credit is used up"))
    }

    @Test func creditJustBoughtIsWaitedForOnceAtTheStartOfARun() async throws {
        // Refused twice, then honoured: the run's first request waits and is answered.
        let arriving = Arriving(refusals: 2)
        let run = CreditFiling(arriving, waits: [0, 0, 0])
        #expect(try await run.answer("first", schema: Data()).text == #"{"files":[]}"#)
        #expect(arriving.asked == 3)
        // Later in the same run a refusal means the credit is used up: told at once, nothing asked again.
        arriving.refuse(5)
        await #expect(throws: CreditFiling.Failure.usedUp) { try await run.answer("later", schema: Data()) }
        #expect(arriving.asked == 4)

        // Never honoured: asked once and once more after each wait, then told; the next request is not waited for.
        let empty = Arriving(refusals: 100)
        let spent = CreditFiling(empty, waits: [0, 0, 0])
        await #expect(throws: CreditFiling.Failure.usedUp) { try await spent.answer("first", schema: Data()) }
        #expect(empty.asked == 4)
        await #expect(throws: CreditFiling.Failure.usedUp) { try await spent.answer("second", schema: Data()) }
        #expect(empty.asked == 5)

        // A run that began with an answer never waits.
        let fine = Arriving(refusals: 0)
        let begun = CreditFiling(fine, waits: [0, 0, 0])
        _ = try await begun.answer("first", schema: Data())
        fine.refuse(1)
        await #expect(throws: CreditFiling.Failure.usedUp) { try await begun.answer("second", schema: Data()) }
        #expect(fine.asked == 2)

        // Stopping ends the waiting.
        let waiting = CreditFiling(Arriving(refusals: 100), waits: [30, 30, 30])
        let task = Task { try await waiting.answer("stop me", schema: Data()) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func onBoughtCreditOnlyTheWordsForNothingLeftChange() async throws {
        let bought = FilingService(server: FilingService.openRouter, key: "sk-made-up", model: "openai/gpt-6.2-sol",
                                   price: FilingPrice(input: 3.0, cached: 0.15, output: 15.0), onCredit: true).asker()
        #expect(bought is CreditFiling && bought.name == "openai/gpt-6.2-sol" && bought.price?.input == 3.0)

        let fine = CreditFiling(Fixed())
        #expect(try await fine.answer("x", schema: Data()).text == #"{"files":[]}"#)
        #expect(fine.name == "stand-in" && fine.price?.output == 15.0)
        // The server's own words speak of a limit in its prices; the user is told what to do instead.
        let spent = CreditFiling(Fixed(failure: .noCredit("Key limit exceeded. $3.34 of $3.33 used")), waits: [])
        await #expect(throws: CreditFiling.Failure.usedUp) { try await spent.answer("x", schema: Data()) }
        #expect(String(describing: CreditFiling.Failure.usedUp) == "Your credit is used up; add more with ⋯ beside Suggest Places")
        // Any other refusal is passed on as it is.
        let refused = CreditFiling(Fixed(failure: .refused(status: 401, detail: "No auth credentials found")))
        await #expect(throws: ChatFiling.Failure.refused(status: 401, detail: "No auth credentials found")) { try await refused.answer("x", schema: Data()) }
    }

    @Test func theMeasuredModelsHaveTheirListedPriceUnderEitherName() {
        // The price list itself is `OpenAIFiling.Choice`'s; here only that both names find it.
        let best = OpenAIFiling.Choice.best.price, cheaper = OpenAIFiling.Choice.cheaper.price
        #expect(FilingPrice.listed(for: "gpt-6.2-sol") == FilingPrice(input: best.input, cached: best.cached, output: best.output))
        #expect(FilingPrice.listed(for: "openai/gpt-6.2-sol") == FilingPrice.listed(for: "gpt-6.2-sol"))
        #expect(FilingPrice.listed(for: "openai/gpt-6-luna") == FilingPrice(input: cheaper.input, cached: cheaper.cached, output: cheaper.output))
        #expect(best.input > cheaper.input)
        #expect(FilingPrice.listed(for: "some-model") == nil)
        // Bought as credit at one and a half times the listed price.
        let paid = FilingCreditClient.Model(id: "openai/gpt-6.2-sol", name: "Most accurate", about: "", input: 2.0, cached: 0.10, output: 10.0).price(times: 1.5)
        #expect(paid.input == 3.0 && paid.output == 15.0 && abs(paid.cached - 0.15) < 1e-9)
    }
}
