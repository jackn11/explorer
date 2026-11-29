import ExplorerCore
import Foundation

/// A model's listed price in dollars per million tokens: fresh input, cached input, output.
public struct FilingPrice: Sendable, Equatable, Codable {
    public var input: Double
    public var cached: Double
    public var output: Double

    public init(input: Double, cached: Double, output: Double) {
        self.input = input
        self.cached = cached
        self.output = output
    }

    /// The price times `factor`: what someone pays who is charged that many times the listed price.
    public func times(_ factor: Double) -> FilingPrice {
        FilingPrice(input: input * factor, cached: cached * factor, output: output * factor)
    }

    var tuple: (input: Double, cached: Double, output: Double) { (input, cached, output) }

    /// The listed prices of the models the lab measured, under the name OpenAI gives them or the name a router
    /// gives them ("openai/gpt-6.2-sol"). Nil for any other model: its runs show no cost.
    public static func listed(for model: String) -> FilingPrice? {
        let name = model.split(separator: "/").last.map(String.init) ?? model
        return OpenAIFiling.Choice(rawValue: name).map { FilingPrice(input: $0.price.input, cached: $0.price.cached, output: $0.price.output) }
    }
}

/// All it takes to ask a model: a server that speaks OpenAI's API, a key for it, and the model's name there.
/// The same whether the user brought the key or bought credit: with credit, the credit service names the server
/// and gives the key.
public struct FilingService: Sendable, Equatable {
    /// Where the server's API starts: "https://api.openai.com/v1".
    public var server: URL
    public var key: String
    public var model: String
    /// What the user pays, where known.
    public var price: FilingPrice?
    /// The key is one the credit service gave: its limit is the credit the user bought.
    public var onCredit: Bool
    /// What else each request carries, as the text of a JSON object: the credit service's word for its model
    /// (`FilingCreditClient.Model.request`). Nil for nothing more.
    public var request: String?
    /// Credit was bought in the last minutes, and the server may not honour it yet: a first refusal for want of
    /// credit is waited out (`CreditFiling`). False otherwise: a refusal for want of credit is told at once.
    public var awaitsCredit: Bool

    public init(server: URL, key: String, model: String, price: FilingPrice? = nil, onCredit: Bool = false, request: String? = nil,
                awaitsCredit: Bool = false) {
        self.server = server
        self.key = key
        self.model = model
        self.price = price
        self.onCredit = onCredit
        self.request = request
        self.awaitsCredit = awaitsCredit
    }

    public static let openAI = URL(string: "https://api.openai.com/v1")!
    public static let openRouter = URL(string: "https://openrouter.ai/api/v1")!

    /// The server's address from what someone typed or pasted: spaces and a slash at the end dropped, a pasted
    /// "/chat/completions" or "/responses" cut off. Nil when it is no web address, and for plain http to anything
    /// but this Mac or its own network (a key must not cross the internet unprotected).
    public static func address(_ typed: String) -> URL? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        for ending in ["/chat/completions", "/responses"] where text.lowercased().hasSuffix(ending) {
            text.removeLast(ending.count)
        }
        guard let url = URL(string: text), let host = url.host(), !host.isEmpty, url.query() == nil, url.fragment() == nil else { return nil }
        switch url.scheme?.lowercased() {
        case "https": return url
        case "http": return isOnThisNetwork(host) ? url : nil
        default: return nil
        }
    }

    /// This Mac, a name on its own network, or an address reserved for private networks.
    static func isOnThisNetwork(_ host: String) -> Bool {
        let name = host.lowercased()
        if name == "localhost" || name == "::1" || name.hasSuffix(".local") || !name.contains(".") && !name.contains(":") { return true }
        let parts = name.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, name.split(separator: ".").count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        return parts[0] == 127 || parts[0] == 10 || (parts[0] == 192 && parts[1] == 168) || (parts[0] == 172 && (16...31).contains(parts[1]))
    }

    /// What asks this service: OpenAI's own server through its Responses API, as the lab measured it; every other
    /// server through Chat Completions, which is what "OpenAI-compatible" means.
    public func asker(session: URLSession = .shared) -> any FilingModel {
        let asker: any FilingModel = server.host()?.lowercased() == "api.openai.com"
            ? OpenAIFiling(model: model, price: price?.tuple, key: key, endpoint: server.appendingPathComponent("responses"), session: session)
            : ChatFiling(model: model, key: key, server: server, price: price?.tuple, extra: request, session: session)
        return onCredit ? CreditFiling(asker, waits: awaitsCredit ? CreditFiling.whileCreditArrives : []) : asker
    }
}
