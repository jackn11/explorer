import ExplorerCore
import Foundation

/// The credit service: where someone without a key of their own buys credit for the filing assistant, by card,
/// and where the app reads what is left.
///
/// The service keeps accounts and payments only. It gives each paying account a key of its own for the model's
/// server, limited to what was paid for, and the app asks the model with that key directly: nothing about
/// anyone's files passes through the credit service. An account is a random token the app keeps in the
/// Keychain; there is nothing to sign up for.
public struct FilingCreditClient: Sendable {
    /// A model on offer, with the model server's own prices (dollars per million tokens).
    public struct Model: Sendable, Equatable, Codable {
        /// The model's name on the server.
        public var id: String
        /// What the sheet calls it ("Most accurate").
        public var name: String
        /// A few words the sheet shows in brackets after the name; empty for the name alone.
        public var about: String
        public var input: Double
        public var cached: Double
        public var output: Double
        /// What else a request to this model carries, as the text of a JSON object
        /// (`{"provider": {"data_collection": "deny"}}`): which of the model's hosts may run it, a limit on its
        /// answer. The service measured the model asked exactly this way. Nil for nothing more.
        public var request: String?

        public init(id: String, name: String, about: String, input: Double, cached: Double, output: Double, request: String? = nil) {
            self.id = id
            self.name = name
            self.about = about
            self.input = input
            self.cached = cached
            self.output = output
            self.request = request
        }

        /// What the user pays for it: the server's price times `factor`.
        public func price(times factor: Double) -> FilingPrice {
            FilingPrice(input: input, cached: cached, output: output).times(factor)
        }
    }

    /// What is sold: the amounts, the models, and how many times the model server's price the user pays.
    public struct Offer: Sendable, Equatable, Codable {
        /// The server the account's key is for.
        public var server: URL
        public var factor: Double
        public var models: [Model]
        /// The amounts of credit sold, in cents.
        public var topUps: [Int]

        public init(server: URL, factor: Double, models: [Model], topUps: [Int]) {
            self.server = server
            self.factor = factor
            self.models = models
            self.topUps = topUps
        }
    }

    /// An account as the app shows and uses it.
    public struct Account: Sendable, Equatable {
        public var leftCents: Int
        public var boughtCents: Int
        /// A payment was made that the key does not allow for yet: look again in a moment.
        public var pending: Bool
        /// The key is switched off (a payment is disputed).
        public var disabled: Bool
        /// The key to ask the model with; nil until the first payment has arrived.
        public var key: String?
        public var offer: Offer

        public init(leftCents: Int, boughtCents: Int, pending: Bool = false, disabled: Bool = false, key: String?, offer: Offer) {
            self.leftCents = leftCents
            self.boughtCents = boughtCents
            self.pending = pending
            self.disabled = disabled
            self.key = key
            self.offer = offer
        }
    }

    /// A payment started: the page to pay on, and the new account's token when this was its first.
    public struct Checkout: Sendable, Equatable {
        public var page: URL
        public var account: String?
    }

    public enum Failure: Error, CustomStringConvertible, Equatable {
        case refused(status: Int, code: String, message: String)
        case unreadable

        public var description: String {
            switch self {
            case .refused(_, _, let message): message
            case .unreadable: "The credit service's answer could not be read"
            }
        }
    }

    let service: URL
    let session: URLSession

    /// `service` is where the credit service is ("https://…"), with no path.
    public init(service: URL, session: URLSession = .shared) {
        self.service = service
        self.session = session
    }

    /// What is sold. Needs no account.
    ///
    /// The offer and the account are asked for in their second version, which lists every model, those with a
    /// `request` too. The first version is for apps that put nothing of a `request` into what they send: the
    /// service offers them only models that need none.
    public func offer() async throws -> Offer {
        let data = try await send("GET", "v2/offer", account: nil, body: nil)
        return try Self.decode(Offer.self, from: data)
    }

    /// Starts buying `cents` of credit, for `account` or, without one, for a new account.
    public func checkout(cents: Int, account: String?) async throws -> Checkout {
        struct Wire: Decodable { var url: URL; var account: String? }
        let body = try JSONSerialization.data(withJSONObject: ["amount_cents": cents])
        let data = try await send("POST", "v1/checkout", account: account, body: body)
        let wire = try Self.decode(Wire.self, from: data)
        // The page is opened in the user's browser: nothing but a secure web page will do.
        guard wire.url.scheme?.lowercased() == "https" else { throw Failure.unreadable }
        return Checkout(page: wire.url, account: wire.account)
    }

    /// The account's credit and key.
    public func account(_ token: String) async throws -> Account {
        struct Wire: Decodable {
            struct Credit: Decodable { var leftCents: Int; var boughtCents: Int }
            var credit: Credit
            var pending: Bool
            var disabled: Bool
            var key: String?
            var server: URL
            var factor: Double
            var models: [Model]
            var topUps: [Int]
        }
        let data = try await send("GET", "v2/account", account: token, body: nil)
        let wire = try Self.decode(Wire.self, from: data)
        return Account(leftCents: wire.credit.leftCents, boughtCents: wire.credit.boughtCents, pending: wire.pending, disabled: wire.disabled,
                       key: wire.key, offer: Offer(server: wire.server, factor: wire.factor, models: wire.models, topUps: wire.topUps))
    }

    func send(_ method: String, _ path: String, account: String?, body: Data?) async throws -> Data {
        var asking = URLRequest(url: service.appendingPathComponent(path), timeoutInterval: 30)
        asking.httpMethod = method
        if let account { asking.setValue("Bearer " + account, forHTTPHeaderField: "Authorization") }
        if let body {
            asking.setValue("application/json", forHTTPHeaderField: "Content-Type")
            asking.httpBody = body
        }
        let (data, response) = try await session.data(for: asking)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let error = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? [String: Any]
            throw Failure.refused(status: status, code: error?["code"] as? String ?? "", message: error?["message"] as? String ?? "The credit service answered \(status)")
        }
        return data
    }

    static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw Failure.unreadable
        }
    }
}

/// Asking on bought credit. The asking itself is the server's own; only "nothing left to spend" is said as the
/// user knows it: the server speaks of the key's limit in its own prices, which the user never saw.
///
/// Credit just bought takes the server about half a minute to honour (measured: a key whose limit was raised
/// was still refused 21 seconds later and answered after 31). So where credit was bought in the last minutes
/// (`waits`: `whileCreditArrives`), the first request of a run that is refused for want of credit is asked again
/// after 10, 15 and 20 seconds before the run is told the credit is used up. Only the first: once a request of
/// the run has been answered, or the waiting has been done once, a refusal means what it says and is passed on
/// at once. With no purchase lately there is nothing to wait for (`waits` empty): credit that is used up is said
/// to be at the first refusal, in a second, not after three quarters of a minute.
public struct CreditFiling: FilingModel {
    public enum Failure: Error, CustomStringConvertible, Equatable, FilingFailureForGood {
        case usedUp

        public var isForGood: Bool { true }

        public var description: String { "Your credit is used up; add more with ⋯ beside Suggest Places" }
    }

    let asking: any FilingModel
    let waits: [Double]
    private let patience = Patience()

    /// How long a first refusal is waited out, in seconds, while credit just bought may still be on its way.
    public static let whileCreditArrives: [Double] = [10, 15, 20]

    public init(_ asking: any FilingModel, waits: [Double] = []) {
        self.asking = asking
        self.waits = waits
    }

    public var name: String { asking.name }
    public var price: (input: Double, cached: Double, output: Double)? { asking.price }

    public func answer(_ request: String, schema: Data) async throws -> FilingReply {
        var waited = 0
        while true {
            do {
                let reply = try await asking.answer(request, schema: schema)
                patience.spend()
                return reply
            } catch let failure as ChatFiling.Failure {
                guard case .noCredit = failure else { throw failure }
                // The first refusal of a run takes the waiting for itself; any later one is told at once.
                guard waited > 0 || patience.take(), waited < waits.count else { throw Failure.usedUp }
                try await Task.sleep(for: .seconds(waits[waited]))
                waited += 1
            }
        }
    }

    /// The answer as it is written, as the server's own asking gives it: without this a run on credit showed
    /// nothing until a whole request (of up to 200 files) was answered, and Stop threw away what had been
    /// written. A refusal for want of credit comes before any of the answer, and is waited out as in `answer`.
    public func answering(_ request: String, schema: Data) -> AsyncThrowingStream<FilingPiece, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var waited = 0
                var begun = false
                while true {
                    do {
                        for try await piece in asking.answering(request, schema: schema) {
                            begun = true
                            if case .reply = piece { patience.spend() }
                            continuation.yield(piece)
                        }
                        continuation.finish()
                        return
                    } catch let failure as ChatFiling.Failure {
                        guard case .noCredit = failure, !begun else {
                            continuation.finish(throwing: failure)
                            return
                        }
                        guard waited > 0 || patience.take(), waited < waits.count else {
                            continuation.finish(throwing: Failure.usedUp)
                            return
                        }
                        do {
                            try await Task.sleep(for: .seconds(waits[waited]))
                        } catch {
                            continuation.finish(throwing: error)
                            return
                        }
                        waited += 1
                    } catch {
                        continuation.finish(throwing: error)
                        return
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Whether this run may still wait for credit to arrive: once, and only before its first answer.
    private final class Patience: @unchecked Sendable {
        // The lock guards `left`.
        private let lock = NSLock()
        private var left = true

        /// Takes the one wait; false when it is gone.
        func take() -> Bool {
            lock.lock(); defer { lock.unlock() }
            defer { left = false }
            return left
        }

        func spend() {
            lock.lock(); left = false; lock.unlock()
        }
    }
}
