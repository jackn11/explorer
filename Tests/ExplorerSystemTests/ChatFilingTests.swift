@testable import ExplorerCore
import Foundation
import Testing
@testable import ExplorerSystem

/// The Chat Completions client against a stand-in server: what it sends, how it reads answers of every kind a
/// server gives, and how it finds a way of asking a server takes. Nothing here reaches a real server; every
/// key and address is made up.
@Suite(.serialized) struct ChatFilingTests {
    /// Answers each request with the next of a list of replies, and keeps the requests.
    final class Server: URLProtocol {
        nonisolated(unsafe) static var replies: [(Int, String)] = []
        nonisolated(unsafe) static var asked: [URLRequest] = []
        nonisolated(unsafe) static var bodies: [[String: Any]] = []

        static func expect(_ replies: [(Int, String)]) {
            Self.replies = replies
            asked = []
            bodies = []
            ShapeMemory.shared.forget()
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.asked.append(request)
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 65_536)
                while stream.hasBytesAvailable {
                    let read = stream.read(&buffer, maxLength: buffer.count)
                    if read <= 0 { break }
                    data.append(buffer, count: read)
                }
                stream.close()
            }
            Self.bodies.append(((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:])
            let (status, body) = Self.replies.isEmpty ? (500, "{}") : Self.replies.removeFirst()
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    static let files = #"{"files":[{"file":"Downloads/a.pdf","action":"leave","to":"","reason":"unclear"}]}"#

    /// A reply as a Chat Completions server gives it, with `content` as the model's text.
    static func reply(_ content: String, finish: String = "stop") -> String {
        let whole: [String: Any] = [
            "id": "gen-1", "model": "openai/gpt-6.2-sol", "provider": "OpenAI",
            "choices": [["index": 0, "finish_reason": finish, "message": ["role": "assistant", "content": content]]],
            "usage": ["prompt_tokens": 1200, "completion_tokens": 90, "prompt_tokens_details": ["cached_tokens": 200], "cost": 0.0033],
        ]
        return String(decoding: try! JSONSerialization.data(withJSONObject: whole), as: UTF8.self)
    }

    func model(_ name: String = "openai/gpt-6.2-sol", server: String = "https://router.example/api/v1") -> ChatFiling {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Server.self]
        return ChatFiling(model: name, key: "sk-made-up", server: URL(string: server)!, price: (3.0, 0.15, 15.0),
                          session: URLSession(configuration: configuration), waits: [0, 0, 0])
    }

    @Test func itSendsOneMessageWithAStrictSchemaAndReadsTheAnswer() async throws {
        Server.expect([(200, Self.reply(Self.files))])
        let asker = model()
        let reply = try await asker.answer("the request", schema: FilingPrompt.schema)
        #expect(reply.text == Self.files)
        #expect(reply.model == "openai/gpt-6.2-sol")
        #expect(reply.inputTokens == 1200 && reply.cachedTokens == 200 && reply.outputTokens == 90)
        #expect(asker.name == "openai/gpt-6.2-sol" && asker.price?.output == 15.0)

        let request = try #require(Server.asked.first)
        #expect(request.url?.absoluteString == "https://router.example/api/v1/chat/completions")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-made-up")
        let body = Server.bodies[0]
        #expect(body["model"] as? String == "openai/gpt-6.2-sol")
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages == [["role": "user", "content": "the request"]])
        // Nothing about reasoning effort: the model's own default, as it was measured.
        #expect(body["reasoning"] == nil && body["reasoning_effort"] == nil)
        // One of OpenAI's models behind a router: nothing is to be written to its prompt cache.
        #expect(body["prompt_cache_options"] as? [String: String] == ["mode": "explicit"])
        let format = try #require(body["response_format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        let named = try #require(format["json_schema"] as? [String: Any])
        #expect(named["name"] as? String == "filing" && named["strict"] as? Bool == true)
        let items = (((named["schema"] as? [String: Any])?["properties"] as? [String: Any])?["files"] as? [String: Any])?["items"] as? [String: Any]
        #expect(items?["required"] as? [String] == ["file", "action", "to", "reason"])
        // The assistant reads the text as it is.
        #expect(FilingAssistant.AnswerReader.answers(in: reply.text).count == 1)
    }

    @Test func whatElseARequestCarriesIsAddedAndNeverReplacesTheModelTheTextOrTheShape() throws {
        func fields(_ extra: String?, shape: ChatFiling.Shape = .schema) throws -> [String: Any] {
            let asker = ChatFiling(model: "maker/small-model", key: "sk-made-up", server: URL(string: "https://router.example/api/v1")!, extra: extra)
            return try #require(try JSONSerialization.jsonObject(with: asker.body("the request", schema: FilingPrompt.schema, shape: shape)) as? [String: Any])
        }
        // Which hosts may run the model and how long its answer may be, as the router reads them.
        let body = try fields(#"{"provider":{"require_parameters":true,"data_collection":"deny"},"max_tokens":24000}"#)
        let provider = try #require(body["provider"] as? [String: Any])
        #expect(provider["require_parameters"] as? Bool == true && provider["data_collection"] as? String == "deny")
        #expect(body["max_tokens"] as? Int == 24000)
        #expect(body["model"] as? String == "maker/small-model")
        #expect((body["response_format"] as? [String: Any])?["type"] as? String == "json_schema")

        // The model, the text, the answer's shape, a stream: not for the extra to set, whatever shape is asked for.
        let greedy = #"{"model":"another/model","messages":[],"response_format":{"type":"text"},"stream":true,"prompt_cache_options":{"mode":"implicit"},"max_tokens":9}"#
        for shape in [ChatFiling.Shape.schema, .object, .words] {
            let kept = try fields(greedy, shape: shape)
            #expect(kept["model"] as? String == "maker/small-model" && kept["stream"] == nil && kept["prompt_cache_options"] == nil)
            #expect((kept["messages"] as? [[String: String]])?.first?["role"] == "user")
            #expect(kept["max_tokens"] as? Int == 9)
            switch shape {
            case .schema: #expect((kept["response_format"] as? [String: Any])?["type"] as? String == "json_schema")
            case .object: #expect((kept["response_format"] as? [String: String]) == ["type": "json_object"])
            case .words: #expect(kept["response_format"] == nil)
            }
        }

        // Nothing, an empty object, text that is no JSON object: the request as it always was.
        let plain = try fields(nil)
        for extra in ["{}", "", "not json", "[1, 2]", #""words""#] {
            #expect(try fields(extra).keys.sorted() == plain.keys.sorted())
        }
        #expect(plain.keys.sorted() == ["messages", "model", "response_format"])
    }

    @Test func aServerWithoutSchemasIsAskedAnotherWayAndThatWayIsRemembered() async throws {
        // No json_schema here; "a JSON object" is taken.
        Server.expect([(400, #"{"error":{"message":"response_format.type must be 'json_object' or 'text'"}}"#), (200, Self.reply(Self.files)),
                       (200, Self.reply(Self.files))])
        let asker = model("local-model", server: "http://localhost:1234/v1")
        let reply = try await asker.answer("the request", schema: FilingPrompt.schema)
        #expect(reply.text == Self.files)
        #expect(Server.asked.count == 2)
        #expect((Server.bodies[1]["response_format"] as? [String: String]) == ["type": "json_object"])
        // A model that is not OpenAI's is sent nothing about OpenAI's prompt cache.
        #expect(Server.bodies[0]["prompt_cache_options"] == nil && Server.bodies[1]["prompt_cache_options"] == nil)
        let said = try #require((Server.bodies[1]["messages"] as? [[String: String]])?.first?["content"])
        #expect(said.hasPrefix("the request\n\nAnswer with one JSON object and nothing else"))
        #expect(said.contains(#"{"files": [{"file""#))
        // The next request starts with the way that worked.
        _ = try await asker.answer("again", schema: FilingPrompt.schema)
        #expect(Server.asked.count == 3)
        #expect((Server.bodies[2]["response_format"] as? [String: String]) == ["type": "json_object"])

        // A server that knows no response_format at all is asked in words alone.
        Server.expect([(400, #"{"error":{"message":"json_schema is not supported"}}"#), (422, #"{"error":{"message":"unknown field response_format"}}"#),
                       (200, Self.reply("Here you go:\n```json\n" + Self.files + "\n```"))])
        let plain = try await asker.answer("the request", schema: FilingPrompt.schema)
        #expect(plain.text == Self.files)
        #expect(Server.asked.count == 3 && Server.bodies[2]["response_format"] == nil)
    }

    @Test func aRefusalThatIsNotAboutTheShapeIsNotAskedAgainAnotherWay() async throws {
        Server.expect([(400, #"{"error":{"message":"This model's maximum context length is 8192 tokens"}}"#)])
        await #expect(throws: ChatFiling.Failure.refused(status: 400, detail: "This model's maximum context length is 8192 tokens")) {
            try await model().answer("too long", schema: FilingPrompt.schema)
        }
        #expect(Server.asked.count == 1)

        Server.expect([(401, #"{"error":{"message":"No auth credentials found","code":401}}"#)])
        await #expect(throws: ChatFiling.Failure.refused(status: 401, detail: "No auth credentials found")) {
            try await model().answer("no key", schema: FilingPrompt.schema)
        }
        #expect(Server.asked.count == 1)
        #expect(ChatFiling.Failure.refused(status: 401, detail: "No auth credentials found").description == "The server answered 401: No auth credentials found")

        // A page that is no JSON at all (a wrong address) is quoted as it came.
        Server.expect([(404, "<html>Not Found</html>")])
        await #expect(throws: ChatFiling.Failure.refused(status: 404, detail: "<html>Not Found</html>")) {
            try await model().answer("wrong address", schema: FilingPrompt.schema)
        }
    }

    @Test func aBusyServerIsAskedAgainAlsoWhenItSaysSoInsideA200() async throws {
        Server.expect([(429, "slow down"), (200, #"{"error":{"code":502,"message":"Provider returned error"}}"#), (503, "busy"), (200, Self.reply(Self.files))])
        _ = try await model().answer("again", schema: FilingPrompt.schema)
        #expect(Server.asked.count == 4)

        // After three more tries it is an error.
        Server.expect([(503, "busy"), (503, "busy"), (503, "busy"), (503, "still busy")])
        await #expect(throws: ChatFiling.Failure.refused(status: 503, detail: "still busy")) {
            try await model().answer("busy", schema: FilingPrompt.schema)
        }
        #expect(Server.asked.count == 4)
    }

    @Test func noCreditLeftIsToldApartAndNeverAskedAgain() async throws {
        let spent = [
            // The account behind the key is out of credit.
            (402, #"{"error":{"code":402,"message":"Insufficient credits"}}"#),
            // The key's own limit is spent.
            (403, #"{"error":{"code":403,"message":"Key limit exceeded. $3.34 of $3.33 used","metadata":{"limit_source":"openrouter_key_limit"}}}"#),
            // OpenAI's own way of saying it.
            (429, #"{"error":{"message":"You exceeded your current quota","type":"insufficient_quota","code":"insufficient_quota"}}"#),
        ]
        for (status, body) in spent {
            Server.expect([(status, body)])
            do {
                _ = try await model().answer("no money", schema: FilingPrompt.schema)
                Issue.record("status \(status) was not an error")
            } catch let failure as ChatFiling.Failure {
                guard case .noCredit(let detail) = failure else {
                    Issue.record("status \(status) was read as \(failure)")
                    continue
                }
                #expect(!detail.isEmpty && failure.description.hasPrefix("No credit left: "))
            }
            #expect(Server.asked.count == 1)
        }
        // A 403 for another reason is a plain refusal.
        Server.expect([(403, #"{"error":{"code":403,"message":"Blocked by a guardrail","metadata":{"limit_source":""}}}"#)])
        await #expect(throws: ChatFiling.Failure.refused(status: 403, detail: "Blocked by a guardrail")) {
            try await model().answer("blocked", schema: FilingPrompt.schema)
        }
    }

    @Test func anAnswerThatCannotBeReadIsAnErrorNotAnEmptyAnswer() throws {
        func read(_ reply: String) throws -> FilingReply { try ChatFiling.reply(from: Data(reply.utf8)) }
        // An answer that came and cannot be used was paid for all the same: its error carries what the server
        // said it used, so that the run's cost counts it. (Such a request cost nothing in the record.)
        let used = FilingUsed(inputTokens: 1200, cachedTokens: 200, outputTokens: 90)
        // Cut off by the model's limit on the length of an answer.
        #expect(throws: ChatFiling.Failure.unusable("it was cut off: this model's answers are too short for the list of files", used: used)) {
            try read(Self.reply(#"{"files":[{"file":"Downloads/a.pdf","act"#, finish: "length"))
        }
        // Words and no object; an object without the list; nothing at all; a refusal; no choices; no JSON.
        #expect(throws: ChatFiling.Failure.unusable("no list of files in it", used: used)) { try read(Self.reply("I could not decide.")) }
        #expect(throws: ChatFiling.Failure.unusable("no list of files in it", used: used)) { try read(Self.reply(#"{"answer":"none"}"#)) }
        #expect(throws: ChatFiling.Failure.unusable("no text", used: used)) { try read(Self.reply("")) }
        #expect(throws: ChatFiling.Failure.unusable("the model declined: I can't help with that", used: nil)) {
            try read(#"{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":null,"refusal":"I can't help with that"}}]}"#)
        }
        #expect(ChatFiling.Failure.unusable("no text", used: used).description == "The answer could not be read: no text")
        #expect(ChatFiling.Failure.unusable("no text", used: used).used == used && ChatFiling.Failure.unreadable("not JSON").used == nil)
        #expect(throws: ChatFiling.Failure.unreadable("no message in it")) { try read(#"{"choices":[]}"#) }
        #expect(throws: ChatFiling.Failure.unreadable("not JSON")) { try read("<html>") }
    }

    @Test func anAnswerWrappedOrIncompleteIsMadeIntoWhatTheAssistantReads() throws {
        // Content as a list of parts, as some servers give it.
        let parts = #"{"choices":[{"finish_reason":"stop","message":{"content":[{"type":"text","text":"{\"files\":"},{"type":"text","text":"[]}"}]}}]}"#
        #expect(try ChatFiling.reply(from: Data(parts.utf8)).text == #"{"files":[]}"#)

        // Exactly the object: kept byte for byte, whatever its spacing.
        let spaced = "{ \"files\": [ {\"file\": \"Downloads/a b.pdf\", \"action\": \"move\", \"to\": \"Documents/Bills\", \"reason\": \"A bill\"} ] }"
        #expect(ChatFiling.filingObject(in: "\n" + spaced + "\n") == spaced)
        // In a code fence, with words before and after.
        #expect(ChatFiling.filingObject(in: "Sure.\n```json\n" + spaced + "\n```\nAnything else?") == spaced)

        // Without a schema a model may leave fields out: they are empty then, and an item that names no file or
        // no action is dropped. The assistant reads every item that is left.
        let loose = #"{"files":[{"file":"Downloads/a.pdf","action":"leave"},{"file":"Downloads/b.pdf","action":"move","to":"Documents/Bills"},{"action":"trash"},"#
            + #"{"file":"Downloads/c.pdf","action":"move","to":"Documents/Tax","reason":"A tax form","sure":true}]}"#
        let made = try #require(ChatFiling.filingObject(in: loose))
        let read = FilingAssistant.AnswerReader.answers(in: made)
        #expect(read.map(\.file) == ["Downloads/a.pdf", "Downloads/b.pdf", "Downloads/c.pdf"])
        #expect(read.map(\.to) == ["", "Documents/Bills", "Documents/Tax"] && read.map(\.reason) == ["", "", "A tax form"])
        #expect(ChatFiling.filingObject(in: "no braces here") == nil)
        #expect(ChatFiling.filingObject(in: "} backwards {") == nil)
    }

    /// An answer sent as it is written, as a router sends it: a note that it is at work, the text in `pieces`,
    /// and what was used at the end.
    static func chunks(_ pieces: [String], finish: String = "stop") -> String {
        func data(_ fields: [String: Any]) -> String { "data: " + String(decoding: try! JSONSerialization.data(withJSONObject: fields), as: UTF8.self) }
        var lines = [": ROUTER PROCESSING", ""]
        for piece in pieces {
            lines += [data(["model": "openai/gpt-6.2-sol", "choices": [["index": 0, "delta": ["role": "assistant", "content": piece]]]]), ""]
        }
        let last: [[String: Any]] = [["index": 0, "delta": ["role": "assistant", "content": ""], "finish_reason": finish]]
        lines += [data(["model": "openai/gpt-6.2-sol", "choices": last]), ""]
        lines += [data(["model": "openai/gpt-6.2-sol", "choices": last,
                        "usage": ["prompt_tokens": 1200, "completion_tokens": 90, "prompt_tokens_details": ["cached_tokens": 200], "cost": 0.0033]]), ""]
        return (lines + ["data: [DONE]", ""]).joined(separator: "\n")
    }

    @Test func anAnswerIsReadAsItIsWritten() async throws {
        let pieces = [String(Self.files.prefix(25)), String(Self.files.dropFirst(25))]
        let whole = FilingPiece.reply(FilingReply(text: Self.files, model: "openai/gpt-6.2-sol", inputTokens: 1200, cachedTokens: 200, outputTokens: 90))
        func written(by asker: ChatFiling) async throws -> [FilingPiece] {
            var got: [FilingPiece] = []
            for try await piece in asker.answering("the request", schema: FilingPrompt.schema) { got.append(piece) }
            return got
        }
        Server.expect([(200, Self.chunks(pieces))])
        #expect(try await written(by: model()) == [.text(pieces[0]), .text(pieces[1]), whole])
        #expect(Server.bodies[0]["stream"] as? Bool == true && Server.bodies[0]["stream_options"] as? [String: Bool] == ["include_usage": true])
        #expect((Server.bodies[0]["response_format"] as? [String: Any])?["type"] as? String == "json_schema")
        #expect(((Server.bodies[0]["messages"] as? [[String: Any]])?.first)?["content"] as? String == "the request")

        // A server that will not answer that way is asked in the plain way.
        Server.expect([(400, "{\"error\":{\"message\":\"stream_options is not supported\"}}"), (200, Self.reply(Self.files))])
        #expect(try await written(by: model()) == [whole])
        #expect(Server.asked.count == 2 && Server.bodies[1]["stream"] == nil && Server.bodies[1]["stream_options"] == nil)
        // So is one found to take no schema: its answers may come wrapped in words.
        Server.expect([(200, Self.reply("Here you go: " + Self.files))])
        ShapeMemory.shared.remember(.words, for: URL(string: "https://router.example/api/v1/chat/completions")!)
        #expect(try await written(by: model()) == [whole])
        #expect(Server.asked.count == 1 && Server.bodies[0]["stream"] == nil && Server.bodies[0]["response_format"] == nil)

        // An error inside a 200 before anything came: a busy server is asked again.
        Server.expect([(200, "data: {\"error\":{\"code\":503,\"message\":\"busy\"}}\n\n"), (200, Self.chunks(pieces))])
        #expect(try await written(by: model()) == [.text(pieces[0]), .text(pieces[1]), whole])
        #expect(Server.asked.count == 2)
        // Cut off at the model's limit: what came of the answer was told, and the asking ends as failed.
        Server.expect([(200, Self.chunks([String(Self.files.prefix(40))], finish: "length"))])
        var got: [FilingPiece] = []
        var failed = false
        do {
            for try await piece in model().answering("the request", schema: FilingPrompt.schema) { got.append(piece) }
        } catch is ChatFiling.Failure {
            failed = true
        }
        #expect(failed && got == [.text(String(Self.files.prefix(40)))])
        // What else a request carries cannot switch it off or on.
        let fields = try JSONSerialization.jsonObject(with: ChatFiling(model: "m", key: "k", server: URL(string: "https://router.example/v1")!,
                                                                      extra: "{\"stream\":true,\"stream_options\":{\"x\":1},\"max_tokens\":9}")
            .body("x", schema: FilingPrompt.schema)) as? [String: Any]
        #expect(fields?["stream"] == nil && fields?["stream_options"] == nil && fields?["max_tokens"] as? Int == 9)
    }

    @Test func aRequestTooLargeForTheKeyIsNotSentAgain() async throws {
        let refusal = "{\"error\":{\"message\":\"Request too large for gpt-6.2-sol on tokens per min (TPM): Limit 30000, Requested 98112. "
            + "The input or output tokens must be reduced in order to run successfully.\",\"code\":429}}"
        Server.expect([(429, refusal), (200, Self.reply(Self.files))])
        await #expect(throws: ChatFiling.Failure.self) { try await model().answer("large", schema: FilingPrompt.schema) }
        #expect(Server.asked.count == 1)
        // As it is written too, and when a router says it inside a 200.
        Server.expect([(200, "data: " + refusal + "\n\n"), (200, Self.chunks([Self.files]))])
        var refused = false
        do { for try await _ in model().answering("large", schema: FilingPrompt.schema) {} } catch is ChatFiling.Failure { refused = true }
        #expect(refused && Server.asked.count == 1)
    }

    @Test func stoppingEndsTheAsking() async throws {
        Server.expect([(503, "busy"), (200, Self.reply(Self.files))])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Server.self]
        let slow = ChatFiling(model: "m", key: "sk-made-up", server: URL(string: "https://router.example/v1")!,
                              session: URLSession(configuration: configuration), waits: [30, 30, 30])
        let asking = Task { try await slow.answer("stop me", schema: FilingPrompt.schema) }
        try await Task.sleep(for: .milliseconds(300))
        asking.cancel()
        await #expect(throws: CancellationError.self) { try await asking.value }
        #expect(Server.asked.count == 1)
    }
}
