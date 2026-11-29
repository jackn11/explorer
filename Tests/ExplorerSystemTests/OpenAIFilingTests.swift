import ExplorerCore
import Foundation
import Testing
@testable import ExplorerSystem

/// The OpenAI client against a stand-in server: what it sends, how it reads the answer, and that a busy server
/// is asked again. Nothing here reaches OpenAI.
@Suite(.serialized) struct OpenAIFilingTests {
    /// Answers each request with the next of a list of replies, and keeps the requests.
    final class Server: URLProtocol {
        nonisolated(unsafe) static var replies: [(Int, String)] = []
        nonisolated(unsafe) static var asked: [URLRequest] = []
        nonisolated(unsafe) static var bodies: [Data] = []

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.asked.append(request)
            if let stream = request.httpBodyStream {
                stream.open()
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 65_536)
                while stream.hasBytesAvailable {
                    let read = stream.read(&buffer, maxLength: buffer.count)
                    if read <= 0 { break }
                    data.append(buffer, count: read)
                }
                stream.close()
                Self.bodies.append(data)
            } else {
                Self.bodies.append(request.httpBody ?? Data())
            }
            let (status, body) = Self.replies.isEmpty ? (500, "{}") : Self.replies.removeFirst()
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    static let answer = """
        {"id":"resp_1","status":"completed","model":"gpt-6.2-sol-2026-11-01","output":[{"type":"reasoning","summary":[]},
        {"type":"message","content":[{"type":"output_text","text":"{\\"files\\":[{\\"file\\":\\"Downloads/a.pdf\\",\\"action\\":\\"leave\\",\\"to\\":\\"\\",\\"reason\\":\\"unclear\\"}]}"}]}],
        "usage":{"input_tokens":1200,"input_tokens_details":{"cached_tokens":200},"output_tokens":90}}
        """

    func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Server.self]
        return URLSession(configuration: configuration)
    }

    @Test func itSendsTheWholeRequestWithAStrictSchemaAndReadsTheAnswer() async throws {
        Server.replies = [(200, Self.answer)]
        Server.asked = []
        Server.bodies = []
        let model = OpenAIFiling(choice: .best, key: "sk-test", session: session(), waits: [0, 0, 0])
        let reply = try await model.answer("the request", schema: FilingPrompt.schema)
        #expect(reply.text.contains("Downloads/a.pdf"))
        #expect(reply.model == "gpt-6.2-sol-2026-11-01")
        #expect(reply.inputTokens == 1200 && reply.cachedTokens == 200 && reply.outputTokens == 90)
        let request = try #require(Server.asked.first)
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        let body = try #require(try JSONSerialization.jsonObject(with: Server.bodies[0]) as? [String: Any])
        #expect(body["model"] as? String == "gpt-6.2-sol")
        #expect(body["input"] as? String == "the request")
        #expect(body["reasoning"] == nil)
        // Nothing is to be written to the prompt cache: these requests are never repeated word for word.
        #expect(body["prompt_cache_options"] as? [String: String] == ["mode": "explicit"])
        #expect(OpenAIFiling.Choice.best.price.input == 2.0 && OpenAIFiling.Choice.cheaper.price.input == 0.10)
        let format = (body["text"] as? [String: Any])?["format"] as? [String: Any]
        #expect(format?["type"] as? String == "json_schema" && format?["strict"] as? Bool == true && format?["name"] as? String == "filing")
        let items = (((format?["schema"] as? [String: Any])?["properties"] as? [String: Any])?["files"] as? [String: Any])?["items"] as? [String: Any]
        #expect(items?["required"] as? [String] == ["file", "action", "to", "reason"])
    }

    @Test func aBusyServerIsAskedAgainAndARefusalIsAnError() async throws {
        Server.replies = [(429, "slow down"), (503, "busy"), (200, Self.answer)]
        Server.asked = []
        Server.bodies = []
        let model = OpenAIFiling(choice: .cheaper, key: "sk-test", session: session(), waits: [0, 0, 0])
        _ = try await model.answer("again", schema: FilingPrompt.schema)
        #expect(Server.asked.count == 3)

        Server.replies = [(401, "{\"error\":{\"message\":\"Incorrect API key\"}}")]
        await #expect(throws: OpenAIFiling.Failure.self) { try await model.answer("refused", schema: FilingPrompt.schema) }
    }

    /// An answer sent as it is written: the Responses API's events, the text in `pieces`.
    static func events(_ pieces: [String]) -> String {
        func data(_ fields: [String: Any]) -> String { "data: " + String(decoding: try! JSONSerialization.data(withJSONObject: fields), as: UTF8.self) }
        var lines = ["event: response.created", data(["type": "response.created", "response": ["status": "in_progress"]]), ""]
        for piece in pieces { lines += ["event: response.output_text.delta", data(["type": "response.output_text.delta", "delta": piece]), ""] }
        let whole: [String: Any] = [
            "status": "completed", "model": "gpt-6.2-sol-2026-11-01",
            "output": [["type": "message", "content": [["type": "output_text", "text": pieces.joined()]]]],
            "usage": ["input_tokens": 1200, "input_tokens_details": ["cached_tokens": 0], "output_tokens": 90],
        ]
        lines += ["event: response.completed", data(["type": "response.completed", "response": whole]), ""]
        return lines.joined(separator: "\n")
    }

    /// A line of the answer may hold a line separator as it is (JSON allows U+2028 and U+2029 inside a string, a
    /// file name can hold one): it is one line still. Cut there, neither half could be read and the answer ended
    /// "before it was whole".
    @Test func aLineSeparatorInsideAnAnswerDoesNotCutItsLine() async throws {
        let text = "{\"files\":[{\"file\":\"Downloads/a\u{2028}b.pdf\",\"action\":\"leave\",\"to\":\"\",\"reason\":\"unclear\"}]}"
        // Written out with the separator as it is, not escaped.
        var events = Self.events([text])
        events = events.replacingOccurrences(of: "\\u2028", with: "\u{2028}")
        #expect(events.contains("\u{2028}"))
        Server.replies = [(200, events)]
        Server.asked = []
        Server.bodies = []
        let model = OpenAIFiling(choice: .best, key: "sk-test", session: session(), waits: [0, 0, 0])
        var got: [FilingPiece] = []
        for try await piece in model.answering("the request", schema: FilingPrompt.schema) { got.append(piece) }
        #expect(got.first == .text(text))
        if case .reply(let reply)? = got.last { #expect(reply.text == text) } else { Issue.record("no reply: \(got)") }
    }

    /// A last event whose answer is not an object is an error of the request. (Written out again as it was, it
    /// raised an exception that nothing catches, and Explorer ended.)
    @Test func aLastEventThatHoldsNoAnswerIsAnError() async throws {
        Server.replies = [(200, "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":null}\n\n")]
        Server.asked = []
        Server.bodies = []
        let model = OpenAIFiling(choice: .best, key: "sk-test", session: session(), waits: [0, 0, 0])
        var failed = false
        do { for try await _ in model.answering("the request", schema: FilingPrompt.schema) {} } catch is OpenAIFiling.Failure { failed = true }
        #expect(failed)
    }

    @Test func anAnswerIsReadAsItIsWritten() async throws {
        let text = #"{"files":[{"file":"Downloads/a.pdf","action":"leave","to":"","reason":"unclear"}]}"#
        let pieces = [String(text.prefix(30)), String(text.dropFirst(30))]
        Server.replies = [(503, "busy"), (200, Self.events(pieces))]
        Server.asked = []
        Server.bodies = []
        let model = OpenAIFiling(choice: .best, key: "sk-test", session: session(), waits: [0, 0, 0])
        var got: [FilingPiece] = []
        for try await piece in model.answering("the request", schema: FilingPrompt.schema) { got.append(piece) }
        #expect(got == [.text(pieces[0]), .text(pieces[1]),
                        .reply(FilingReply(text: text, model: "gpt-6.2-sol-2026-11-01", inputTokens: 1200, cachedTokens: 0, outputTokens: 90))])
        // The busy server was asked again. The request is the plain one with `stream` set.
        #expect(Server.asked.count == 2)
        let body = try #require(try JSONSerialization.jsonObject(with: Server.bodies[1]) as? [String: Any])
        #expect(body["stream"] as? Bool == true && body["input"] as? String == "the request")
        #expect(body["prompt_cache_options"] as? [String: String] == ["mode": "explicit"])
        #expect(((body["text"] as? [String: Any])?["format"] as? [String: Any])?["strict"] as? Bool == true)
        // The plain request says nothing of it.
        #expect(try (JSONSerialization.jsonObject(with: model.body("x", schema: FilingPrompt.schema)) as? [String: Any])?["stream"] == nil)

        // A refusal is an error, and so is an answer that ends before it is whole (what came of it was told).
        Server.replies = [(401, "{\"error\":{\"message\":\"Incorrect API key\"}}")]
        var refused = false
        do { for try await _ in model.answering("refused", schema: FilingPrompt.schema) {} } catch is OpenAIFiling.Failure { refused = true }
        #expect(refused)
        Server.replies = [(200, "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"{\"}\n\n")]
        got = []
        var cut = false
        do { for try await piece in model.answering("cut", schema: FilingPrompt.schema) { got.append(piece) } } catch is OpenAIFiling.Failure { cut = true }
        #expect(cut && got == [.text("{")])
    }

    @Test func aRequestTooLargeForTheKeyIsNotSentAgain() async throws {
        // A 429 as any busy server gives, but no waiting cures this one: sent once, plainly and as it is written.
        let refusal = "{\"error\":{\"message\":\"Request too large for gpt-6.2-sol in organization org-made-up on tokens per min (TPM): Limit 30000, "
            + "Requested 98112. The input or output tokens must be reduced in order to run successfully.\",\"code\":\"rate_limit_exceeded\"}}"
        let model = OpenAIFiling(choice: .best, key: "sk-test", session: session(), waits: [0, 0, 0])
        Server.replies = [(429, refusal), (200, Self.answer)]
        Server.asked = []
        Server.bodies = []
        await #expect(throws: OpenAIFiling.Failure.self) { try await model.answer("large", schema: FilingPrompt.schema) }
        #expect(Server.asked.count == 1)
        Server.replies = [(429, refusal), (200, Self.events(["{}"]))]
        Server.asked = []
        var refused = false
        do { for try await _ in model.answering("large", schema: FilingPrompt.schema) {} } catch is OpenAIFiling.Failure { refused = true }
        #expect(refused && Server.asked.count == 1)
        #expect(OpenAIFiling.isTooLarge("This model's maximum context length is 400000 tokens") && !OpenAIFiling.isTooLarge("Rate limit reached for requests"))
    }

    @Test func anAnswerWithoutTextIsAnError() {
        #expect(throws: OpenAIFiling.Failure.self) {
            try OpenAIFiling.reply(from: Data("{\"status\":\"incomplete\",\"output\":[]}".utf8))
        }
    }

    @Test func whereAFileWasDownloadedFromIsTheSiteOfThePage() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("where-from-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Statement.pdf")
        try Data("x".utf8).write(to: file)
        #expect(FilingReading.whereFrom(file) == nil)
        let list = try PropertyListSerialization.data(fromPropertyList: ["https://cdn.example-files.net/s/123.pdf", "https://www.quillbrook-bank.example/statements"],
                                                      format: .binary, options: 0)
        let set = list.withUnsafeBytes { setxattr(file.path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, list.count, 0, 0) }
        #expect(set == 0)
        #expect(FilingReading.whereFrom(file) == "quillbrook-bank.example")
    }
}
