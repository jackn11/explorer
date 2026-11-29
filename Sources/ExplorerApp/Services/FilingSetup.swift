import ExplorerCore
import ExplorerSystem
import Foundation

/// Which way Suggest Places pays for asking a model.
public nonisolated enum FilingProvider: String, Sendable {
    /// Credit bought with a card from the credit service: no key to find.
    case credit
    /// A key the user brought, for a server of their choice.
    case ownKey
}

/// What the user chose in the sheet before a run. The keys themselves are in the Keychain.
public nonisolated struct FilingChoice: Sendable, Equatable {
    public var provider: FilingProvider
    /// With a key of their own: the server's address as typed or chosen, and the model's name there.
    public var server: String
    public var model: String
    /// With credit: the offered model's name on the server; empty for the first one offered.
    public var creditModel: String

    public init(provider: FilingProvider = .credit, server: String = FilingService.openAI.absoluteString,
                model: String = OpenAIFiling.Choice.best.rawValue, creditModel: String = "") {
        self.provider = provider
        self.server = server
        self.model = model
        self.creditModel = creditModel
    }
}

/// How Suggest Places is set up: the choice above and whether it runs on its own, in the app's settings; the
/// keys in the Keychain; what the credit service last offered, so that a run needs no word from it. Memory in
/// tests.
public nonisolated struct FilingSetup: Sendable {
    public var choice: @Sendable () -> FilingChoice
    public var saveChoice: @Sendable (FilingChoice) -> Void
    public var secret: @Sendable (FilingKeychain.Item) -> String?
    /// Keeps a secret, or forgets it when nil. False when the Keychain refused.
    public var saveSecret: @Sendable (FilingKeychain.Item, String?) -> Bool
    /// What the credit service last said it offers: the server its keys are for, the models and their prices.
    public var offer: @Sendable () -> FilingCreditClient.Offer?
    public var saveOffer: @Sendable (FilingCreditClient.Offer?) -> Void
    /// Whether new loose files are asked about without the user pressing Suggest Places (`FilingAutopilot`).
    public var automatic: @Sendable () -> Bool
    public var saveAutomatic: @Sendable (Bool) -> Void

    public init(choice: @escaping @Sendable () -> FilingChoice, saveChoice: @escaping @Sendable (FilingChoice) -> Void,
                secret: @escaping @Sendable (FilingKeychain.Item) -> String?, saveSecret: @escaping @Sendable (FilingKeychain.Item, String?) -> Bool,
                offer: @escaping @Sendable () -> FilingCreditClient.Offer?, saveOffer: @escaping @Sendable (FilingCreditClient.Offer?) -> Void,
                automatic: @escaping @Sendable () -> Bool, saveAutomatic: @escaping @Sendable (Bool) -> Void) {
        self.choice = choice
        self.saveChoice = saveChoice
        self.secret = secret
        self.saveSecret = saveSecret
        self.offer = offer
        self.saveOffer = saveOffer
        self.automatic = automatic
        self.saveAutomatic = saveAutomatic
    }

    /// The server, key and model to ask with now. Nil while what was chosen is not ready: no key yet, an address
    /// that is none, or credit never bought.
    public func service() -> FilingService? {
        let choice = choice()
        switch choice.provider {
        case .ownKey:
            let model = choice.model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let key = secret(.ownKey), let server = FilingService.address(choice.server), !model.isEmpty else { return nil }
            return FilingService(server: server, key: key, model: model, price: FilingPrice.listed(for: model))
        case .credit:
            guard let key = secret(.creditKey), let offer = offer(),
                  let model = offer.models.first(where: { $0.id == choice.creditModel }) ?? offer.models.first else { return nil }
            return FilingService(server: offer.server, key: key, model: model.id, price: model.price(times: offer.factor), onCredit: true,
                                 request: model.request)
        }
    }

    nonisolated static let providerDefault = "FilingProvider"
    nonisolated static let serverDefault = "FilingServer"
    nonisolated static let modelDefault = "FilingModel"
    nonisolated static let creditModelDefault = "FilingCreditModel"
    nonisolated static let offerDefault = "FilingCreditOffer"
    nonisolated static let automaticDefault = "FilingAutomatic"

    public static let live = FilingSetup(
        choice: {
            let defaults = UserDefaults.standard
            // Until the user chooses: their own key when they have given one, else credit.
            let provider = defaults.string(forKey: providerDefault).flatMap(FilingProvider.init(rawValue:))
                ?? (FilingKeychain.read(.ownKey) != nil ? .ownKey : .credit)
            return FilingChoice(provider: provider,
                                server: defaults.string(forKey: serverDefault) ?? FilingService.openAI.absoluteString,
                                model: defaults.string(forKey: modelDefault) ?? OpenAIFiling.Choice.best.rawValue,
                                creditModel: defaults.string(forKey: creditModelDefault) ?? "")
        },
        saveChoice: { choice in
            let defaults = UserDefaults.standard
            defaults.set(choice.provider.rawValue, forKey: providerDefault)
            defaults.set(choice.server, forKey: serverDefault)
            defaults.set(choice.model, forKey: modelDefault)
            defaults.set(choice.creditModel, forKey: creditModelDefault)
        },
        secret: { FilingKeychain.read($0) }, saveSecret: { FilingKeychain.save($1, as: $0) },
        offer: { UserDefaults.standard.data(forKey: offerDefault).flatMap { try? JSONDecoder().decode(FilingCreditClient.Offer.self, from: $0) } },
        saveOffer: { UserDefaults.standard.set($0.flatMap { try? JSONEncoder().encode($0) }, forKey: offerDefault) },
        automatic: { UserDefaults.standard.object(forKey: automaticDefault) as? Bool ?? true },
        saveAutomatic: { UserDefaults.standard.set($0, forKey: automaticDefault) })

    /// Kept in memory only (tests). `key` is a key of the user's own; with one, the choice is to use it.
    public static func inMemory(key: String? = nil, choice: FilingChoice = FilingChoice(provider: .ownKey), automatic: Bool = false,
                                creditAccount: String? = nil, creditKey: String? = nil, offer: FilingCreditClient.Offer? = nil) -> FilingSetup {
        var secrets: [FilingKeychain.Item: String] = [:]
        secrets[.ownKey] = key
        secrets[.creditAccount] = creditAccount
        secrets[.creditKey] = creditKey
        let box = SetupBox(choice: choice, secrets: secrets, offer: offer, automatic: automatic)
        return FilingSetup(choice: { box.read(\.choice) }, saveChoice: { new in box.change { $0.choice = new } },
                           secret: { item in box.read(\.secrets)[item] }, saveSecret: { item, value in box.change { $0.secrets[item] = value }; return true },
                           offer: { box.read(\.offer) }, saveOffer: { new in box.change { $0.offer = new } },
                           automatic: { box.read(\.automatic) }, saveAutomatic: { new in box.change { $0.automatic = new } })
    }
}

/// A test's setup, behind a lock.
private nonisolated final class SetupBox: @unchecked Sendable {
    nonisolated struct Kept {
        var choice: FilingChoice
        var secrets: [FilingKeychain.Item: String]
        var offer: FilingCreditClient.Offer?
        var automatic: Bool
    }

    // The lock guards `kept`.
    private var kept: Kept
    private let lock = NSLock()

    init(choice: FilingChoice, secrets: [FilingKeychain.Item: String], offer: FilingCreditClient.Offer?, automatic: Bool) {
        kept = Kept(choice: choice, secrets: secrets, offer: offer, automatic: automatic)
    }

    func read<Value>(_ path: KeyPath<Kept, Value>) -> Value {
        lock.lock(); defer { lock.unlock() }
        return kept[keyPath: path]
    }

    func change(_ body: (inout Kept) -> Void) {
        lock.lock(); defer { lock.unlock() }
        body(&kept)
    }
}

nonisolated extension ExplorerInfo {
    /// Where the credit service is (the app's Info.plist, `ExplorerCreditService`): credit for Suggest Places
    /// can be bought there. Nil in a copy built without one, which offers only a key of the user's own.
    public static var creditService: URL? {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "ExplorerCreditService") as? String,
              let url = URL(string: text), url.scheme?.lowercased() == "https", url.host() != nil else { return nil }
        return url
    }
}

/// Buying credit and reading what is left, as the sheet needs them: the credit service in the app, stand-ins in
/// tests. Present only where the app was built with the credit service's address; without it the sheet offers
/// only a key of the user's own.
public nonisolated struct FilingCreditDesk: Sendable {
    /// What is sold. Needs no account.
    public var offer: @Sendable () async throws -> FilingCreditClient.Offer
    /// The credit left and the key to ask with, or nil when no credit was ever bought on this Mac.
    public var account: @Sendable () async throws -> FilingCreditClient.Account?
    /// Starts buying that many cents of credit: the page to pay on.
    public var buy: @Sendable (Int) async throws -> URL

    public init(offer: @escaping @Sendable () async throws -> FilingCreditClient.Offer,
                account: @escaping @Sendable () async throws -> FilingCreditClient.Account?,
                buy: @escaping @Sendable (Int) async throws -> URL) {
        self.offer = offer
        self.account = account
        self.buy = buy
    }

    public nonisolated enum Failure: Error, CustomStringConvertible {
        case keychain

        public var description: String { "Your Keychain would not keep the credit account" }
    }

    /// The credit service itself. What it says is kept in `setup` as it comes: the account's token at the first
    /// purchase (before the page to pay on is handed out: a payment must never go to an account that was not
    /// kept), the key and the offer with every look.
    public static func live(client: FilingCreditClient, setup: FilingSetup) -> FilingCreditDesk {
        FilingCreditDesk(
            offer: {
                let offer = try await client.offer()
                setup.saveOffer(offer)
                return offer
            },
            account: {
                guard let token = setup.secret(.creditAccount) else { return nil }
                let account = try await client.account(token)
                setup.saveOffer(account.offer)
                // A key that cannot be kept cannot be asked with: better said now than at the first run.
                if let key = account.key, key != setup.secret(.creditKey), !setup.saveSecret(.creditKey, key) { throw Failure.keychain }
                return account
            },
            buy: { cents in
                let checkout = try await client.checkout(cents: cents, account: setup.secret(.creditAccount))
                if let token = checkout.account, !setup.saveSecret(.creditAccount, token) { throw Failure.keychain }
                return checkout.page
            })
    }
}
