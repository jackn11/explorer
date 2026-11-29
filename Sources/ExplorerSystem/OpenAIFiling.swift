import ExplorerCore
import Foundation

/// Asks an OpenAI model through the Responses API, as the filing lab did (`run.py`): the whole request as one
/// input, the answer held to a strict JSON schema, the model's default reasoning effort. Busy or failing
/// servers are tried again, three times, after 5, 10 and 15 seconds.
///
/// The answer can also be had as it is written (`answering`): the same request with `stream` set, answered in
/// server-sent events. gpt-6.2-sol writes its first answer within a second of being asked.
///
/// This is how OpenAI's own server is asked. Every other server is asked through `ChatFiling`.
public struct OpenAIFiling: FilingModel {
    /// The models the lab measured, with their listed prices (dollars per million tokens).
    public enum Choice: String, CaseIterable, Sendable {
        /// Right on 99 to 100% of files in homes of up to 10,006 folders, and in 1,001 loose files it sent
        /// nothing to the Trash wrongly and nothing to a wrong folder. About a tenth of a cent a file, asked
        /// about 200 files a request.
        case best = "gpt-6.2-sol"
        /// A twentieth of the price, 97 to 100% right; its few harmful answers were wrong Trash (which Explorer
        /// refuses for a file that is no copy) and files of one client filed under a client with a like name.
        case cheaper = "gpt-6-luna"

        /// What fresh input, input read back from OpenAI's prompt cache, and output cost: the listed prices.
        /// Left to itself OpenAI writes every request of 1,024 tokens or more to its prompt cache and charges a
        /// quarter more for that input ($2.50 and $0.125). No request here is repeated word for word, so nothing
        /// would ever be read back: the requests ask for nothing to be written (`PromptCache.none`), and fresh
        /// input costs what is listed.
        public var price: (input: Double, cached: Double, output: Double) {
            switch self {
            case .best: (2.0, 0.10, 10.0)
            case .cheaper: (0.10, 0.01, 0.50)
            }
        }
    }

    public enum Failure: Error, CustomStringConvertible, FilingFailureForGood, FilingFailurePaid {
        case refused(status: Int, detail: String)
        case unreadable(String)
        /// OpenAI answered, and the answer could not be used (no text in it, as when it was cut off): paid for
        /// all the same, with what OpenAI said it used.
        case unusable(String, used: FilingUsed?)

        /// The key refused, or the account's quota used up: asking for less does not help.
        public var isForGood: Bool {
            switch self {
            case .refused(let status, let detail): status == 401 || status == 403 || detail.contains("insufficient_quota")
            case .unreadable, .unusable: false
            }
        }

        public var used: FilingUsed? {
            if case .unusable(_, let used) = self { return used }
            return nil
        }

        public var description: String {
            switch self {
            case .refused(let status, let detail): "OpenAI answered \(status): \(detail)"
            case .unreadable(let detail), .unusable(let detail, _): "OpenAI's answer could not be read: \(detail)"
            }
        }
    }

    public let name: String
    public let price: (input: Double, cached: Double, output: Double)?
    let key: String
    let endpoint: URL
    let session: URLSession
    let waits: [Double]

    public init(choice: Choice, key: String, endpoint: URL = URL(string: "https://api.openai.com/v1/responses")!,
                session: URLSession = .shared, waits: [Double] = [5, 10, 15]) {
        self.init(model: choice.rawValue, price: choice.price, key: key, endpoint: endpoint, session: session, waits: waits)
    }

    /// Any model by its name, with its price where that is known.
    public init(model: String, price: (input: Double, cached: Double, output: Double)?, key: String,
                endpoint: URL = URL(string: "https://api.openai.com/v1/responses")!,
                session: URLSession = .shared, waits: [Double] = [5, 10, 15]) {
        name = model
        self.price = price
        self.key = key
        self.endpoint = endpoint
        self.session = session
        self.waits = waits
    }

    /// The body of a request: the model, the text, and the schema its answer must keep to. `asItComes`: the
    /// answer is sent as it is written.
    public func body(_ request: String, schema: Data, asItComes: Bool = false) throws -> Data {
        let shape = try JSONSerialization.jsonObject(with: schema)
        var body: [String: Any] = [
            "model": name, "input": request,
            "text": ["format": ["type": "json_schema", "name": "filing", "schema": shape, "strict": true]],
            PromptCache.key: PromptCache.none,
        ]
        if asItComes { body["stream"] = true }
        return try JSONSerialization.data(withJSONObject: body)
    }

    public func answer(_ request: String, schema: Data) async throws -> FilingReply {
        var asking = URLRequest(url: endpoint, timeoutInterval: 600)
        asking.httpMethod = "POST"
        asking.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        asking.setValue("application/json", forHTTPHeaderField: "Content-Type")
        asking.httpBody = try body(request, schema: schema)
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                let (data, response) = try await session.data(for: asking)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 200 { return try Self.reply(from: data) }
                let detail = String(decoding: data.prefix(500), as: UTF8.self)
                guard [429, 500, 502, 503].contains(status), attempt < waits.count, !Self.isTooLarge(detail) else {
                    throw Failure.refused(status: status, detail: detail)
                }
            } catch let error as URLError where error.code != .cancelled {
                if attempt >= waits.count { throw error }
            }
            try await Task.sleep(for: .seconds(waits[attempt]))
            attempt += 1
        }
    }

    public func answering(_ request: String, schema: Data) -> AsyncThrowingStream<FilingPiece, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let reply = try await written(request, schema: schema) { continuation.yield(.text($0)) }
                    continuation.yield(.reply(reply))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Asks for the answer as it is written, tells each piece of its text as it arrives, and returns the reply
    /// whole. A busy or failing server is asked again as in `answer`, but only while none of the answer has come:
    /// what was told cannot be taken back.
    func written(_ request: String, schema: Data, tell: @Sendable (String) -> Void) async throws -> FilingReply {
        var asking = URLRequest(url: endpoint, timeoutInterval: 600)
        asking.httpMethod = "POST"
        asking.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        asking.setValue("application/json", forHTTPHeaderField: "Content-Type")
        asking.httpBody = try body(request, schema: schema, asItComes: true)
        var attempt = 0
        while true {
            try Task.checkCancellation()
            var told = false
            do {
                let (bytes, response) = try await session.bytes(for: asking)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 200 {
                    for try await line in LineFeedLines(bytes) {
                        guard let event = Self.event(in: line), let kind = event["type"] as? String else { continue }
                        switch kind {
                        case "response.output_text.delta":
                            if let more = event["delta"] as? String, !more.isEmpty {
                                told = true
                                tell(more)
                            }
                        case "response.completed", "response.incomplete":
                            // The last event holds the reply as a plain request would have got it.
                            // (Anything but an object there cannot be written out again: that raises an exception no
                            // `try` catches.)
                            guard let response = event["response"] as? [String: Any] else {
                                throw Failure.unreadable("the server's last word was not an answer")
                            }
                            return try Self.reply(from: JSONSerialization.data(withJSONObject: response))
                        case "response.failed":
                            let error = (event["response"] as? [String: Any])?["error"] as? [String: Any]
                            throw Failure.unreadable(error?["message"] as? String ?? "the server gave up on it")
                        case "error":
                            throw Failure.unreadable(event["message"] as? String ?? "the server gave up on it")
                        default:
                            break
                        }
                    }
                    throw Failure.unreadable("the answer ended before it was whole")
                }
                var detail = ""
                for try await line in bytes.lines where detail.count < 500 { detail += line }
                guard [429, 500, 502, 503].contains(status), attempt < waits.count, !Self.isTooLarge(detail) else {
                    throw Failure.refused(status: status, detail: String(detail.prefix(500)))
                }
            } catch let error as URLError where error.code != .cancelled {
                if told || attempt >= waits.count { throw error }
            }
            try await Task.sleep(for: .seconds(waits[attempt]))
            attempt += 1
        }
    }

    /// True for a refusal that no waiting cures: the request holds more tokens than the key is allowed in a minute
    /// (a 429 like any other, but for its words), or more than the model takes. Sent again it is refused again, so
    /// it is not sent again; the filing assistant then asks in smaller requests.
    static func isTooLarge(_ detail: String) -> Bool {
        let said = detail.lowercased()
        return ["request too large", "must be reduced", "context length", "context_length"].contains { said.contains($0) }
    }

    /// What a line of an answer sent as it is written holds: the JSON after "data:". Nil for any other line.
    static func event(in line: String) -> [String: Any]? {
        guard line.hasPrefix("data:") else { return nil }
        let text = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    /// The answer's text and what it used, from the Responses API's reply.
    public static func reply(from data: Data) throws -> FilingReply {
        guard let whole = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.unreadable("not an object") }
        var text = ""
        for block in whole["output"] as? [[String: Any]] ?? [] where block["type"] as? String == "message" {
            for part in block["content"] as? [[String: Any]] ?? [] { text += part["text"] as? String ?? "" }
        }
        let usage = whole["usage"] as? [String: Any]
        let input = usage?["input_tokens"] as? Int ?? 0
        let cached = (usage?["input_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
        let output = usage?["output_tokens"] as? Int ?? 0
        guard !text.isEmpty else {
            // An answer with no text in it (cut off before any, say) was paid for all the same.
            throw Failure.unusable("no text (status \(whole["status"] as? String ?? "unknown"))",
                                   used: usage == nil ? nil : FilingUsed(inputTokens: input, cachedTokens: cached, outputTokens: output))
        }
        return FilingReply(text: text, model: whole["model"] as? String ?? "", inputTokens: input, cachedTokens: cached, outputTokens: output)
    }
}

/// What a request says about OpenAI's prompt cache.
///
/// OpenAI's models from GPT-5.6 on write a request's whole text to a cache as it arrives, at a quarter more
/// than the listed input price, so that a later request beginning with the very same text can read it back
/// for a twentieth. That pays for a conversation that grows turn by turn. A filing request is one message that
/// never comes again, so the write is paid and nothing is read: measured, 3,212 of 3,215 prompt tokens were
/// counted as cache writes and none as read, request after request. "Explicit" mode writes only up to marks a
/// request places, and these requests place none: nothing is written, and input costs the listed price.
enum PromptCache {
    static let key = "prompt_cache_options"
    static let none: [String: String] = ["mode": "explicit"]
}

/// How the filing assistant reads files on a Mac: everything Explorer's search reads for a loose file (documents,
/// PDFs, pictures through Vision), only the first 4 KB of text files for kept files, and the site a loose file was
/// downloaded from, as the Mac noted it.
public enum FilingReading {
    public static let live = HomeSurvey.Reading(
        loose: { url in
            if let text = DocumentText.text(of: url), text.contains(where: { !$0.isWhitespace }) { return String(text.prefix(4000)) }
            // A kind Explorer has no reader for, that is text all the same.
            return DocumentText.kind(of: url) == nil ? HomeSurvey.Reading.plainBytes(url).flatMap(Self.printable) : nil
        },
        kept: { url in
            // The first 4 KB of what is text; nothing else (a home has tens of thousands of kept files).
            switch DocumentText.kind(of: url) {
            case .plain?, .data?: return HomeSurvey.Reading.plainBytes(url).flatMap { Self.printable($0) }
            case .webPage?: return HomeSurvey.Reading.plainBytes(url).map(DocumentText.plainText(fromHTML:))
            default: return nil
            }
        },
        source: whereFrom)

    /// Text that reads as text: no control characters but line breaks and tabs.
    static func printable(_ text: String) -> String? {
        text.unicodeScalars.contains { $0.value < 32 && !"\n\r\t".unicodeScalars.contains($0) } ? nil : text
    }

    /// The site a file was downloaded from: the page it was taken from when the Mac noted one (a bank's site
    /// rather than the server it sent the file from), else where the file itself came from. Only the site's name.
    @Sendable public static func whereFrom(_ url: URL) -> String? {
        let name = "com.apple.metadata:kMDItemWhereFroms"
        let size = getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        guard read == size, let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] else { return nil }
        let hosts = list.compactMap { URL(string: $0)?.host() }.filter { !$0.isEmpty }
        guard var host = hosts.count > 1 ? hosts[1] : hosts.first else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }
}
