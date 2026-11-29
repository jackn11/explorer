import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// The sheet before a run of Suggest Places, and what it sets up: paying with credit bought on the spot, or
/// with a key of one's own for any server. The credit service is a stand-in, the setup is kept in memory, and
/// no page is ever opened in a browser. Every key, token and address is made up.
extension UITests {
    @Suite struct FilingAskSheetTests {
        nonisolated static let offer = FilingCreditClient.Offer(
            server: URL(string: "https://openrouter.ai/api/v1")!, factor: 1.5,
            // The first by its name alone, the second with a few words after it: the sheet shows both ways.
            models: [.init(id: "openai/gpt-6.2-sol", name: "Most accurate", about: "", input: 2.0, cached: 0.10, output: 10.0),
                     .init(id: "openai/gpt-6-luna", name: "Cheaper", about: "a made-up note", input: 0.10, cached: 0.01, output: 0.50)],
            topUps: [500, 1000, 2000])

        /// A credit service in memory: what the account holds can be changed between looks.
        nonisolated final class Credit: @unchecked Sendable {
            // The lock guards everything below.
            private let lock = NSLock()
            private var held: FilingCreditClient.Account?
            private var failing = false
            private var shut = false
            private var purchases: [Int] = []
            private var lookCount = 0

            var account: FilingCreditClient.Account? {
                get { lock.lock(); defer { lock.unlock() }; return held }
                set { lock.lock(); held = newValue; lock.unlock() }
            }
            var fails: Bool {
                get { lock.lock(); defer { lock.unlock() }; return failing }
                set { lock.lock(); failing = newValue; lock.unlock() }
            }
            /// The credit service answers, and says it sells nothing yet.
            var closed: Bool {
                get { lock.lock(); defer { lock.unlock() }; return shut }
                set { lock.lock(); shut = newValue; lock.unlock() }
            }
            var bought: [Int] { lock.lock(); defer { lock.unlock() }; return purchases }
            nonisolated static let notOpen = FilingCreditClient.Failure.refused(status: 503, code: "not_open", message: "Explorer Credit is not open yet.")
            var looks: Int { lock.lock(); defer { lock.unlock() }; return lookCount }

            private func note(_ cents: Int?) {
                lock.lock()
                if let cents { purchases.append(cents) } else { lookCount += 1 }
                lock.unlock()
            }

            var desk: FilingCreditDesk {
                FilingCreditDesk(
                    offer: { [self] in
                        if fails { throw URLError(.notConnectedToInternet) }
                        if closed { throw Self.notOpen }
                        return UITests.FilingAskSheetTests.offer
                    },
                    account: { [self] in
                        note(nil)
                        if fails { throw URLError(.notConnectedToInternet) }
                        if closed { throw Self.notOpen }
                        return account
                    },
                    buy: { [self] cents in
                        if fails { throw FilingCreditClient.Failure.refused(status: 429, code: "too_many", message: "Too many requests. Try again later.") }
                        note(cents)
                        return URL(string: "https://pay.example/c/\(cents)")!
                    })
            }

            static func holding(left: Int, bought: Int, pending: Bool = false, disabled: Bool = false, key: String? = "sk-made-up-credit") -> FilingCreditClient.Account {
                FilingCreditClient.Account(leftCents: left, boughtCents: bought, pending: pending, disabled: disabled, key: key,
                                           offer: UITests.FilingAskSheetTests.offer)
            }
        }

        private func makeSheet(_ setup: FilingSetup, credit: Credit? = nil, looseCount: Int = 3, purpose: FilingAskSheet.Purpose = .run,
                               opened: @escaping (URL) -> Void = { _ in }) async -> FilingAskSheet {
            let sheet = FilingAskSheet(setup: setup, credit: credit?.desk, looseCount: looseCount, purpose: purpose, pollEvery: .milliseconds(20),
                                       notifications: NotificationCenter(), openPage: opened)
            sheet.loadViewIfNeeded()
            await sheet.creditWork?.value
            return sheet
        }

        private func shown(_ sheet: FilingAskSheet) -> Set<FilingAskSheet.Row> {
            Set(FilingAskSheet.Row.allCases.filter { sheet.isShown($0) })
        }

        // MARK: A key of one's own

        @Test func withoutACreditServiceTheSheetTakesAKeyForOpenAI() async throws {
            let sheet = await makeSheet(.inMemory(choice: FilingChoice()))
            #expect(shown(sheet) == [.server, .key, .ownModel, .automatic, .limit])
            #expect(sheet.serverPopup.itemTitles == ["OpenAI", "OpenRouter", "Another server…"] && sheet.serverPopup.indexOfSelectedItem == 0)
            #expect(sheet.ownModelPopup.itemTitles == ["gpt-6.2-sol: the most accurate",
                                                       "gpt-6-luna: cheaper", "Another model…"])
            #expect(sheet.keyField.placeholderString == "Paste your key")
            #expect(!sheet.suggestButton.isEnabled)

            var answer: FilingAskSheet.Answer?
            sheet.onDone = { answer = $0 }
            sheet.confirm(nil)
            #expect(answer == nil)
            sheet.keyField.stringValue = "  sk-new  "
            sheet.ownModelPopup.selectItem(at: 1)
            sheet.somethingChanged(nil)
            #expect(sheet.suggestButton.isEnabled)
            sheet.confirm(nil)
            #expect(answer == FilingAskSheet.Answer(choice: FilingChoice(provider: .ownKey, server: "https://api.openai.com/v1", model: "gpt-6-luna"),
                                                    key: "sk-new", automatic: false))
        }

        @Test func aKeptKeyNeedsNoTypingAndNoLooseFilesMeansNothingToAsk() async throws {
            let setup = FilingSetup.inMemory(key: "sk-kept", choice: FilingChoice(provider: .ownKey, model: "gpt-6-luna"), automatic: true)
            let kept = await makeSheet(setup)
            #expect(kept.suggestButton.isEnabled && kept.ownModelPopup.indexOfSelectedItem == 1 && kept.automaticBox.state == .on)
            #expect(kept.keyField.placeholderString == "Kept in your Keychain (type a new key to change it)")
            var answer: FilingAskSheet.Answer?
            kept.onDone = { answer = $0 }
            kept.automaticBox.state = .off
            kept.confirm(nil)
            #expect(answer?.key == nil && answer?.choice.model == "gpt-6-luna" && answer?.automatic == false)

            let none = await makeSheet(setup, looseCount: 0)
            #expect(!none.suggestButton.isEnabled)
            none.onDone = { answer = $0 }
            none.cancel(nil)
            #expect(answer == nil)
        }

        @Test func openRouterKeepsTheSameModelUnderItsNameThereAndAnyOtherModelCanBeNamed() async throws {
            let sheet = await makeSheet(.inMemory(key: "sk-kept", choice: FilingChoice(provider: .ownKey, model: "gpt-6-luna")))
            sheet.serverPopup.selectItem(at: 1)
            sheet.serverChanged(nil)
            #expect(sheet.ownModelPopup.itemTitles == ["openai/gpt-6.2-sol: the most accurate",
                                                       "openai/gpt-6-luna: cheaper", "Another model…"])
            #expect(sheet.ownModelPopup.indexOfSelectedItem == 1 && sheet.modelText == "openai/gpt-6-luna")
            #expect(shown(sheet) == [.server, .key, .ownModel, .automatic, .limit] && sheet.suggestButton.isEnabled)

            sheet.ownModelPopup.selectItem(at: 2)
            sheet.somethingChanged(nil)
            #expect(shown(sheet) == [.server, .key, .ownModel, .ownModelName, .automatic, .limit])
            #expect(!sheet.suggestButton.isEnabled)
            sheet.ownModelField.stringValue = " another-maker/another-model "
            sheet.somethingChanged(nil)
            var answer: FilingAskSheet.Answer?
            sheet.onDone = { answer = $0 }
            sheet.confirm(nil)
            #expect(answer?.choice == FilingChoice(provider: .ownKey, server: "https://openrouter.ai/api/v1", model: "another-maker/another-model"))

            // Back to OpenAI: a model it has no name for is not carried along; its first is chosen.
            sheet.serverPopup.selectItem(at: 0)
            sheet.serverChanged(nil)
            #expect(sheet.modelText == "gpt-6.2-sol" && !sheet.isShown(.ownModelName))
        }

        @Test func anotherServerTakesItsAddressAndTheModelsNameThere() async throws {
            let sheet = await makeSheet(.inMemory(choice: FilingChoice(provider: .ownKey)))
            sheet.serverPopup.selectItem(at: 2)
            sheet.serverChanged(nil)
            #expect(shown(sheet) == [.server, .address, .key, .ownModelName, .automatic, .limit])
            sheet.keyField.stringValue = "none"
            sheet.ownModelField.stringValue = "some-model"
            // A key is not sent across the internet unprotected.
            sheet.addressField.stringValue = "http://models.example/v1"
            sheet.somethingChanged(nil)
            #expect(!sheet.suggestButton.isEnabled)
            sheet.addressField.stringValue = "http://localhost:11434/v1/chat/completions"
            sheet.somethingChanged(nil)
            #expect(sheet.suggestButton.isEnabled)
            var answer: FilingAskSheet.Answer?
            sheet.onDone = { answer = $0 }
            sheet.confirm(nil)
            #expect(answer?.choice == FilingChoice(provider: .ownKey, server: "http://localhost:11434/v1", model: "some-model"))
            #expect(answer?.key == "none")

            // Opened again, the sheet shows that server and that model.
            let setup = FilingSetup.inMemory()
            let given = try #require(answer)
            #expect(given.save(to: setup))
            let again = await makeSheet(setup)
            #expect(again.server == .other && again.addressField.stringValue == "http://localhost:11434/v1" && again.modelText == "some-model")
            #expect(again.suggestButton.isEnabled)
        }

        // MARK: Credit

        @Test func someoneWithoutAKeyIsOfferedCreditFirst() async throws {
            let credit = Credit()
            let sheet = await makeSheet(.inMemory(choice: FilingChoice()), credit: credit)
            #expect(shown(sheet) == [.provider, .credit, .creditModel, .automatic, .limit])
            #expect(sheet.providerControl.selectedSegment == 0)
            #expect(sheet.creditValue.stringValue == "None yet")
            #expect(sheet.creditButtons.arrangedSubviews.compactMap { ($0 as? NSButton)?.title } == ["Add $5", "Add $10", "Add $20"])
            #expect(sheet.creditModelPopup.itemTitles == ["Most accurate", "Cheaper (a made-up note)"])
            #expect(!sheet.suggestButton.isEnabled && sheet.statusLabel.stringValue.isEmpty)

            // The other way is one click away, and back.
            sheet.providerControl.selectedSegment = 1
            sheet.somethingChanged(nil)
            #expect(shown(sheet) == [.provider, .server, .key, .ownModel, .automatic, .limit])
            sheet.providerControl.selectedSegment = 0
            sheet.somethingChanged(nil)
            #expect(shown(sheet) == [.provider, .credit, .creditModel, .automatic, .limit])
        }

        @Test func buyingOpensThePageToPayOnAndTheCreditShowsWhenThePaymentIsThrough() async throws {
            let credit = Credit()
            var opened: [URL] = []
            let sheet = await makeSheet(.inMemory(choice: FilingChoice()), credit: credit) { opened.append($0) }
            let ten = try #require(sheet.creditButtons.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.tag == 1000 })
            sheet.addCredit(ten)
            // One purchase at a time: the buttons wait, and a second press does nothing.
            #expect(!ten.isEnabled && sheet.statusLabel.stringValue == "Opening the page to pay on…")
            sheet.addCredit(ten)
            await sheet.buying?.value
            #expect(credit.bought == [1000])
            #expect(opened.map(\.absoluteString) == ["https://pay.example/c/1000"])
            #expect(sheet.statusLabel.stringValue == "Pay in your browser. The credit shows here when the payment is through.")
            #expect(ten.isEnabled && !sheet.suggestButton.isEnabled)

            // The payment is on its way, then through.
            credit.account = Credit.holding(left: 0, bought: 1000, pending: true, key: nil)
            let onItsWay = await HiddenWindows.waitUntil { sheet.creditValue.stringValue == "$0 left (more on its way)" }
            #expect(onItsWay && !sheet.suggestButton.isEnabled)
            credit.account = Credit.holding(left: 1000, bought: 1000)
            await sheet.looking?.value
            #expect(sheet.creditValue.stringValue == "$10 left" && sheet.statusLabel.stringValue == "Credit added.")
            #expect(sheet.suggestButton.isEnabled)
            // The looking has stopped.
            let looks = credit.looks
            try await Task.sleep(for: .milliseconds(120))
            #expect(credit.looks == looks)

            var answer: FilingAskSheet.Answer?
            sheet.onDone = { answer = $0 }
            sheet.creditModelPopup.selectItem(at: 1)
            sheet.confirm(nil)
            #expect(answer?.choice.provider == .credit && answer?.choice.creditModel == "openai/gpt-6-luna" && answer?.key == nil)
        }

        @Test func comingBackToTheAppLooksAtTheCreditAtOnce() async throws {
            let credit = Credit()
            // A look only every minute: what shows the payment here is the coming back.
            let center = NotificationCenter()
            let sheet = FilingAskSheet(setup: .inMemory(choice: FilingChoice()), credit: credit.desk, looseCount: 3, pollEvery: .seconds(60),
                                       notifications: center)
            sheet.loadViewIfNeeded()
            await sheet.creditWork?.value
            let five = try #require(sheet.creditButtons.arrangedSubviews.compactMap { $0 as? NSButton }.first)
            sheet.addCredit(five)
            await sheet.buying?.value
            credit.account = Credit.holding(left: 500, bought: 500)
            center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
            let arrived = await HiddenWindows.waitUntil { sheet.creditValue.stringValue == "$5 left" }
            #expect(arrived && sheet.statusLabel.stringValue == "Credit added." && sheet.suggestButton.isEnabled)
            #expect(sheet.awaitingMoreThan == nil)
            // Closed, the sheet looks no more.
            sheet.cancel(nil)
            let looks = credit.looks
            center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
            try await Task.sleep(for: .milliseconds(100))
            #expect(credit.looks == looks)
        }

        @Test func theCreditLeftSaysWhetherARunCanStart() async throws {
            let credit = Credit()
            credit.account = Credit.holding(left: 412, bought: 500)
            let some = await makeSheet(.inMemory(choice: FilingChoice()), credit: credit)
            #expect(some.creditValue.stringValue == "$4.12 left" && some.suggestButton.isEnabled)

            credit.account = Credit.holding(left: 0, bought: 500)
            let spent = await makeSheet(.inMemory(choice: FilingChoice()), credit: credit)
            #expect(spent.creditValue.stringValue == "$0 left" && !spent.suggestButton.isEnabled)

            credit.account = Credit.holding(left: 305, bought: 500, disabled: true)
            let held = await makeSheet(.inMemory(choice: FilingChoice()), credit: credit)
            #expect(held.creditValue.stringValue == "On hold" && !held.suggestButton.isEnabled)

            #expect(FilingAskSheet.dollars(5) == "$0.05" && FilingAskSheet.dollars(1250) == "$12.50" && FilingAskSheet.dollars(2000) == "$20")
        }

        @Test func whenTheCreditServiceDoesNotAnswerAKeyFromBeforeStillAsks() async throws {
            let credit = Credit()
            credit.fails = true
            let before = FilingSetup.inMemory(choice: FilingChoice(), creditAccount: "xc_made_up", creditKey: "sk-made-up-credit", offer: Self.offer)
            let known = await makeSheet(before, credit: credit)
            #expect(known.creditValue.stringValue == "Could not be checked" && known.suggestButton.isEnabled)
            // What was offered last time is still shown.
            #expect(known.creditModelPopup.numberOfItems == 2 && known.creditButtons.arrangedSubviews.count == 3)

            // Someone who never bought credit is shown the way that works: a key of their own.
            let new = await makeSheet(.inMemory(choice: FilingChoice()), credit: credit)
            #expect(new.providerControl.selectedSegment == 1 && shown(new) == [.provider, .server, .key, .ownModel, .automatic, .limit])
            #expect(new.creditValue.stringValue == "Not available right now" && !new.suggestButton.isEnabled)
            #expect(new.creditButtons.arrangedSubviews.isEmpty)
            new.keyField.stringValue = "sk-new"
            new.somethingChanged(nil)
            #expect(new.suggestButton.isEnabled)
        }

        @Test func whereCreditIsNotOpenYetTheSheetOpensOnAKeyOfOnesOwn() async throws {
            let credit = Credit()
            credit.closed = true
            let sheet = await makeSheet(.inMemory(choice: FilingChoice()), credit: credit)
            #expect(sheet.creditState == .notOpen)
            #expect(sheet.providerControl.selectedSegment == 1 && shown(sheet) == [.provider, .server, .key, .ownModel, .automatic, .limit])
            // Credit is still there to look at, and says why it cannot be used; with no models known, none are offered.
            sheet.providerControl.selectedSegment = 0
            sheet.somethingChanged(nil)
            #expect(shown(sheet) == [.provider, .credit, .automatic, .limit])
            #expect(sheet.creditValue.stringValue == "Not available yet" && sheet.creditButtons.arrangedSubviews.isEmpty)
            #expect(!sheet.suggestButton.isEnabled)

            // The day it opens, the same sheet shows credit first, and from then on at once (what is on offer is kept).
            credit.closed = false
            let setup = FilingSetup.inMemory(choice: FilingChoice())
            let opened = FilingAskSheet(setup: setup, credit: credit.desk, looseCount: 3, notifications: NotificationCenter())
            opened.loadViewIfNeeded()
            #expect(opened.providerControl.selectedSegment == 1 && opened.creditValue.stringValue == "Checking…")
            await opened.creditWork?.value
            #expect(opened.providerControl.selectedSegment == 0 && opened.creditValue.stringValue == "None yet")
            setup.saveOffer(Self.offer)
            let later = FilingAskSheet(setup: setup, credit: credit.desk, looseCount: 3, notifications: NotificationCenter())
            later.loadViewIfNeeded()
            #expect(later.providerControl.selectedSegment == 0)
            await later.creditWork?.value
        }

        @Test func aSheetThePersonHasTouchedKeepsItsWayOfPaying() async throws {
            // A key typed before the credit service has answered: its answer does not take the field away.
            let credit = Credit()
            let early = FilingAskSheet(setup: .inMemory(choice: FilingChoice()), credit: credit.desk, looseCount: 3, notifications: NotificationCenter())
            early.loadViewIfNeeded()
            #expect(early.providerControl.selectedSegment == 1)
            early.keyField.stringValue = "sk-typed-early"
            early.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: early.keyField))
            await early.creditWork?.value
            #expect(early.creditState == .known && early.providerControl.selectedSegment == 1 && early.suggestButton.isEnabled)

            // Someone set up with a key of their own stays there though credit is on offer.
            let own = await makeSheet(.inMemory(key: "sk-kept", choice: FilingChoice(provider: .ownKey)), credit: credit)
            #expect(own.providerControl.selectedSegment == 1 && own.suggestButton.isEnabled)

            // A connection lost while a first payment is awaited does not take the buyer off the credit they are buying.
            let buying = await makeSheet(.inMemory(choice: FilingChoice()), credit: credit)
            #expect(buying.providerControl.selectedSegment == 0)
            credit.fails = true
            await buying.loadCredit()
            #expect(buying.creditState == .unreachable && buying.providerControl.selectedSegment == 0)
        }

        @Test func aPurchaseThatCannotStartSaysWhy() async throws {
            let credit = Credit()
            var opened: [URL] = []
            let sheet = await makeSheet(.inMemory(choice: FilingChoice()), credit: credit) { opened.append($0) }
            credit.fails = true
            let five = try #require(sheet.creditButtons.arrangedSubviews.compactMap { $0 as? NSButton }.first)
            sheet.addCredit(five)
            await sheet.buying?.value
            #expect(sheet.statusLabel.stringValue == "The page to pay on could not be opened: Too many requests. Try again later.")
            #expect(opened.isEmpty && sheet.looking == nil && five.isEnabled)
        }

        // MARK: What the sheet sets up

        @Test func whatIsSetUpNamesTheServerTheKeyAndTheModel() {
            // A key of one's own, for OpenAI: asked at the price that model is charged at.
            let own = FilingSetup.inMemory(key: "sk-own", choice: FilingChoice(provider: .ownKey))
            #expect(own.service() == FilingService(server: FilingService.openAI, key: "sk-own", model: "gpt-6.2-sol",
                                                   price: FilingPrice.listed(for: "gpt-6.2-sol")))
            #expect(own.service()?.price != nil)
            // Another server and a model whose price nobody knows.
            let local = FilingSetup.inMemory(key: "none", choice: FilingChoice(provider: .ownKey, server: "http://localhost:11434/v1", model: " some-model "))
            #expect(local.service() == FilingService(server: URL(string: "http://localhost:11434/v1")!, key: "none", model: "some-model", price: nil))
            // Not ready: no key, no model, or no address worth the name.
            #expect(FilingSetup.inMemory(choice: FilingChoice(provider: .ownKey)).service() == nil)
            #expect(FilingSetup.inMemory(key: "k", choice: FilingChoice(provider: .ownKey, model: " ")).service() == nil)
            #expect(FilingSetup.inMemory(key: "k", choice: FilingChoice(provider: .ownKey, server: "http://models.example/v1")).service() == nil)

            // Credit: the server and the model are the credit service's, the price is what the user pays.
            let credit = FilingSetup.inMemory(key: "sk-own", choice: FilingChoice(provider: .credit, creditModel: "openai/gpt-6-luna"),
                                              creditKey: "sk-made-up-credit", offer: Self.offer)
            let service = credit.service()
            #expect(service?.server == Self.offer.server && service?.key == "sk-made-up-credit" && service?.model == "openai/gpt-6-luna")
            #expect(service?.onCredit == true && own.service()?.onCredit == false)
            #expect(abs((service?.price?.input ?? 0) - 0.15) < 1e-9 && abs((service?.price?.output ?? 0) - 0.75) < 1e-9)
            // A model no longer offered: the first one that is.
            credit.saveChoice(FilingChoice(provider: .credit, creditModel: "gone"))
            #expect(credit.service()?.model == "openai/gpt-6.2-sol" && credit.service()?.price?.input == 3.0)
            // Credit never bought: nothing to ask with, whatever key of one's own is kept.
            #expect(FilingSetup.inMemory(key: "sk-own", choice: FilingChoice(provider: .credit), offer: Self.offer).service() == nil)
            // What the credit service says a request to its model carries goes with it; a key of one's own carries nothing more.
            #expect(service?.request == nil && own.service()?.request == nil)
            var telling = Self.offer
            telling.models[1].request = #"{"provider":{"data_collection":"deny"}}"#
            let told = FilingSetup.inMemory(choice: FilingChoice(provider: .credit, creditModel: "openai/gpt-6-luna"), creditKey: "sk-made-up-credit", offer: telling)
            #expect(told.service()?.request == #"{"provider":{"data_collection":"deny"}}"# && told.service()?.model == "openai/gpt-6-luna")
        }

        @Test func anAnswerIsKeptWholeOrNotAtAll() {
            let setup = FilingSetup.inMemory(key: "sk-old", choice: FilingChoice(provider: .ownKey), automatic: false)
            let answer = FilingAskSheet.Answer(choice: FilingChoice(provider: .ownKey, server: "https://openrouter.ai/api/v1", model: "openai/gpt-6-luna"),
                                               key: "sk-new", automatic: true)
            #expect(answer.save(to: setup))
            #expect(setup.secret(.ownKey) == "sk-new" && setup.choice() == answer.choice && setup.automatic())
            // No key typed: the kept one stays.
            #expect(FilingAskSheet.Answer(choice: FilingChoice(provider: .credit), key: nil, automatic: false).save(to: setup))
            #expect(setup.secret(.ownKey) == "sk-new" && setup.choice().provider == .credit && !setup.automatic())

            // The Keychain refuses: nothing changes.
            var refusing = FilingSetup.inMemory(choice: FilingChoice(provider: .credit))
            refusing.saveSecret = { _, _ in false }
            #expect(!answer.save(to: refusing))
            #expect(refusing.choice() == FilingChoice(provider: .credit) && !refusing.automatic())
        }

        /// The credit service, answering from a list.
        nonisolated final class Service: URLProtocol {
            nonisolated(unsafe) static var replies: [(Int, String)] = []
            nonisolated(unsafe) static var asked: [URLRequest] = []

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                Self.asked.append(request)
                let (status, body) = Self.replies.isEmpty ? (500, "{}") : Self.replies.removeFirst()
                let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(body.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }

        @Test func theCreditServicesAnswersAreKeptAsTheyCome() async throws {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [Service.self]
            let client = FilingCreditClient(service: URL(string: "https://credit.example")!, session: URLSession(configuration: configuration))
            let offer = #""server":"https://openrouter.ai/api/v1","factor":1.5,"top_ups":[500,1000,2000],"models":["#
                + #"{"id":"openai/gpt-6.2-sol","name":"Most accurate","about":"about 30¢ per 100 files","input":2.0,"cached":0.1,"output":10.0}]"#
            let account = #"{"credit":{"left_cents":500,"bought_cents":500},"pending":false,"disabled":false,"key":"sk-made-up-credit","# + offer + "}"
            Service.asked = []
            Service.replies = [(200, #"{"url":"https://pay.example/c/cs_1","account":"xc_made_up"}"#), (200, account),
                               (200, #"{"url":"https://pay.example/c/cs_2"}"#)]

            // Nothing bought yet: no account to read, and the service is not even asked.
            let setup = FilingSetup.inMemory(choice: FilingChoice())
            let desk = FilingCreditDesk.live(client: client, setup: setup)
            let none = try await desk.account()
            #expect(none == nil && Service.asked.isEmpty)
            // The first purchase brings the account's token, kept before the page is handed out.
            let firstPage = try await desk.buy(500)
            #expect(firstPage.absoluteString == "https://pay.example/c/cs_1")
            #expect(setup.secret(.creditAccount) == "xc_made_up" && setup.service() == nil)
            // A look brings the key and what is offered: from then on a run needs nothing from the service.
            let looked = try await desk.account()
            let found = try #require(looked)
            #expect(found.leftCents == 500)
            #expect(Service.asked[1].value(forHTTPHeaderField: "Authorization") == "Bearer xc_made_up")
            #expect(setup.secret(.creditKey) == "sk-made-up-credit" && setup.offer()?.topUps == [500, 1000, 2000])
            // Credit was bought a moment ago (the purchase above): a run now waits for it to arrive.
            #expect(setup.service() == FilingService(server: URL(string: "https://openrouter.ai/api/v1")!, key: "sk-made-up-credit",
                                                     model: "openai/gpt-6.2-sol", price: FilingPrice(input: 3.0, cached: 0.1 * 1.5, output: 15.0), onCredit: true,
                                                     awaitsCredit: true))
            // Ten minutes after the purchase was started there is nothing to wait for any more: "no credit" is told at once.
            let bought = try #require(setup.purchaseAt())
            #expect(abs(bought.timeIntervalSinceNow) < 60)
            #expect(setup.service(now: bought.addingTimeInterval(9 * 60))?.awaitsCredit == true)
            #expect(setup.service(now: bought.addingTimeInterval(11 * 60))?.awaitsCredit == false)
            #expect(setup.service(quietly: true, now: bought.addingTimeInterval(60))?.awaitsCredit == true)
            // A clock set back since: not waited for.
            #expect(setup.service(now: bought.addingTimeInterval(-3600))?.awaitsCredit == false)
            // A later purchase names the same account.
            let secondPage = try await desk.buy(1000)
            #expect(secondPage.absoluteString == "https://pay.example/c/cs_2")
            #expect(Service.asked[2].value(forHTTPHeaderField: "Authorization") == "Bearer xc_made_up")

            // Credit never bought on this Mac, or long ago: no waiting.
            let old = FilingSetup.inMemory(choice: FilingChoice(), creditAccount: "xc_made_up", creditKey: "sk-made-up-credit", offer: Self.offer)
            #expect(old.purchaseAt() == nil && old.service()?.awaitsCredit == false && old.service()?.onCredit == true)

            // When the Keychain will not keep a new account, no page to pay on is handed out.
            Service.replies = [(200, #"{"url":"https://pay.example/c/cs_3","account":"xc_another"}"#)]
            var refusing = FilingSetup.inMemory(choice: FilingChoice())
            refusing.saveSecret = { _, _ in false }
            let unkept = FilingCreditDesk.live(client: client, setup: refusing)
            await #expect(throws: FilingCreditDesk.Failure.self) { _ = try await unkept.buy(500) }
            #expect(refusing.secret(.creditAccount) == nil && refusing.purchaseAt() == nil)
        }

        /// What a setup was asked, in order.
        nonisolated final class Noted: @unchecked Sendable {
            // The lock guards `list`.
            private var list: [String] = []
            private let lock = NSLock()
            func note(_ what: String) { lock.lock(); list.append(what); lock.unlock() }
            var all: [String] { lock.lock(); defer { lock.unlock() }; return list }
            func count(_ prefix: String) -> Int { all.filter { $0.hasPrefix(prefix) }.count }
        }

        /// A setup whose every question about a secret is noted. `quiet`: what a quiet read gives (nil: the
        /// Keychain would have to ask).
        private func noting(_ setup: FilingSetup, quiet: @escaping @Sendable (FilingKeychain.Item) -> String? = { _ in nil }) -> (FilingSetup, Noted) {
            let asked = Noted()
            var noted = setup
            let plain = setup.secret
            noted.secret = { asked.note("read \($0.rawValue)"); return plain($0) }
            noted.quietSecret = { asked.note("quiet \($0.rawValue)"); return quiet($0) }
            noted.has = { asked.note("has \($0.rawValue)"); return plain($0) != nil }
            noted.askAgain = { asked.note("again") }
            return (noted, asked)
        }

        @Test func openingTheSheetAsksForAKeyOnlyWhereTheKeychainWouldNotGiveItQuietly() async throws {
            // The usual case, a key this copy saved: the sheet knows it is kept and can start without a read that
            // could bring up the dialog.
            let (kept, quietly) = noting(.inMemory(key: "sk-kept", choice: FilingChoice(provider: .ownKey), creditKey: "sk-made-up-credit"),
                                         quiet: { $0 == .ownKey ? "sk-kept" : nil })
            let sheet = await makeSheet(kept)
            #expect(sheet.suggestButton.isEnabled && sheet.keyField.placeholderString?.isEmpty == false)
            #expect(quietly.count("read") == 0 && quietly.all.filter { $0.hasPrefix("quiet") } == ["quiet Own key"] && quietly.count("has") >= 2)
            // Opening it is the person's doing: a secret they refused may be asked about again.
            #expect(quietly.all.first == "again")

            // A key another copy saved, which the Keychain gives only after asking: asked for once, now, though
            // there is no loose file to press Suggest Places for. Only the key that is set up, and only once.
            let (foreign, asked) = noting(.inMemory(key: "sk-kept", choice: FilingChoice(provider: .ownKey), creditKey: "sk-made-up-credit"))
            let waiting = await makeSheet(foreign, looseCount: 0)
            #expect(!waiting.suggestButton.isEnabled)
            #expect(asked.all.filter { $0.hasPrefix("read") } == ["read Own key"])
            waiting.askForWaitingKey()
            #expect(asked.count("read") == 1)
            // No key kept: nothing to ask for.
            let (empty, nothing) = noting(.inMemory(choice: FilingChoice(provider: .ownKey)))
            _ = await makeSheet(empty)
            #expect(nothing.count("read") == 0 && nothing.count("quiet") == 0)

            // With credit the look at the account comes first; the key is asked for after it, where still needed,
            // and not again at the looks that follow.
            let credit = Credit()
            let (onCredit, creditAsked) = noting(.inMemory(choice: FilingChoice(provider: .credit), creditAccount: "xc_made_up", creditKey: "sk-made-up-credit",
                                                           offer: Self.offer))
            let paying = await makeSheet(onCredit, credit: credit)
            #expect(creditAsked.all.filter { $0.hasPrefix("read") } == ["read Credit key"])
            await paying.loadCredit()
            #expect(creditAsked.count("read") == 1)
        }

        @Test func aRunNobodyAskedForNeverAsksTheKeychain() {
            let (setup, asked) = noting(.inMemory(key: "sk-kept", choice: FilingChoice(provider: .ownKey), creditKey: "sk-made-up-credit"))
            // A run Explorer starts by itself takes the key only where the Keychain gives it without asking.
            #expect(setup.service(quietly: true) == nil)
            #expect(asked.all == ["quiet Own key"])
            // The person's own run asks for the one key it needs.
            #expect(setup.service()?.key == "sk-kept")
            #expect(asked.all.filter { $0.hasPrefix("read") } == ["read Own key"])
            // Where nothing could be done with a key, it is not asked for at all.
            let (unready, unasked) = noting(.inMemory(key: "sk-kept", choice: FilingChoice(provider: .ownKey, model: " ")))
            #expect(unready.service() == nil && unready.service(quietly: true) == nil && unasked.all.isEmpty)
            let (unbought, never) = noting(.inMemory(choice: FilingChoice(provider: .credit), creditKey: "sk-made-up-credit"))
            #expect(unbought.service() == nil && never.all.isEmpty)
            // A quiet read that has the key serves the run.
            let (known, _) = noting(.inMemory(key: "sk-kept", choice: FilingChoice(provider: .ownKey)), quiet: { _ in "sk-kept" })
            #expect(known.service(quietly: true)?.key == "sk-kept")
        }

        @Test func aCreditAccountTheKeychainRefusedIsNotTakenForNoCredit() async throws {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [Service.self]
            let client = FilingCreditClient(service: URL(string: "https://credit.example")!, session: URLSession(configuration: configuration))
            Service.asked = []
            Service.replies = []
            // The account is kept, and the person refused the Keychain's dialog for it.
            var refused = FilingSetup.inMemory(choice: FilingChoice())
            refused.has = { $0 == .creditAccount }
            let desk = FilingCreditDesk.live(client: client, setup: refused)
            await #expect(throws: FilingCreditDesk.Failure.self) { _ = try await desk.account() }
            // Buying now would open a second account and strand the first one's credit: no page, and nothing asked.
            await #expect(throws: FilingCreditDesk.Failure.self) { _ = try await desk.buy(500) }
            #expect(Service.asked.isEmpty && refused.secret(.creditAccount) == nil)
            #expect("\(FilingCreditDesk.Failure.unread)" == "Your Keychain would not give Explorer its credit account")

            // A look compares the kept key quietly: one that cannot be had without asking is kept anew, unasked.
            let offer = #""server":"https://openrouter.ai/api/v1","factor":1.5,"top_ups":[500],"models":["#
                + #"{"id":"maker/small-model","name":"Cheaper","about":"","input":0.3,"cached":0.04,"output":1.0}]"#
            Service.replies = [(200, #"{"credit":{"left_cents":500,"bought_cents":500},"pending":false,"disabled":false,"key":"sk-made-up-credit","# + offer + "}"),
                               (200, #"{"credit":{"left_cents":480,"bought_cents":500},"pending":false,"disabled":false,"key":"sk-made-up-credit","# + offer + "}")]
            let (setup, asked) = noting(.inMemory(choice: FilingChoice(), creditAccount: "xc_made_up", creditKey: "sk-from-another-copy"))
            let looking = FilingCreditDesk.live(client: client, setup: setup)
            let first = try await looking.account()
            #expect(first?.leftCents == 500)
            #expect(asked.all == ["read Credit account", "quiet Credit key"])
            // Kept anew by this copy. A quiet read that has the same key saves nothing.
            #expect(setup.secret(.creditKey) == "sk-made-up-credit")
            var knowing = FilingSetup.inMemory(choice: FilingChoice(), creditAccount: "xc_made_up", creditKey: "sk-made-up-credit")
            let saves = Noted()
            let keep = knowing.saveSecret
            knowing.saveSecret = { saves.note($0.rawValue); return keep($0, $1) }
            let second = try await FilingCreditDesk.live(client: client, setup: knowing).account()
            #expect(second?.leftCents == 480 && saves.all.isEmpty)
        }

        /// A model that answers "leave" for one file, and keeps what it was made from.
        nonisolated final class Model: FilingModel, @unchecked Sendable {
            let name: String
            let price: (input: Double, cached: Double, output: Double)?
            init(_ service: FilingService) {
                name = service.model
                price = service.price.map { ($0.input, $0.cached, $0.output) }
            }
            func answer(_ request: String, schema: Data) async throws -> FilingReply {
                FilingReply(text: #"{"files":[{"file":"Downloads/a.pdf","action":"leave","to":"","reason":"unclear"}]}"#, model: name,
                            inputTokens: 20_000, cachedTokens: 0, outputTokens: 2_000)
            }
        }

        @Test func aRunOnCreditAsksTheCreditServicesServerAndCostsWhatTheUserPays() async throws {
            let world = TestWorld()
            let scratch = try BrowserScratch()
            try scratch.makeFolder("Downloads")
            scratch.makeFile("Downloads/a.pdf", contents: "something")
            var records = FilingRecords.inMemory()
            let setup = FilingSetup.inMemory(choice: FilingChoice(provider: .credit), creditAccount: "xc_made_up", creditKey: "sk-made-up-credit", offer: Self.offer)
            let asked = Asked()
            records.asking = FilingAsking(home: scratch.url, reading: .bytes, runs: FilingRunStore(), setup: setup, model: { service in
                asked.note(service)
                return Model(service)
            })
            world.services.useFiling(records)
            let page = FilingViewController(services: world.services)
            page.loadViewIfNeeded()
            page.startSuggesting()
            await page.suggesting?.value
            #expect(asked.services == [FilingService(server: Self.offer.server, key: "sk-made-up-credit", model: "openai/gpt-6.2-sol",
                                                     price: FilingPrice(input: 3.0, cached: 0.10 * 1.5, output: 15.0), onCredit: true)])
            // 20,000 tokens in and 2,000 out at one and a half times the listed price: 6 + 3 cents.
            #expect(page.bannerLabel.stringValue.contains("openai/gpt-6.2-sol") && page.bannerLabel.stringValue.contains("$0.09"))
        }

        // MARK: Opened for its options

        @Test func openedForItsOptionsTheSheetKeepsAChoiceWithNothingLoose() async throws {
            let sheet = await makeSheet(.inMemory(key: "sk-kept", choice: FilingChoice(provider: .ownKey)), looseCount: 0, purpose: .options)
            #expect(sheet.suggestButton.title == "Done" && sheet.suggestButton.isEnabled && !sheet.canSuggest)
            // Its title, and who sees what is sent; nothing about loose files, since nothing is asked.
            let words = sheet.view.subviews.compactMap { $0 as? NSTextField }.map(\.stringValue)
            #expect(words.contains("Payment and Model") && !words.contains { $0.contains("sees your folder names") })
            #expect(!words.contains { $0.localizedCaseInsensitiveContains("loose") })
            var answer: FilingAskSheet.Answer?
            sheet.onDone = { answer = $0 }
            sheet.ownModelPopup.selectItem(at: 1)
            sheet.somethingChanged(nil)
            sheet.confirm(nil)
            #expect(answer == FilingAskSheet.Answer(choice: FilingChoice(provider: .ownKey, server: "https://api.openai.com/v1", model: "gpt-6-luna"),
                                                    key: nil, automatic: false))
            // No key kept or typed is still a choice that can be kept (the next Suggest Places brings the sheet);
            // another server with no address is not: Done waits, and Cancel is the way out.
            let none = await makeSheet(.inMemory(choice: FilingChoice(provider: .ownKey)), looseCount: 0, purpose: .options)
            #expect(none.suggestButton.isEnabled)
            none.serverPopup.selectItem(at: 2)
            none.serverChanged(nil)
            #expect(!none.suggestButton.isEnabled)
            var cancelled: FilingAskSheet.Answer? = FilingAskSheet.Answer(choice: FilingChoice(), key: nil, automatic: true)
            none.onDone = { cancelled = $0 }
            none.cancel(nil)
            #expect(cancelled == nil)
        }

        @Test func openedForItsOptionsTheSheetStaysOnTheKeyThatIsSetUpWhileCreditIsOnOffer() async throws {
            let credit = Credit()
            let setup = FilingSetup.inMemory(key: "sk-kept", choice: FilingChoice(provider: .ownKey), offer: Self.offer)
            let sheet = await makeSheet(setup, credit: credit, looseCount: 0, purpose: .options)
            #expect(sheet.creditState == .known && sheet.provider == .ownKey && sheet.suggestButton.isEnabled)
            // Later looks move nothing either.
            await sheet.loadCredit()
            #expect(sheet.provider == .ownKey && sheet.providerControl.selectedSegment == 1)
        }

        @Test func openedForItsOptionsWithCreditUsedUpMoreCanBeBoughtWithNothingLoose() async throws {
            let credit = Credit()
            credit.account = Credit.holding(left: 0, bought: 500)
            var opened: [URL] = []
            let setup = FilingSetup.inMemory(choice: FilingChoice(provider: .credit), creditAccount: "xc_made_up", creditKey: "sk-made-up-credit",
                                             offer: Self.offer)
            let sheet = await makeSheet(setup, credit: credit, looseCount: 0, purpose: .options) { opened.append($0) }
            // Done is there though nothing is left: the box and the limit must stay changeable.
            #expect(sheet.provider == .credit && sheet.creditValue.stringValue == "$0 left" && sheet.suggestButton.isEnabled)
            let five = try #require(sheet.creditButtons.arrangedSubviews.compactMap { $0 as? NSButton }.first)
            #expect(five.title == "Add $5" && five.isEnabled)
            sheet.addCredit(five)
            await sheet.buying?.value
            #expect(credit.bought == [500] && opened.map(\.absoluteString) == ["https://pay.example/c/500"])
            credit.account = Credit.holding(left: 500, bought: 1000)
            await sheet.looking?.value
            #expect(sheet.creditValue.stringValue == "$5 left" && sheet.suggestButton.isEnabled)
            var answer: FilingAskSheet.Answer?
            sheet.onDone = { answer = $0 }
            sheet.confirm(nil)
            #expect(answer?.choice.provider == .credit)
        }

        @Test func withCreditUsedUpAutomaticSuggestionsCanStillBeSwitchedOff() async throws {
            let credit = Credit()
            credit.account = Credit.holding(left: 0, bought: 500)
            let setup = FilingSetup.inMemory(choice: FilingChoice(provider: .credit), automatic: true, creditAccount: "xc_made_up",
                                             creditKey: "sk-made-up-credit", offer: Self.offer)
            let sheet = await makeSheet(setup, credit: credit, looseCount: 0, purpose: .options)
            var answer: FilingAskSheet.Answer?
            sheet.onDone = { answer = $0 }
            sheet.automaticBox.state = .off
            // The limit stays open to change: it is for every run, not only the automatic ones.
            #expect(sheet.suggestButton.isEnabled && sheet.limitPopup.isEnabled)
            sheet.confirm(nil)
            #expect(answer?.automatic == false && answer?.choice.provider == .credit && answer?.limit == nil)
        }

        @Test func theLimitAndTheMonthsSpendAreInTheSheetAndTheRunsOnlyInItsOptions() async throws {
            let setup = FilingSetup.inMemory(key: "sk-kept", choice: FilingChoice(provider: .ownKey), automatic: true)
            var shownRuns = 0
            func sheet(_ purpose: FilingAskSheet.Purpose) -> FilingAskSheet {
                let made = FilingAskSheet(setup: setup, credit: nil, looseCount: 3, purpose: purpose, limit: 5,
                                          spent: 0.42, showRuns: { shownRuns += 1 },
                                          notifications: NotificationCenter())
                made.loadViewIfNeeded()
                return made
            }
            // Opened for its options: the limit with what was spent beside it, and Show Filing Runs.
            let options = sheet(.options)
            #expect(shown(options).contains(.limit) && options.limitPopup.titleOfSelectedItem == "$5 a Month")
            #expect(options.spentLabel.stringValue == "$0.42" && options.isShown(.spent))
            #expect(!options.runsButton.isHidden && options.runsButton.title == "Show Filing Runs")
            #expect(FilingAskSheet.spentText(0) == "Nothing spent")
            // In sections: the box first, on its own; then how it is paid for, the model, and the limit with the
            // month's spend, a line above each.
            #expect(options.isLineShown(above: 1) && options.isLineShown(above: 2) && options.isLineShown(above: 3))
            options.view.layoutSubtreeIfNeeded()
            func top(_ view: NSView) -> CGFloat { view.convert(view.bounds, to: options.view).maxY }
            #expect(top(options.automaticBox) > top(options.serverPopup) && top(options.serverPopup) > top(options.ownModelPopup))
            #expect(top(options.ownModelPopup) > top(options.limitPopup) && top(options.limitPopup) > top(options.spentLabel))
            // The box and the limit do not depend on each other.
            options.automaticBox.state = .off
            options.render()
            #expect(options.limitPopup.isEnabled)
            // A limit that is none of the listed amounts has a row of its own, in its place among them, and Done
            // with nothing touched leaves it alone (it was shown as $10, and Done made it $10).
            let odd = FilingAskSheet(setup: setup, credit: nil, looseCount: 3, purpose: .options, limit: 15, spent: 0.42, showRuns: {},
                                     notifications: NotificationCenter())
            odd.loadViewIfNeeded()
            #expect(odd.limitPopup.itemTitles == ["$2 a Month", "$5 a Month", "$10 a Month", "$15 a Month", "$20 a Month", "$50 a Month", "No Limit"])
            #expect(odd.limitPopup.titleOfSelectedItem == "$15 a Month")
            var oddAnswers: [FilingAskSheet.Answer?] = []
            odd.onDone = { oddAnswers.append($0) }
            odd.confirm(nil)
            #expect(oddAnswers.count == 1 && oddAnswers.first??.limit == nil)
            // A limit left as it was is not in the answer; a limit changed is.
            var answers: [FilingAskSheet.Answer?] = []
            options.onDone = { answers.append($0) }
            options.confirm(nil)
            #expect(answers.count == 1 && answers[0] != nil && answers[0]?.limit == nil)
            let changed = sheet(.options)
            changed.onDone = { answers.append($0) }
            changed.limitPopup.selectItem(withTitle: "No Limit")
            changed.runsClicked(nil)
            #expect(answers.count == 2 && answers[1]?.limit == 0 && shownRuns == 1)

            // Before a run (nothing set up yet): the box and the limit, but nothing spent and no runs to show.
            let first = sheet(.run)
            #expect(shown(first).contains(.limit) && !first.isShown(.spent) && first.isLineShown(above: 3))
        }

        nonisolated final class Asked: @unchecked Sendable {
            // The lock guards the list.
            private let lock = NSLock()
            private var kept: [FilingService] = []
            var services: [FilingService] { lock.lock(); defer { lock.unlock() }; return kept }
            func note(_ service: FilingService) { lock.lock(); kept.append(service); lock.unlock() }
        }
    }
}
