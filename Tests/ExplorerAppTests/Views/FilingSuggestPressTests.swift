import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// Suggest Places pressed: with a way of paying set up it asks at once, with no sheet; the sheet comes first only
/// while none is, and it is also the options menu's Payment and Model…, which keeps what is chosen and asks
/// nothing. A scratch home, a stand-in model, records in memory; windows out of sight where a sheet is needed.
extension UITests {
    @Suite struct FilingSuggestPressTests {
        /// Answers "leave it where it is" for every loose item it is asked about, and counts the requests.
        nonisolated final class LeavingModel: FilingModel, @unchecked Sendable {
            let name = "gpt-6.2-sol"
            let price: (input: Double, cached: Double, output: Double)? = (2.0, 0.1, 10.0)
            /// What each request is said to have taken in: at $2 a million, 2,000 make 0.4¢.
            let inputTokens: Int
            init(inputTokens: Int = 2_000) { self.inputTokens = inputTokens }
            // The lock guards `count`.
            private let lock = NSLock()
            private var count = 0
            var asked: Int { lock.lock(); defer { lock.unlock() }; return count }
            private func countOne() { lock.lock(); count += 1; lock.unlock() }

            func answer(_ request: String, schema: Data) async throws -> FilingReply {
                countOne()
                let asked = request.range(of: "LOOSE FILES\n").map { request[$0.upperBound...].split(separator: "\n").filter { !$0.hasPrefix(" ") }.map(String.init) } ?? []
                let files = asked.filter { !$0.isEmpty && !$0.hasSuffix(":") }.map { ["file": $0, "action": "leave", "to": "", "reason": "Unclear"] }
                let text = String(decoding: try JSONSerialization.data(withJSONObject: ["files": files]), as: UTF8.self)
                return FilingReply(text: text, model: name, inputTokens: inputTokens, cachedTokens: 0, outputTokens: 200)
            }
        }

        /// Answers a move into Documents/Recipes for every loose item it is asked about, and keeps each request.
        nonisolated final class RecordingModel: FilingModel, @unchecked Sendable {
            let name = "gpt-6.2-sol"
            let price: (input: Double, cached: Double, output: Double)? = (2.0, 0.1, 10.0)
            // The lock guards `kept`.
            private let lock = NSLock()
            private var kept: [String] = []
            var requests: [String] { lock.lock(); defer { lock.unlock() }; return kept }
            private func keep(_ request: String) { lock.lock(); kept.append(request); lock.unlock() }

            func answer(_ request: String, schema: Data) async throws -> FilingReply {
                keep(request)
                let asked = request.range(of: "LOOSE FILES\n").map { request[$0.upperBound...].split(separator: "\n").filter { !$0.hasPrefix(" ") }.map(String.init) } ?? []
                let files = asked.filter { !$0.isEmpty && !$0.hasSuffix(":") }.map { ["file": $0, "action": "move", "to": "Documents/Recipes", "reason": "A recipe"] }
                let text = String(decoding: try JSONSerialization.data(withJSONObject: ["files": files]), as: UTF8.self)
                return FilingReply(text: text, model: name, inputTokens: 2_000, cachedTokens: 0, outputTokens: 200)
            }
        }

        private func records(_ home: BrowserScratch, setup: FilingSetup, model: any FilingModel) -> FilingRecords {
            var records = FilingRecords.inMemory()
            records.asking = FilingAsking(home: home.url, reading: .bytes, runs: FilingRunStore(), setup: setup, model: { _ in model })
            records.asking!.money = .inMemory(limit: 0)
            return records
        }

        /// The Filing page in a window out of sight, as a sheet needs one. The window's controller is kept for the
        /// test's length (nothing else holds it, as the app's window manager does).
        private func pageInAWindow(_ world: TestWorld, home: BrowserScratch) async throws -> (FilingViewController, NSWindow) {
            world.windows.parksWindows = true
            let controller = BrowserWindowController(services: world.services, location: .filing, places: SystemPlaces(home: home.url))
            Self.controllers.append(controller)
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay)
            let page = try #require(controller.content as? FilingViewController)
            await page.loading?.value
            return (page, window)
        }

        /// The controllers of the windows made by `pageInAWindow`.
        @MainActor private static var controllers: [BrowserWindowController] = []

        @Test func aPressWithAWayOfPayingSetUpAsksAtOnce() async throws {
            let home = try BrowserScratch()
            try home.makeFolder("Downloads")
            home.makeFile("Downloads/notes.txt", contents: "some notes")
            let model = LeavingModel()
            let world = TestWorld()
            world.services.useFiling(records(home, setup: .inMemory(key: "sk-test"), model: model))
            let page = FilingViewController(services: world.services)
            page.loadViewIfNeeded()
            page.render()
            // No dots: nothing more is asked before the run.
            #expect(page.suggestButton.title == "Suggest Places")

            // What was said before goes as the run starts: a line with a button is in the banner, one without is
            // the note at the end of the line under the switch.
            page.showBannerMessage("Filed 2 items.", action: .showRecord)
            #expect(!page.banner.isHidden && page.noteLabel.stringValue.isEmpty)
            page.showBannerMessage("Only files and folders can be dropped here.")
            #expect(page.banner.isHidden && page.noteLabel.stringValue == "Only files and folders can be dropped here.")
            page.suggestClicked(nil)
            #expect(!page.progressBar.isHidden && !page.stopButton.isHidden && !page.suggestButton.isEnabled)
            #expect(page.banner.isHidden && page.noteLabel.stringValue.isEmpty)
            #expect(page.messageLabel.stringValue == FilingViewController.Wording.nothingToReview)
            await page.suggesting?.value
            #expect(model.asked >= 1)
            #expect(page.proposals.map(\.itemURL.lastPathComponent) == ["notes.txt"])
            #expect(page.bannerLabel.stringValue.hasPrefix("Suggested places for 0 of 1 file"))
        }

        /// Suggest Another Place, on a row of what stays where it is: that one item is asked about again, the request
        /// saying it is wanted elsewhere and naming the folder turned down for it, and the new suggestion takes the
        /// row's place. A row of something that goes somewhere has no such button.
        @Test func suggestAnotherPlaceAsksAgainAboutThatItemOnly() async throws {
            let home = try BrowserScratch()
            try home.makeFolder("Downloads")
            try home.makeFolder("Documents/Old")
            let bread = home.makeFile("Downloads/banana bread.txt", contents: "Banana bread: three bananas, flour, sugar")
            let notes = home.makeFile("Downloads/notes.txt", contents: "some notes")
            let model = RecordingModel()
            let world = TestWorld()
            let made = records(home, setup: .inMemory(key: "sk-test"), model: model)
            world.services.useFiling(made)
            let old = home.url.appendingPathComponent("Documents/Old", isDirectory: true)
            let documents = home.url.appendingPathComponent("Documents", isDirectory: true)
            // Old was suggested for the bread and left unticked; then it was left where it is.
            let first = await made.proposals.add([Proposal(by: "test model", item: bread, action: .move, to: old, reason: "old things")])
            await made.proposals.mark([first[0].id], ticked: false)
            _ = await made.proposals.add([Proposal(by: "test model", item: bread, action: .leave, reason: "No recipe folder"),
                                          Proposal(by: "test model", item: notes, action: .move, to: documents, reason: "notes")])
            let page = FilingViewController(services: world.services)
            page.loadViewIfNeeded()
            page.show(.filing, selecting: [])
            await page.loading?.value
            page.setShowsLeft(true)

            func again(_ name: String) throws -> NSButton? {
                let row = try #require(page.reviewRows.firstIndex { row in
                    if case .proposal(let id) = row { return page.proposal(id)?.itemURL.lastPathComponent == name }
                    return false
                })
                let column = try #require(page.reviewTable.tableColumns.last)
                let cell = try #require(page.tableView(page.reviewTable, viewFor: column, row: row))
                let buttons = cell.subviews.compactMap { $0 as? NSButton }
                #expect(buttons.contains { $0.toolTip == "Move to Trash" })
                return buttons.first { $0.toolTip == FilingViewController.Wording.anotherPlace }
            }
            #expect(try again("notes.txt") == nil)
            let button = try #require(try again("banana bread.txt"))
            #expect(button.accessibilityLabel() == "Suggest Another Place" && button.title.isEmpty)

            button.performClick(nil)
            await page.askingAgain?.value
            await page.suggesting?.value
            await made.asking?.runner.finishing?.value
            #expect(model.requests.count == 1)
            let request = try #require(model.requests.first)
            let asked = try #require(request.range(of: "LOOSE FILES\n")).upperBound
            #expect(String(request[asked...]).hasPrefix("Downloads/banana bread.txt\n"))
            #expect(!request[asked...].contains("notes.txt"))
            #expect(request.contains("\n" + FilingPrompt.wantedMoved + ", and other than Documents/Old\n") || request.hasSuffix(FilingPrompt.wantedMoved + ", and other than Documents/Old"))
            // The new suggestion is the bread's one waiting now.
            let waiting = await made.proposals.pending().filter { $0.itemURL.lastPathComponent == "banana bread.txt" }
            #expect(waiting.count == 1 && waiting[0].action == .move && waiting[0].toURL?.lastPathComponent == "Recipes")
        }

        @Test func theSheetComesFirstOnlyUntilAWayOfPayingIsSetUp() async throws {
            defer { HiddenWindows.closeAll() }
            let home = try BrowserScratch()
            try home.makeFolder("Downloads")
            home.makeFile("Downloads/notes.txt", contents: "some notes")
            let model = LeavingModel()
            let world = TestWorld()
            let setup = FilingSetup.inMemory(choice: FilingChoice(provider: .ownKey))
            world.services.useFiling(records(home, setup: setup, model: model))
            let (page, window) = try await pageInAWindow(world, home: home)
            // The dots: a sheet comes first.
            #expect(page.suggestButton.title == "Suggest Places…")

            page.suggestClicked(nil)
            let sheet = try #require(window.attachedSheet?.contentViewController as? FilingAskSheet)
            #expect(sheet.purpose == .run && sheet.suggestButton.title == "Suggest Places" && model.asked == 0)
            // A key typed and Suggest Places in the sheet: kept, and the run starts.
            sheet.keyField.stringValue = "sk-typed"
            sheet.somethingChanged(nil)
            sheet.confirm(nil)
            #expect(window.attachedSheet == nil)
            await page.suggesting?.value
            let first = model.asked
            #expect(first >= 1 && setup.secret(.ownKey) == "sk-typed")
            #expect(page.suggestButton.title == "Suggest Places")

            // From then on a press asks at once.
            page.suggestClicked(nil)
            #expect(window.attachedSheet == nil)
            await page.suggesting?.value
            #expect(model.asked > first)
        }

        @Test func aKeyTheKeychainRefusedBringsTheSheetBack() async throws {
            defer { HiddenWindows.closeAll() }
            let home = try BrowserScratch()
            try home.makeFolder("Downloads")
            home.makeFile("Downloads/notes.txt", contents: "some notes")
            let model = LeavingModel()
            let world = TestWorld()
            // A key is kept, but the Keychain will not give it.
            var setup = FilingSetup.inMemory(key: "sk-kept")
            setup.secret = { _ in nil }
            setup.quietSecret = { _ in nil }
            world.services.useFiling(records(home, setup: setup, model: model))
            let (page, window) = try await pageInAWindow(world, home: home)
            #expect(page.suggestButton.title == "Suggest Places")
            page.suggestClicked(nil)
            let sheet = try #require(window.attachedSheet?.contentViewController as? FilingAskSheet)
            #expect(sheet.purpose == .run && model.asked == 0)
            sheet.cancel(nil)
            #expect(window.attachedSheet == nil && page.suggesting == nil && model.asked == 0)
        }

        /// A Keychain whose own key is kept by another copy of Explorer: a read gets it only through the dialog,
        /// which the person refuses every time. Counts the dialogs.
        nonisolated final class RefusingKeychain: @unchecked Sendable {
            // The lock guards `count`.
            private let lock = NSLock()
            private var count = 0
            var dialogs: Int { lock.lock(); defer { lock.unlock() }; return count }

            var store: FilingSecrets.Store {
                FilingSecrets.Store(look: { [self] item, asking in
                    guard item == .ownKey else { return .absent }
                    guard asking else { return .wouldAsk }
                    lock.lock(); count += 1; lock.unlock()
                    return .refused
                }, exists: { $0 == .ownKey }, put: { _, _ in true })
            }
        }

        @Test func aDenyToTheKeychainAtAPressIsNotAskedAgainByTheSheet() async throws {
            defer { HiddenWindows.closeAll() }
            let home = try BrowserScratch()
            try home.makeFolder("Downloads")
            home.makeFile("Downloads/notes.txt", contents: "some notes")
            let model = LeavingModel()
            let world = TestWorld()
            let keychain = RefusingKeychain()
            let secrets = FilingSecrets(store: keychain.store)
            var setup = FilingSetup.inMemory(key: "sk-kept")
            setup.secret = { secrets.read($0) }
            setup.quietSecret = { secrets.read($0, quietly: true) }
            setup.has = { secrets.has($0) }
            setup.askAgain = { secrets.askAgain() }
            world.services.useFiling(records(home, setup: setup, model: model))
            let (page, window) = try await pageInAWindow(world, home: home)
            #expect(page.suggestButton.title == "Suggest Places")

            // The press asks once; Deny; the sheet comes up and asks nothing more, showing the key as kept.
            page.suggestClicked(nil)
            let sheet = try #require(window.attachedSheet?.contentViewController as? FilingAskSheet)
            #expect(keychain.dialogs == 1 && model.asked == 0)
            #expect(sheet.keyField.placeholderString == "Kept in your Keychain (type a new key to change it)")
            sheet.cancel(nil)
            // A press later is the person's doing again: one more dialog, and only one.
            page.suggestClicked(nil)
            #expect(keychain.dialogs == 2)
            try #require(window.attachedSheet?.contentViewController as? FilingAskSheet).cancel(nil)
            // Payment and Model… opened on its own asks once, as opening the sheet always did.
            page.showPaymentAndModel(nil)
            #expect(keychain.dialogs == 3)
            try #require(window.attachedSheet?.contentViewController as? FilingAskSheet).cancel(nil)
        }

        /// After a Deny, the sheet offers the key that is kept. Its own Suggest Places is a press: the Keychain is
        /// asked once more; refused again, the page says what happened, not that a key is missing.
        @Test func theSheetsOwnPressAsksTheKeychainAgainAndARefusalIsSaidAsOne() async throws {
            defer { HiddenWindows.closeAll() }
            let home = try BrowserScratch()
            try home.makeFolder("Downloads")
            home.makeFile("Downloads/notes.txt", contents: "some notes")
            let model = LeavingModel()
            let world = TestWorld()
            let keychain = RefusingKeychain()
            let secrets = FilingSecrets(store: keychain.store)
            var setup = FilingSetup.inMemory(key: "sk-kept")
            setup.secret = { secrets.read($0) }
            setup.quietSecret = { secrets.read($0, quietly: true) }
            setup.has = { secrets.has($0) }
            setup.askAgain = { secrets.askAgain() }
            world.services.useFiling(records(home, setup: setup, model: model))
            let (page, window) = try await pageInAWindow(world, home: home)
            page.suggestClicked(nil)
            let sheet = try #require(window.attachedSheet?.contentViewController as? FilingAskSheet)
            #expect(keychain.dialogs == 1 && sheet.suggestButton.isEnabled)
            sheet.confirm(nil)
            #expect(keychain.dialogs == 2 && model.asked == 0)
            #expect(page.noteLabel.stringValue == "The Keychain did not give Explorer its key. Press Suggest Places to be asked again.")
        }

        /// Files dropped on the page while Explorer is asking by itself are refused, as on the sidebar's Filing row:
        /// taken, they were never asked about, though the page said their suggestions would show. And a page that
        /// was closed leaves what a run came to for the page shown next.
        @Test func aDropIsRefusedWhileAnythingIsAskingAndAClosedPageLetsGoOfTheRun() async throws {
            let home = try BrowserScratch()
            try home.makeFolder("Downloads")
            try home.makeFolder("Documents")
            let report = home.makeFile("Documents/report.txt", contents: "the quarter's figures")
            let model = LeavingModel()
            let world = TestWorld()
            let made = records(home, setup: .inMemory(key: "sk-test"), model: model)
            world.services.useFiling(made)
            let asking = try #require(made.asking)
            let page = FilingViewController(services: world.services)
            page.loadViewIfNeeded()
            page.show(.filing, selecting: [])
            await page.loading?.value
            let drop = try #require(page.view as? FilingDropView)

            // Explorer's own run holds the gate; the page's runner is idle.
            #expect(asking.gate.take() && !asking.runner.isRunning)
            #expect(drop.onDrop?([report]) == false)
            #expect(model.asked == 0 && page.noteLabel.stringValue.isEmpty)
            asking.gate.release()

            // Free again, the drop is taken and asked about. The page is closed before the run ends: what the run
            // came to is still there to be told, by the page shown next.
            #expect(drop.onDrop?([report]) == true)
            #expect(asking.runner.isRunning)
            page.close()
            await asking.runner.finishing?.value
            try await Task.sleep(for: .milliseconds(100))
            #expect(model.asked == 1)
            if case .ran? = asking.runner.takeEnding() {} else { Issue.record("the closed page took what the run came to") }
        }

        @Test func aPressWithNothingLooseSaysSoAndStillLetsTheKeychainAsk() async throws {
            let home = try BrowserScratch()
            try home.makeFolder("Downloads")
            let model = LeavingModel()
            let world = TestWorld()
            // A key another copy of Explorer kept: the Keychain gives it only after asking the person.
            let asked = UITests.FilingAskSheetTests.Noted()
            var setup = FilingSetup.inMemory(key: "sk-kept")
            let plain = setup.secret
            setup.secret = { asked.note("read \($0.rawValue)"); return plain($0) }
            setup.quietSecret = { asked.note("quiet \($0.rawValue)"); return nil }
            setup.has = { plain($0) != nil }
            setup.askAgain = { asked.note("again") }
            world.services.useFiling(records(home, setup: setup, model: model))
            let page = FilingViewController(services: world.services)
            page.loadViewIfNeeded()

            page.suggestClicked(nil)
            // A refusal earlier may be asked about once more, then the key is read with the dialog allowed: the
            // suggestions Explorer makes by itself can use it from now on.
            #expect(Array(asked.all.prefix(2)) == ["again", "read Own key"])
            #expect(page.suggesting == nil && model.asked == 0)
            // On the line under Suggest Places, not in a banner of its own.
            #expect(page.noteLabel.stringValue == "No loose files in Downloads or on the Desktop." && page.banner.isHidden)
        }

        @Test func aPressOnceThisMonthsLimitIsReachedAsksNothing() async throws {
            let home = try BrowserScratch()
            try home.makeFolder("Downloads")
            home.makeFile("Downloads/notes.txt", contents: "some notes")
            let model = LeavingModel()
            let world = TestWorld()
            var filing = records(home, setup: .inMemory(key: "sk-test"), model: model)
            // Below what one run costs here (2,000 tokens in and 200 out at the stand-in's price).
            filing.asking!.money = .inMemory(limit: 0.001)
            world.services.useFiling(filing)
            let page = FilingViewController(services: world.services)
            page.loadViewIfNeeded()
            page.suggestClicked(nil)
            await page.suggesting?.value
            let first = model.asked
            #expect(first >= 1 && filing.asking!.money.isReached())
            // The month's limit is reached by a run the user started: the next press asks nothing and says why.
            page.suggestClicked(nil)
            #expect(page.suggesting == nil && model.asked == first)
            #expect(page.noteLabel.stringValue == "This month’s limit of \(FilingMoney.said(0.001)) is reached." && page.banner.isHidden)
        }

        @Test func aLimitRaisedInPaymentAndModelTakesThePressNoteAwayOnceItIsNoLongerReached() async throws {
            defer { HiddenWindows.closeAll() }
            let home = try BrowserScratch()
            try home.makeFolder("Downloads")
            home.makeFile("Downloads/notes.txt", contents: "some notes")
            // A run here costs about $6: 3,000,000 tokens in at the stand-in's $2 a million.
            let model = LeavingModel(inputTokens: 3_000_000)
            let world = TestWorld()
            var filing = records(home, setup: .inMemory(key: "sk-test"), model: model)
            filing.asking!.money = .inMemory(limit: 2)
            world.services.useFiling(filing)
            let money = filing.asking!.money
            let (page, window) = try await pageInAWindow(world, home: home)
            page.suggestClicked(nil)
            await page.suggesting?.value
            #expect(money.isReached() && money.spent() > 5)
            page.suggestClicked(nil)
            #expect(page.noteLabel.stringValue == "This month’s limit of $2 is reached.")

            // Raised, but still below what the month has cost: the note stays, with the limit there is now.
            page.showPaymentAndModel(nil)
            let sheet = try #require(window.attachedSheet?.contentViewController as? FilingAskSheet)
            sheet.limitPopup.selectItem(withTitle: "$5 a Month")
            sheet.confirm(nil)
            #expect(money.limit == 5 && money.isReached())
            #expect(page.noteLabel.stringValue == "This month’s limit of $5 is reached.")

            // Raised past it (No Limit): the note goes, and a press asks again.
            page.showPaymentAndModel(nil)
            let again = try #require(window.attachedSheet?.contentViewController as? FilingAskSheet)
            again.limitPopup.selectItem(withTitle: "No Limit")
            again.confirm(nil)
            #expect(money.limit == 0 && !money.isReached() && page.noteLabel.stringValue.isEmpty)
            let before = model.asked
            page.suggestClicked(nil)
            await page.suggesting?.value
            #expect(model.asked > before)
        }

        @Test func aPressThatWouldCostMoreThanADollarIsConfirmedFirst() async throws {
            let home = try BrowserScratch()
            try home.makeFolder("Downloads")
            for number in 0..<1_300 { home.makeFile("Downloads/file \(number).txt") }
            let model = LeavingModel()
            let world = TestWorld()
            world.services.useFiling(records(home, setup: .inMemory(key: "sk-test"), model: model))
            let page = FilingViewController(services: world.services)
            page.loadViewIfNeeded()
            // Cancel: nothing is sent.
            world.windows.answers = [.alertSecondButtonReturn]
            page.suggestClicked(nil)
            await page.suggesting?.value
            #expect(world.windows.asked.count == 1 && world.windows.asked[0].messageText.hasPrefix("This takes about "))
            #expect(model.asked == 0 && page.noteLabel.stringValue == "Nothing was asked.")
        }

        @Test func theRoundButtonOpensPaymentAndModelWhichHoldsWhatTheMenuDid() async throws {
            defer { HiddenWindows.closeAll() }
            let home = try BrowserScratch()
            try home.makeFolder("Downloads")
            home.makeFile("Downloads/notes.txt", contents: "some notes")
            let model = LeavingModel()
            let world = TestWorld()
            let setup = FilingSetup.inMemory(key: "sk-test", automatic: true)
            var filing = records(home, setup: setup, model: model)
            let runs = home.url.appendingPathComponent("Library/Filing Runs", isDirectory: true)
            filing.asking!.runs = FilingRunStore(folder: runs)
            filing.asking!.money = .inMemory(limit: 10)
            world.services.useFiling(filing)
            let (page, window) = try await pageInAWindow(world, home: home)
            #expect(page.optionsButton.accessibilityLabel() == "Payment and Model")

            // A click opens the sheet at once: no menu in between.
            let button = page.optionsButton
            NSApp.sendAction(try #require(button.action), to: button.target, from: button)
            #expect(world.windows.poppedMenus.isEmpty)
            let sheet = try #require(window.attachedSheet?.contentViewController as? FilingAskSheet)
            #expect(sheet.purpose == .options && sheet.suggestButton.title == "Done" && sheet.suggestButton.isEnabled)
            // What the menu held: the month's spend beside the limit, the box, the limit's choices, the runs.
            #expect(sheet.spentLabel.stringValue == "Nothing spent" && sheet.isShown(.spent))
            #expect(sheet.automaticBox.state == .on && sheet.limitPopup.isEnabled)
            #expect(sheet.limitPopup.itemTitles == ["$2 a Month", "$5 a Month", "$10 a Month", "$20 a Month", "$50 a Month", "No Limit"])
            #expect(sheet.limitPopup.titleOfSelectedItem == "$10 a Month" && !sheet.runsButton.isHidden)

            // Kept with Done: the model, no limit, and suggesting by itself switched off. Nothing is asked.
            sheet.ownModelPopup.selectItem(at: 1)
            sheet.somethingChanged(nil)
            sheet.limitPopup.selectItem(withTitle: "No Limit")
            sheet.automaticBox.state = .off
            sheet.confirm(nil)
            #expect(window.attachedSheet == nil)
            #expect(setup.choice().model == "gpt-6-luna" && !setup.automatic() && filing.asking!.money.limit == 0)
            #expect(page.suggesting == nil && model.asked == 0 && world.services.filing?.asking?.runner.isRunning == false)

            // Cancel keeps nothing.
            NSApp.sendAction(try #require(button.action), to: button.target, from: button)
            let again = try #require(window.attachedSheet?.contentViewController as? FilingAskSheet)
            #expect(again.limitPopup.titleOfSelectedItem == "No Limit" && again.automaticBox.state == .off)
            again.limitPopup.selectItem(withTitle: "$5 a Month")
            again.cancel(nil)
            #expect(filing.asking!.money.limit == 0)

            // Show Filing Runs: what is chosen is kept, the sheet closes and the window shows the runs.
            NSApp.sendAction(try #require(button.action), to: button.target, from: button)
            let third = try #require(window.attachedSheet?.contentViewController as? FilingAskSheet)
            third.automaticBox.state = .on
            third.runsClicked(nil)
            #expect(window.attachedSheet == nil && setup.automatic())
            let controller = try #require(window.windowController as? BrowserWindowController)
            guard case .folder(let shown) = controller.state.location else {
                Issue.record("the window shows \(controller.state.location), not the runs")
                return
            }
            #expect(shown.resolvingSymlinksInPath().standardizedFileURL.path == runs.resolvingSymlinksInPath().standardizedFileURL.path)
        }
    }
}
