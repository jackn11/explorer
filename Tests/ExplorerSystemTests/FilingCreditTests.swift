import Foundation
import Testing
@testable import ExplorerSystem

/// The credit service's client against a stand-in server: what it asks, how it names the account, how it reads
/// the answers and the refusals. Nothing here reaches a real service; every token, key and address is made up.
@Suite(.serialized) struct FilingCreditTests {
    final class Server: URLProtocol {
        nonisolated(unsafe) static var replies: [(Int, String)] = []
        nonisolated(unsafe) static var asked: [URLRequest] = []
        nonisolated(unsafe) static var bodies: [Data] = []

        static func expect(_ replies: [(Int, String)]) {
            Self.replies = replies
            asked = []
            bodies = []
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.asked.append(request)
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let read = stream.read(&buffer, maxLength: buffer.count)
                    if read <= 0 { break }
                    data.append(buffer, count: read)
                }
                stream.close()
            }
            Self.bodies.append(data)
            let (status, body) = Self.replies.isEmpty ? (500, "{}") : Self.replies.removeFirst()
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    static let offer = #""server":"https://router.example/api/v1","factor":1.5,"top_ups":[500,1000,2000],"models":["#
        + #"{"id":"openai/gpt-6.2-sol","name":"Most accurate","about":"about 30¢ per 100 files","input":2.0,"cached":0.1,"output":10.0},"#
        + #"{"id":"openai/gpt-6-luna","name":"Cheaper","about":"about 2¢ per 100 files","input":0.1,"cached":0.01,"output":0.5}]"#

    func client() -> FilingCreditClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Server.self]
        return FilingCreditClient(service: URL(string: "https://credit.example")!, session: URLSession(configuration: configuration))
    }

    @Test func whatIsOnOfferIsReadWithoutAnAccount() async throws {
        Server.expect([(200, "{" + Self.offer + "}")])
        let offer = try await client().offer()
        #expect(offer.server.absoluteString == "https://router.example/api/v1")
        #expect(offer.factor == 1.5 && offer.topUps == [500, 1000, 2000])
        #expect(offer.models.map(\.id) == ["openai/gpt-6.2-sol", "openai/gpt-6-luna"])
        #expect(offer.models[0].name == "Most accurate" && offer.models[0].about == "about 30¢ per 100 files")
        let request = try #require(Server.asked.first)
        // The second version of the address: the one that lists models with a `request` too.
        #expect(request.url?.absoluteString == "https://credit.example/v2/offer" && request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        // Kept in the app's settings and read back as it was.
        let kept = try JSONDecoder().decode(FilingCreditClient.Offer.self, from: JSONEncoder().encode(offer))
        #expect(kept == offer)
        #expect(offer.models.allSatisfy { $0.request == nil })
    }

    @Test func aModelOnOfferCanSayWhatElseARequestToItCarries() async throws {
        // The text of a JSON object, handed on letter for letter: its names are the model server's, not this app's.
        let more = #"{"provider":{"require_parameters":true,"data_collection":"deny"},"max_tokens":24000}"#
        let quoted = String(decoding: try JSONEncoder().encode(more), as: UTF8.self)
        Server.expect([(200, #"{"server":"https://router.example/api/v1","factor":1.5,"top_ups":[500],"models":["#
                       + #"{"id":"maker/small-model","name":"Cheaper","about":"","input":0.3,"cached":0.04,"output":1.0,"request":"# + quoted + "}]}")])
        let offer = try await client().offer()
        #expect(offer.models.map(\.id) == ["maker/small-model"] && offer.models[0].request == more)
        let kept = try JSONDecoder().decode(FilingCreditClient.Offer.self, from: JSONEncoder().encode(offer))
        #expect(kept == offer && kept.models[0].request == more)
        // An offer kept by an app from before models said this is still read.
        let old = #"{"server":"https://router.example/api/v1","factor":1.5,"topUps":[500],"models":[{"id":"m","name":"n","about":"","input":1,"cached":1,"output":1}]}"#
        #expect(try JSONDecoder().decode(FilingCreditClient.Offer.self, from: Data(old.utf8)).models[0].request == nil)
    }

    @Test func aFirstCheckoutBringsAnAccountAndALaterOneNamesIt() async throws {
        Server.expect([(200, #"{"url":"https://pay.example/c/cs_1","account":"xc_made_up_token"}"#), (200, #"{"url":"https://pay.example/c/cs_2"}"#)])
        let first = try await client().checkout(cents: 500, account: nil)
        #expect(first.page.absoluteString == "https://pay.example/c/cs_1" && first.account == "xc_made_up_token")
        #expect(Server.asked[0].url?.absoluteString == "https://credit.example/v1/checkout" && Server.asked[0].httpMethod == "POST")
        #expect(Server.asked[0].value(forHTTPHeaderField: "Authorization") == nil)
        #expect((try JSONSerialization.jsonObject(with: Server.bodies[0]) as? [String: Int]) == ["amount_cents": 500])

        let second = try await client().checkout(cents: 2000, account: "xc_made_up_token")
        #expect(second.page.absoluteString == "https://pay.example/c/cs_2" && second.account == nil)
        #expect(Server.asked[1].value(forHTTPHeaderField: "Authorization") == "Bearer xc_made_up_token")
        #expect((try JSONSerialization.jsonObject(with: Server.bodies[1]) as? [String: Int]) == ["amount_cents": 2000])
    }

    @Test func aPageThatIsNotSecureIsNeverHandedOnToTheBrowser() async throws {
        for page in ["http://pay.example/c/cs_1", "file:///Applications", "javascript:alert(1)"] {
            Server.expect([(200, #"{"url":""# + page + #"","account":"xc_made_up_token"}"#)])
            await #expect(throws: FilingCreditClient.Failure.unreadable) { try await client().checkout(cents: 500, account: nil) }
        }
    }

    @Test func theAccountIsItsCreditAndTheKeyToAskWith() async throws {
        Server.expect([(200, #"{"credit":{"left_cents":412,"bought_cents":500},"pending":false,"disabled":false,"key":"sk-made-up-key","# + Self.offer + "}"),
                       (200, #"{"credit":{"left_cents":0,"bought_cents":0},"pending":true,"disabled":false,"key":null,"# + Self.offer + "}")])
        let account = try await client().account("xc_made_up_token")
        #expect(account.leftCents == 412 && account.boughtCents == 500 && !account.pending && !account.disabled)
        #expect(account.key == "sk-made-up-key" && account.offer.topUps == [500, 1000, 2000])
        #expect(Server.asked[0].url?.absoluteString == "https://credit.example/v2/account")
        #expect(Server.asked[0].value(forHTTPHeaderField: "Authorization") == "Bearer xc_made_up_token")
        // Before the first payment is through there is no key yet.
        let waiting = try await client().account("xc_made_up_token")
        #expect(waiting.key == nil && waiting.pending && waiting.leftCents == 0)
    }

    @Test func aRefusalSaysWhatTheServiceSaidAndAnAnswerThatMakesNoSenseIsAnError() async throws {
        Server.expect([(429, #"{"error":{"code":"too_many","message":"Too many requests. Try again later."}}"#)])
        let refused = FilingCreditClient.Failure.refused(status: 429, code: "too_many", message: "Too many requests. Try again later.")
        await #expect(throws: refused) { try await client().checkout(cents: 500, account: nil) }
        #expect(refused.description == "Too many requests. Try again later.")
        Server.expect([(502, "<html>Bad Gateway</html>")])
        await #expect(throws: FilingCreditClient.Failure.refused(status: 502, code: "", message: "The credit service answered 502")) {
            try await client().offer()
        }
        Server.expect([(200, #"{"credit":"plenty"}"#)])
        await #expect(throws: FilingCreditClient.Failure.unreadable) { try await client().account("xc_made_up_token") }
    }
}
