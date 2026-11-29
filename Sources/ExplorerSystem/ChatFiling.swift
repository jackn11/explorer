import ExplorerCore
import Foundation

/// Asks a model through any server that speaks OpenAI's Chat Completions: a router of many models, a model
/// running on this Mac, any service that calls itself "OpenAI-compatible". The whole request goes as one message
/// and the answer is asked for as JSON of the filing schema, at the model's default reasoning effort.
///
/// Servers differ in how the shape of an answer can be asked for, so there are three ways (`Shape`), tried in
/// order until the server takes one; which one a server took is remembered for the next request. Whichever
/// way, the answer is read the same: the JSON object in it (a code fence or words around it are dropped) must
/// hold the list of files, or the request counts as failed. A request never comes back as "no suggestions"
/// because the text could not be read.
///
/// Busy or failing servers are tried again, three times, after 5, 10 and 15 seconds.
///
/// The answer can also be had as it is written (`answering`), where the server holds it to the schema: the same
/// request with `stream` set, answered in server-sent events. A server that will not answer that way is asked
/// in the plain way.
public struct ChatFiling: FilingModel {
    public enum Failure: Error, CustomStringConvertible, Equatable, FilingFailureForGood, FilingFailurePaid {
        case refused(status: Int, detail: String)
        case unreadable(String)
        /// The key, or the account behind it, has nothing left to spend.
        case noCredit(String)
        /// The server answered, and its answer could not be used (cut off at the model's limit, declined, no
        /// list of files in it): paid for all the same, with what the server said it used.
        case unusable(String, used: FilingUsed?)

        /// Nothing left to spend, or the key refused: asking for less does not help.
        public var isForGood: Bool {
            switch self {
            case .noCredit: true
            case .refused(let status, _): status == 401 || status == 403
            case .unreadable, .unusable: false
            }
        }

        public var used: FilingUsed? {
            if case .unusable(_, let used) = self { return used }
            return nil
        }

        public var description: String {
            switch self {
            case .refused(let status, let detail): "The server answered \(status): \(detail)"
            case .unreadable(let detail), .unusable(let detail, _): "The answer could not be read: \(detail)"
            case .noCredit(let detail): "No credit left: \(detail)"
            }
        }
    }

    /// How the shape of the answer is asked for.
    public enum Shape: CaseIterable, Sendable {
        /// A strict JSON schema (`response_format` of type `json_schema`): the answer cannot have another shape.
        case schema
        /// "A JSON object" (`response_format` of type `json_object`), with the shape said in words.
        case object
        /// Words alone, for a server that knows no `response_format`.
        case words
    }

    public let name: String
    public let price: (input: Double, cached: Double, output: Double)?
    let key: String
    let endpoint: URL
    /// What else each request carries, as the text of a JSON object; nil for nothing more.
    let extra: String?
    let session: URLSession
    let waits: [Double]

    /// `server` is the address the API starts at ("https://openrouter.ai/api/v1"); `model` the model's name there.
    /// `extra` is what else a request carries, as the text of a JSON object: say, which of a router's hosts may
    /// run the model.
    public init(model: String, key: String, server: URL, price: (input: Double, cached: Double, output: Double)? = nil,
                extra: String? = nil, session: URLSession = .shared, waits: [Double] = [5, 10, 15]) {
        name = model
        self.price = price
        self.key = key
        self.extra = extra
        endpoint = server.appendingPathComponent("chat/completions")
        self.session = session
        self.waits = waits
    }

    /// The fields of a request that `extra` cannot set.
    static let fixedFields: Set<String> = ["model", "messages", "response_format", PromptCache.key, "stream", "stream_options"]

    /// Said after the request where no schema can be sent.
    static let shapeInWords = "\n\nAnswer with one JSON object and nothing else, of this shape: "
        + #"{"files": [{"file": "…", "action": "move", "to": "…", "reason": "…"}]}"#

    /// The body of a request: the model, the text as one message, and the shape its answer must have.
    /// `asItComes`: the answer is sent as it is written, with what it used at the end.
    public func body(_ request: String, schema: Data, shape: Shape = .schema, asItComes: Bool = false) throws -> Data {
        var body: [String: Any] = ["model": name]
        if asItComes {
            body["stream"] = true
            body["stream_options"] = ["include_usage": true]
        }
        // One of OpenAI's models behind a router (named "openai/…" there): nothing is to be written to its prompt
        // cache (`PromptCache`). No other server is sent a setting it may not know.
        if name.lowercased().hasPrefix("openai/") { body[PromptCache.key] = PromptCache.none }
        var text = request
        switch shape {
        case .schema:
            body["response_format"] = ["type": "json_schema",
                                       "json_schema": ["name": "filing", "strict": true, "schema": try JSONSerialization.jsonObject(with: schema)]]
        case .object:
            body["response_format"] = ["type": "json_object"]
            text += Self.shapeInWords
        case .words:
            text += Self.shapeInWords
        }
        body["messages"] = [["role": "user", "content": text]]
        // What whoever named the model says a request to it carries. It adds to the request; the model, the text
        // and the answer's shape are never its to set.
        if let extra, let more = (try? JSONSerialization.jsonObject(with: Data(extra.utf8))) as? [String: Any] {
            for (field, value) in more where !Self.fixedFields.contains(field) { body[field] = value }
        }
        return try JSONSerialization.data(withJSONObject: body)
    }

    public func answer(_ request: String, schema: Data) async throws -> FilingReply {
        let known = ShapeMemory.shared.shape(for: endpoint)
        let shapes = Shape.allCases.drop { $0 != known }
        var last: Failure?
        for shape in shapes {
            do {
                let reply = try await ask(request, schema: schema, shape: shape)
                ShapeMemory.shared.remember(shape, for: endpoint)
                return reply
            } catch let failure as Failure {
                // A server that does not know this way of asking says so in a 400 that names it; the next way is
                // tried. Any other refusal is the answer.
                guard case .refused(let status, let detail) = failure, [400, 422].contains(status), Self.isAboutShape(detail) else { throw failure }
                last = failure
            }
        }
        throw last ?? Failure.unreadable("no answer")
    }

    public func answering(_ request: String, schema: Data) -> AsyncThrowingStream<FilingPiece, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    // As it is written only where the answer is held to the schema: asked for another way it may
                    // come wrapped in words, and is read when it is whole.
                    var reply: FilingReply?
                    if ShapeMemory.shared.shape(for: endpoint) == .schema {
                        reply = try await written(request, schema: schema) { continuation.yield(.text($0)) }
                    }
                    if reply == nil { reply = try await answer(request, schema: schema) }
                    if let reply { continuation.yield(.reply(reply)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Asks for the answer as it is written, tells each piece of its text as it arrives, and returns the reply
    /// whole. Nil when the server will not answer this way (a 400 before anything came): the plain way is next.
    /// A busy or failing server is asked again as in `ask`, but only while none of the answer has come.
    func written(_ request: String, schema: Data, tell: @Sendable (String) -> Void) async throws -> FilingReply? {
        var asking = URLRequest(url: endpoint, timeoutInterval: 600)
        asking.httpMethod = "POST"
        asking.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        asking.setValue("application/json", forHTTPHeaderField: "Content-Type")
        asking.httpBody = try body(request, schema: schema, shape: .schema, asItComes: true)
        var attempt = 0
        while true {
            try Task.checkCancellation()
            var text = ""
            do {
                let (bytes, response) = try await session.bytes(for: asking)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let failure: Failure
                do {
                    guard status == 200 else {
                        var detail = ""
                        for try await line in bytes.lines where detail.count < 2_000 { detail += line }
                        if [400, 422].contains(status) { return nil }
                        throw Self.failure(status: status, data: Data(detail.utf8))
                    }
                    var finish: String?, usage: [String: Any] = [:], model = ""
                    for try await line in LineFeedLines(bytes) {
                        // Other lines are a router's notes that it is still at work.
                        guard line.hasPrefix("data:") else { continue }
                        let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if data == "[DONE]" { break }
                        guard let chunk = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any] else { continue }
                        // A router can answer 200 with an error inside, when the model's own server failed.
                        if let error = chunk["error"] as? [String: Any] { throw Self.failure(status: error["code"] as? Int ?? 0, error: error) }
                        if let name = chunk["model"] as? String { model = name }
                        if let used = chunk["usage"] as? [String: Any] { usage = used }
                        guard let choice = (chunk["choices"] as? [[String: Any]])?.first else { continue }
                        if let reason = choice["finish_reason"] as? String { finish = reason }
                        if let more = (choice["delta"] as? [String: Any])?["content"] as? String, !more.isEmpty {
                            text += more
                            tell(more)
                        }
                    }
                    if finish == "length" {
                        throw Failure.unreadable("it was cut off: this model's answers are too short for the list of files")
                    }
                    guard let object = Self.filingObject(in: text) else {
                        throw Failure.unreadable(text.isEmpty ? "no text" : "no list of files in it")
                    }
                    return FilingReply(text: object, model: model,
                                       inputTokens: usage["prompt_tokens"] as? Int ?? 0,
                                       cachedTokens: (usage["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0,
                                       outputTokens: usage["completion_tokens"] as? Int ?? 0)
                } catch let inside as Failure {
                    failure = inside
                }
                // What was told cannot be taken back: only an answer of which nothing came is asked for again.
                guard text.isEmpty, case .refused(let code, let detail) = failure, Self.worthAnother.contains(code), attempt < waits.count,
                      !OpenAIFiling.isTooLarge(detail) else { throw failure }
            } catch let error as URLError where error.code != .cancelled {
                if !text.isEmpty || attempt >= waits.count { throw error }
            }
            try await Task.sleep(for: .seconds(waits[attempt]))
            attempt += 1
        }
    }

    /// Whether a refusal is about `response_format` and not about something else in the request.
    static func isAboutShape(_ detail: String) -> Bool {
        let lowered = detail.lowercased()
        return ["response_format", "json_schema", "json_object", "structured output", "schema"].contains { lowered.contains($0) }
    }

    static let worthAnother: Set<Int> = [408, 429, 500, 502, 503]

    func ask(_ request: String, schema: Data, shape: Shape) async throws -> FilingReply {
        var asking = URLRequest(url: endpoint, timeoutInterval: 600)
        asking.httpMethod = "POST"
        asking.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        asking.setValue("application/json", forHTTPHeaderField: "Content-Type")
        asking.httpBody = try body(request, schema: schema, shape: shape)
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                let (data, response) = try await session.data(for: asking)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                // A router can answer 200 with an error inside, when the model's own server failed.
                let failure: Failure
                do {
                    if status == 200 { return try Self.reply(from: data) }
                    failure = Self.failure(status: status, data: data)
                } catch let inside as Failure {
                    failure = inside
                }
                // A request too large for the key's allowance is refused however long one waits.
                guard case .refused(let code, let detail) = failure, Self.worthAnother.contains(code), attempt < waits.count,
                      !OpenAIFiling.isTooLarge(detail) else { throw failure }
            } catch let error as URLError where error.code != .cancelled {
                if attempt >= waits.count { throw error }
            }
            try await Task.sleep(for: .seconds(waits[attempt]))
            attempt += 1
        }
    }

    /// What a refusal says: the server's own message where it gives one, and whether it is about credit.
    static func failure(status: Int, data: Data) -> Failure {
        let whole = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let error = whole?["error"] as? [String: Any] else {
            let detail = String(decoding: data.prefix(500), as: UTF8.self)
            return status == 402 ? .noCredit(detail) : .refused(status: status, detail: detail)
        }
        return failure(status: status, error: error)
    }

    static func failure(status: Int, error: [String: Any]) -> Failure {
        let message = error["message"] as? String ?? "no reason given"
        let code = error["code"] as? String ?? ""
        let source = (error["metadata"] as? [String: Any])?["limit_source"] as? String ?? ""
        // 402 is "payment required"; a spent limit on the key itself comes as 403 naming the limit; OpenAI's own
        // server says "insufficient_quota" in a 429.
        if status == 402 || code == "insufficient_quota" || (status == 403 && (source.hasSuffix("_limit") || source.hasSuffix("_budget"))) {
            return .noCredit(message)
        }
        return .refused(status: status, detail: message)
    }

    /// The answer's text and what it used, from a Chat Completions reply.
    public static func reply(from data: Data) throws -> FilingReply {
        guard let whole = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw Failure.unreadable("not JSON") }
        if let error = whole["error"] as? [String: Any] {
            throw failure(status: error["code"] as? Int ?? 0, error: error)
        }
        guard let choice = (whole["choices"] as? [[String: Any]])?.first, let message = choice["message"] as? [String: Any] else {
            throw Failure.unreadable("no message in it")
        }
        var text = message["content"] as? String ?? ""
        if text.isEmpty, let parts = message["content"] as? [[String: Any]] {
            text = parts.compactMap { $0["text"] as? String }.joined()
        }
        // An answer that came and cannot be used was paid for like any other: its error carries what it used.
        let usage = whole["usage"] as? [String: Any]
        let input = usage?["prompt_tokens"] as? Int ?? 0
        let cached = (usage?["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
        let output = usage?["completion_tokens"] as? Int ?? 0
        let used = usage == nil ? nil : FilingUsed(inputTokens: input, cachedTokens: cached, outputTokens: output)
        if choice["finish_reason"] as? String == "length" {
            throw Failure.unusable("it was cut off: this model's answers are too short for the list of files", used: used)
        }
        if text.isEmpty, let refusal = message["refusal"] as? String, !refusal.isEmpty {
            throw Failure.unusable("the model declined: \(refusal)", used: used)
        }
        guard let object = filingObject(in: text) else {
            throw Failure.unusable(text.isEmpty ? "no text" : "no list of files in it", used: used)
        }
        return FilingReply(text: object, model: whole["model"] as? String ?? "", inputTokens: input, cachedTokens: cached, outputTokens: output)
    }

    /// The filing answer in a model's text, as JSON the assistant can read: the text itself when it is exactly
    /// that; otherwise what stands between the first "{" and the last "}" (a model without a schema may wrap its
    /// answer in a code fence or in a sentence), with every item given the four fields. Nil when there is no
    /// object with a list of files.
    static func filingObject(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidates = [trimmed]
        if let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}"), start < end {
            candidates.append(String(trimmed[start...end]))
        }
        for candidate in candidates {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(candidate.utf8))) as? [String: Any],
                  let files = object["files"] as? [Any] else { continue }
            let items = files.compactMap { $0 as? [String: Any] }
            let fields = ["file", "action", "to", "reason"]
            if items.count == files.count, items.allSatisfy({ item in fields.allSatisfy { item[$0] is String } }) { return candidate }
            // Without a schema a model may leave "to" or "reason" out of an item: they are empty then. An item
            // without a file or an action says nothing and is dropped.
            let whole: [[String: String]] = items.compactMap { item in
                guard let file = item["file"] as? String, let action = item["action"] as? String else { return nil }
                return ["file": file, "action": action, "to": item["to"] as? String ?? "", "reason": item["reason"] as? String ?? ""]
            }
            guard let data = try? JSONSerialization.data(withJSONObject: ["files": whole], options: [.withoutEscapingSlashes]) else { continue }
            return String(decoding: data, as: UTF8.self)
        }
        return nil
    }
}

/// Which way of asking for the answer's shape each server took, so that the ways it refused are not tried again
/// with every request. Kept while the app runs.
final class ShapeMemory: @unchecked Sendable {
    static let shared = ShapeMemory()
    // The lock guards the dictionary.
    private let lock = NSLock()
    private var taken: [URL: ChatFiling.Shape] = [:]

    func shape(for endpoint: URL) -> ChatFiling.Shape {
        lock.lock(); defer { lock.unlock() }
        return taken[endpoint] ?? .schema
    }

    func remember(_ shape: ChatFiling.Shape, for endpoint: URL) {
        lock.lock(); taken[endpoint] = shape; lock.unlock()
    }

    func forget() {
        lock.lock(); taken = [:]; lock.unlock()
    }
}
