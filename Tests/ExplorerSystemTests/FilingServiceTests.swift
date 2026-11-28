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

    @Test func onBoughtCreditOnlyTheWordsForNothingLeftChange() async throws {
        let bought = FilingService(server: FilingService.openRouter, key: "sk-made-up", model: "openai/gpt-6.2-sol",
                                   price: FilingPrice(input: 3.0, cached: 0.15, output: 15.0), onCredit: true).asker()
        #expect(bought is CreditFiling && bought.name == "openai/gpt-6.2-sol" && bought.price?.input == 3.0)

        let fine = CreditFiling(Fixed())
        #expect(try await fine.answer("x", schema: Data()).text == #"{"files":[]}"#)
        #expect(fine.name == "stand-in" && fine.price?.output == 15.0)
        // The server's own words speak of a limit in its prices; the user is told what to do instead.
        let spent = CreditFiling(Fixed(failure: .noCredit("Key limit exceeded. $3.34 of $3.33 used")))
        await #expect(throws: CreditFiling.Failure.usedUp) { try await spent.answer("x", schema: Data()) }
        #expect(String(describing: CreditFiling.Failure.usedUp) == "Your credit is used up; add more with Suggest Places…")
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
