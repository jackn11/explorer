import AppKit
import ExplorerCore
import ExplorerSystem

/// The sheet before a run of Suggest Places: what will be sent and to whom, and how the asking is paid for.
///
/// Two ways to pay. **Explorer Credit**: credit bought with a card, from the credit service; a button opens the
/// page to pay on in the browser, and the sheet shows the credit as soon as the payment is through. **My Own
/// Key**: a key of the user's own for OpenAI, for OpenRouter, or for any other server that speaks OpenAI's API
/// (its address and the model's name there are then typed). Where the app has no credit service the sheet
/// offers the second way only.
///
/// Which way shows first: credit where it can be used (bought before, or on offer the last time this Mac asked),
/// otherwise a key of one's own. Once the credit service has answered, the sheet follows it, unless the user has
/// changed something in the sheet by then: to credit where credit is wanted and on offer, to a key of one's own
/// where the service sells nothing yet or cannot be reached and no credit was bought before.
///
/// Opened before a run only while no way of paying is set up; once one is, Suggest Places asks at once, and the
/// sheet is opened from the Filing page's options menu instead (`Purpose.options`), where its default button
/// keeps what is chosen and starts nothing.
final class FilingAskSheet: NSViewController {
    /// What the sheet is opened for.
    nonisolated enum Purpose: Equatable {
        /// Before a run: its default button starts the run.
        case run
        /// From the options menu: its default button keeps what is chosen; nothing is asked, and nothing needs
        /// to be loose.
        case options
    }

    /// The options menu's item that opens the sheet, and the sheet's title then.
    static let optionsItem = "Payment and Model…"
    static let optionsTitle = "Payment and Model"
    /// The default button's title when the sheet is opened for its options.
    static let optionsDone = "Done"

    nonisolated struct Answer: Equatable {
        var choice: FilingChoice
        /// A key typed now, for the user's own server; nil to keep the one in the Keychain.
        var key: String?
        /// New loose files are asked about without pressing Suggest Places.
        var automatic: Bool

        /// Keeps the answer. False when the Keychain refused the key (nothing else is changed then).
        func save(to setup: FilingSetup) -> Bool {
            if let key, !key.isEmpty, !setup.saveSecret(.ownKey, key) { return false }
            setup.saveChoice(choice)
            setup.saveAutomatic(automatic)
            return true
        }
    }

    /// The servers the sheet knows by name, and the models measured on them.
    nonisolated enum KnownServer: Int, CaseIterable {
        case openAI, openRouter, other

        var title: String {
            switch self {
            case .openAI: "OpenAI"
            case .openRouter: "OpenRouter"
            case .other: "Another server…"
            }
        }

        var address: URL? {
            switch self {
            case .openAI: FilingService.openAI
            case .openRouter: FilingService.openRouter
            case .other: nil
            }
        }

        /// The measured models, by their name on this server.
        var models: [String] {
            switch self {
            case .openAI: OpenAIFiling.Choice.allCases.map(\.rawValue)
            case .openRouter: OpenAIFiling.Choice.allCases.map { "openai/" + $0.rawValue }
            case .other: []
            }
        }

        static func of(_ address: String) -> KnownServer {
            let url = FilingService.address(address)
            return allCases.first { $0.address != nil && $0.address == url } ?? .other
        }
    }

    /// What is known of the user's credit.
    nonisolated enum CreditState: Equatable {
        case checking, known, unreachable
        /// The credit service answers, and says it sells nothing yet.
        case notOpen
    }

    /// The grid's rows; which show depends on the way of paying.
    nonisolated enum Row: Int, CaseIterable { case provider, credit, creditModel, server, address, key, ownModel, ownModelName, automatic }

    /// How long the sheet looks for a payment after the page to pay on was opened: this many looks.
    static let mostLooks = 400

    var onDone: ((Answer?) -> Void)?
    let credit: FilingCreditDesk?
    /// Opens a web page in the user's browser.
    let openPage: (URL) -> Void
    let pollEvery: Duration
    /// Where the app's coming to the front is announced (a test gives one of its own).
    let notifications: NotificationCenter
    let initial: FilingChoice
    let hasOwnKey: Bool
    let hasCreditKey: Bool
    let looseCount: Int
    let purpose: Purpose
    let automatic: Bool
    /// What the run is about, when not the loose files ("1 dropped item.").
    let subject: String?

    private(set) var offer: FilingCreditClient.Offer?
    private(set) var account: FilingCreditClient.Account?
    private(set) var creditState = CreditState.checking
    private let setup: FilingSetup
    /// The key of the way of paying that is set up: the one a run would ask with.
    let waitingKey: FilingKeychain.Item
    private var keyAskedFor = false
    /// The way of paying that is set up is credit (or nothing is set up yet, and credit comes first).
    let wantsCredit: Bool
    /// The user has changed something in this sheet, or the sheet has followed the credit service's first answer:
    /// from then on the sheet leaves the way of paying alone.
    private(set) var providerSettled = false
    /// One line under the grid about buying credit: what to do next, or what went wrong.
    private(set) var status = ""
    /// The first look at the credit, a purchase being started, and the looks for its payment.
    private(set) var creditWork: Task<Void, Never>?
    private(set) var buying: Task<Void, Never>?
    private(set) var looking: Task<Void, Never>?
    /// While a payment is awaited: how much had been bought before it. More than that means it is through.
    private(set) var awaitingMoreThan: Int?
    private var comingBack: NSObjectProtocol?

    let providerControl = NSSegmentedControl(labels: ["Explorer Credit", "My Own Key"], trackingMode: .selectOne, target: nil, action: nil)
    let creditValue = NSTextField(labelWithString: "")
    let creditButtons = NSStackView()
    let creditModelPopup = NSPopUpButton()
    let serverPopup = NSPopUpButton()
    let addressField = NSTextField()
    let keyField = NSSecureTextField()
    let ownModelPopup = NSPopUpButton()
    let ownModelField = NSTextField()
    /// "Model:" beside the typed name, where no list of models stands above it (another server).
    let ownModelCaption = NSTextField(labelWithString: "Model:")
    let automaticBox = NSButton(checkboxWithTitle: "Suggest automatically for new files", target: nil, action: nil)
    let sentLabel = NSTextField(labelWithString: "")
    let statusLabel = NSTextField(labelWithString: "")
    /// The default button: Suggest Places before a run, Done when the sheet is opened for its options.
    let suggestButton = NSButton(title: "Suggest Places", target: nil, action: nil)
    let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private var grid = NSGridView()

    /// What the measured models are called in the list, with what is known of each.
    static func label(forModel name: String) -> String {
        switch OpenAIFiling.Choice(rawValue: name.split(separator: "/").last.map(String.init) ?? name) {
        case .best?: "\(name): the most accurate"
        case .cheaper?: "\(name): cheaper"
        case nil: name
        }
    }

    static let anotherModel = "Another model…"

    /// `asksAgain` false: the page asked the Keychain for the key just now, as it opened the sheet, and was refused;
    /// the refusal stands, so the sheet does not bring the same dialog back.
    init(setup: FilingSetup, credit: FilingCreditDesk?, looseCount: Int, subject: String? = nil, purpose: Purpose = .run,
         asksAgain: Bool = true, pollEvery: Duration = .seconds(3), notifications: NotificationCenter = .default,
         openPage: @escaping (URL) -> Void = { _ in }) {
        self.purpose = purpose
        self.credit = credit
        self.notifications = notifications
        self.openPage = openPage
        self.pollEvery = pollEvery
        self.subject = subject
        self.looseCount = looseCount
        self.setup = setup
        var choice = setup.choice()
        wantsCredit = credit != nil && choice.provider == .credit
        waitingKey = wantsCredit ? .creditKey : .ownKey
        // The person opened the sheet: a secret they refused the Keychain's dialog for may be asked about again,
        // unless they refused it a moment ago, to the press that brought the sheet up. Whether keys are kept is
        // told without reading them.
        if asksAgain { setup.askAgain() }
        // Credit shows first only where it is known to be usable.
        let usableBefore = setup.has(.creditKey) || setup.offer() != nil
        if credit == nil || (choice.provider == .credit && !usableBefore) { choice.provider = .ownKey }
        initial = choice
        hasOwnKey = setup.has(.ownKey)
        hasCreditKey = setup.has(.creditKey)
        automatic = setup.automatic()
        offer = setup.offer()
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// How many files are at the top of Downloads and the Desktop.
    static func looseCount(in home: URL) -> Int {
        HomeSurvey.looseFolders.reduce(0) { sum, folder in
            let found = (try? FileManager.default.contentsOfDirectory(at: home.appendingPathComponent(folder), includingPropertiesForKeys: [.isRegularFileKey],
                                                                      options: [.skipsHiddenFiles])) ?? []
            return sum + found.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }.count
        }
    }

    /// Cents as dollars, written the same on every Mac: "$4.12", "$5".
    static func dollars(_ cents: Int) -> String {
        let whole = "$" + String(cents / 100)
        return cents % 100 == 0 ? whole : whole + "." + String(String(cents % 100 + 100).dropFirst())
    }

    /// Words that end as a sentence does.
    static func sentence(_ words: String) -> String {
        guard let last = words.last else { return "" }
        return ".!?…".contains(last) ? words : words + "."
    }

    /// Whether a row of the grid shows now.
    func isShown(_ row: Row) -> Bool { !grid.row(at: row.rawValue).isHidden }

    // MARK: What is chosen

    var provider: FilingProvider {
        credit != nil && providerControl.selectedSegment == 0 ? .credit : .ownKey
    }

    var server: KnownServer { KnownServer(rawValue: serverPopup.indexOfSelectedItem) ?? .other }

    /// The server's address as it will be kept: the known server's own, or what was typed.
    var serverText: String {
        server.address?.absoluteString ?? addressField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether the model's name is typed (another server, or "Another model…") and not picked from the list.
    var typesModel: Bool {
        server == .other || !server.models.indices.contains(ownModelPopup.indexOfSelectedItem)
    }

    var modelText: String {
        if typesModel { return ownModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
        return server.models[ownModelPopup.indexOfSelectedItem]
    }

    var typedKey: String { keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    var creditModel: String {
        creditModelPopup.selectedItem?.representedObject as? String ?? initial.creditModel
    }

    /// Whether a run can start with what the sheet holds now.
    var canSuggest: Bool { looseCount > 0 && canPay }

    /// Whether the way of paying chosen in the sheet now could pay for a run: what the default button needs when
    /// the sheet is opened for its options, where nothing has to be loose.
    var canPay: Bool {
        switch provider {
        case .credit:
            if let account { return account.key != nil && account.leftCents > 0 && !account.disabled }
            // The credit service did not answer: a key from an earlier purchase still asks on its own.
            return creditState == .unreachable && hasCreditKey && offer != nil
        case .ownKey:
            return (hasOwnKey || !typedKey.isEmpty) && FilingService.address(serverText) != nil && !modelText.isEmpty
        }
    }

    /// The credit in a few words.
    var creditText: String {
        switch creditState {
        case .checking: return "Checking…"
        case .unreachable: return hasCreditKey ? "Could not be checked" : "Not available right now"
        case .notOpen: return "Not available yet"
        case .known:
            guard let account else { return "None yet" }
            if account.disabled { return "On hold" }
            return Self.dollars(account.leftCents) + " left" + (account.pending ? " (more on its way)" : "")
        }
    }

    /// Who sees what is sent, in one line.
    var sentText: String {
        let what = " your folder names and each file’s first words."
        let through: URL?
        switch provider {
        case .credit: through = offer?.server ?? FilingService.openRouter
        case .ownKey: through = FilingService.address(serverText)
        }
        switch through?.host()?.lowercased() {
        case "api.openai.com"?: return "OpenAI sees" + what
        // A router hands the request on to a company that runs the model, which is not always the one that made it.
        case "openrouter.ai"?: return "OpenRouter and whoever runs the model see" + what
        case let host?: return host + " sees" + what
        case nil: return "The server you name sees" + what
        }
    }

    // MARK: The view

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 540, height: 320))
        let title = NSTextField(labelWithString: purpose == .options ? Self.optionsTitle : "Suggest places for your loose files")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        // What a run would be about; opened for its options, the sheet is about no files.
        let body = NSTextField(wrappingLabelWithString: subject
            ?? "\(looseCount == 1 ? "1 loose file" : "\(looseCount) loose files") in Downloads and on the Desktop.")
        if purpose == .options { suggestButton.title = Self.optionsDone }
        sentLabel.toolTip = "Every request and answer is kept in Filing Runs."
        for label in [sentLabel, statusLabel] {
            label.textColor = .secondaryLabelColor
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }

        providerControl.selectedSegment = initial.provider == .credit ? 0 : 1
        providerControl.target = self
        providerControl.action = #selector(somethingChanged(_:))

        creditButtons.orientation = .horizontal
        creditButtons.spacing = 6
        let creditRow = NSStackView(views: [creditValue, creditButtons])
        creditRow.orientation = .horizontal
        creditRow.spacing = 12
        creditModelPopup.target = self
        creditModelPopup.action = #selector(somethingChanged(_:))

        for known in KnownServer.allCases { serverPopup.addItem(withTitle: known.title) }
        let known = KnownServer.of(initial.server)
        serverPopup.selectItem(at: known.rawValue)
        serverPopup.target = self
        serverPopup.action = #selector(serverChanged(_:))
        addressField.placeholderString = "https://… (where the server’s API starts)"
        addressField.stringValue = known == .other ? initial.server : ""
        keyField.placeholderString = hasOwnKey ? "Kept in your Keychain (type a new key to change it)" : "Paste your key"
        ownModelField.placeholderString = "The model’s name on that server"
        ownModelPopup.target = self
        ownModelPopup.action = #selector(somethingChanged(_:))
        fillOwnModels(choosing: initial.model)
        for field in [addressField, keyField, ownModelField] as [NSTextField] {
            field.delegate = self
            field.target = self
            field.action = #selector(somethingChanged(_:))
            field.widthAnchor.constraint(equalToConstant: 360).isActive = true
        }
        automaticBox.state = automatic ? .on : .off

        func caption(_ text: String) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            label.alignment = .right
            return label
        }
        grid = NSGridView(views: [
            [caption("Pay with:"), providerControl],
            [caption("Credit:"), creditRow],
            [caption("Model:"), creditModelPopup],
            [caption("Server:"), serverPopup],
            [caption("Address:"), addressField],
            [caption("Key:"), keyField],
            [caption("Model:"), ownModelPopup],
            [ownModelCaption, ownModelField],
            [NSGridCell.emptyContentView, automaticBox],
        ])
        grid.rowSpacing = 10
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline

        suggestButton.keyEquivalent = "\r"
        suggestButton.target = self
        suggestButton.action = #selector(confirm(_:))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        let showsBody = purpose == .run
        for view in [title, body, sentLabel, grid, statusLabel, suggestButton, cancelButton] as [NSView] where view !== body || showsBody {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        if showsBody {
            NSLayoutConstraint.activate([
                body.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10),
                body.leadingAnchor.constraint(equalTo: title.leadingAnchor),
                body.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            ])
        }
        let right = root.trailingAnchor
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            sentLabel.topAnchor.constraint(equalTo: showsBody ? body.bottomAnchor : title.bottomAnchor, constant: showsBody ? 8 : 10),
            sentLabel.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            sentLabel.trailingAnchor.constraint(equalTo: right, constant: -20),
            grid.topAnchor.constraint(equalTo: sentLabel.bottomAnchor, constant: 16),
            grid.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: right, constant: -20),
            statusLabel.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 10),
            statusLabel.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: right, constant: -20),
            suggestButton.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 12),
            suggestButton.trailingAnchor.constraint(equalTo: right, constant: -20),
            suggestButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
            cancelButton.centerYAnchor.constraint(equalTo: suggestButton.centerYAnchor),
            cancelButton.trailingAnchor.constraint(equalTo: suggestButton.leadingAnchor, constant: -10),
            root.widthAnchor.constraint(equalToConstant: 540),
        ])
        // The sheet is as tall as what shows in it, and follows when rows come and go: this pulls harder than a
        // window's wish to keep its size, and gives way to everything the rows need.
        let snug = root.heightAnchor.constraint(equalToConstant: 0)
        snug.priority = NSLayoutConstraint.Priority(600)
        snug.isActive = true
        view = root
        showOffer()
        render()
        // With credit, the look at the account comes first: it keeps the key anew where it can.
        if waitingKey == .ownKey { askForWaitingKey() }
        if credit != nil {
            creditWork = Task { [weak self] in
                guard let self else { return }
                await self.loadCredit()
            }
            // Coming back to Explorer from the browser, after paying: look at once.
            comingBack = notifications.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.loadCredit()
                }
            }
        }
    }

    /// The list of models for the chosen server of the user's own, with `name` chosen: in the list when it is a
    /// measured one, otherwise typed.
    func fillOwnModels(choosing name: String) {
        ownModelPopup.removeAllItems()
        for model in server.models { ownModelPopup.addItem(withTitle: Self.label(forModel: model)) }
        ownModelPopup.addItem(withTitle: Self.anotherModel)
        if let index = server.models.firstIndex(of: name) {
            ownModelPopup.selectItem(at: index)
        } else if server != .other, name.isEmpty {
            ownModelPopup.selectItem(at: 0)
        } else {
            ownModelPopup.selectItem(at: server.models.count)
            ownModelField.stringValue = name
        }
    }

    /// The credit row's buttons and the list of models, from what the credit service offers.
    func showOffer() {
        for button in creditButtons.arrangedSubviews {
            creditButtons.removeArrangedSubview(button)
            button.removeFromSuperview()
        }
        let chosen = creditModel
        creditModelPopup.removeAllItems()
        guard let offer else { return }
        for cents in offer.topUps {
            let button = NSButton(title: "Add " + Self.dollars(cents), target: self, action: #selector(addCredit(_:)))
            button.bezelStyle = .push
            button.controlSize = .small
            button.tag = cents
            button.toolTip = "Opens a page to pay \(Self.dollars(cents)) by card"
            creditButtons.addArrangedSubview(button)
        }
        for model in offer.models {
            creditModelPopup.addItem(withTitle: model.about.isEmpty ? model.name : "\(model.name) (\(model.about))")
            creditModelPopup.lastItem?.representedObject = model.id
        }
        creditModelPopup.selectItem(at: offer.models.firstIndex { $0.id == chosen } ?? 0)
    }

    func render() {
        let paying = provider
        let shown: Set<Row>
        switch paying {
        // The model's row only once there are models to choose from.
        case .credit: shown = offer == nil ? [.provider, .credit, .automatic] : [.provider, .credit, .creditModel, .automatic]
        case .ownKey:
            var rows: Set<Row> = [.provider, .server, .key, .automatic]
            if server == .other { rows.insert(.address) } else { rows.insert(.ownModel) }
            if typesModel { rows.insert(.ownModelName) }
            shown = rows
        }
        for row in Row.allCases {
            grid.row(at: row.rawValue).isHidden = !shown.contains(row) || (row == .provider && credit == nil)
        }
        ownModelCaption.isHidden = server != .other
        creditValue.stringValue = creditText
        for case let button as NSButton in creditButtons.arrangedSubviews { button.isEnabled = buying == nil }
        sentLabel.stringValue = sentText
        statusLabel.stringValue = paying == .credit ? status : ""
        suggestButton.isEnabled = purpose == .run ? canSuggest : canPay
    }

    // MARK: Credit

    /// Reads the credit: the account when this Mac has one, else only what is on offer.
    func loadCredit() async {
        guard let credit else { return }
        do {
            if let found = try await credit.account() {
                account = found
                offer = found.offer
            } else {
                account = nil
                offer = try await credit.offer()
            }
            creditState = .known
        } catch let failure as FilingCreditClient.Failure {
            if case .refused(_, let code, _) = failure, code == "not_open" { creditState = .notOpen } else { creditState = .unreachable }
        } catch {
            creditState = .unreachable
        }
        askForWaitingKey()
        followCredit()
        if let before = awaitingMoreThan, let account, account.boughtCents > before, !account.pending {
            awaitingMoreThan = nil
            status = "Credit added."
        }
        showOffer()
        render()
    }

    /// The key that is set up, when it is kept and the Keychain gives it only after asking the person, is asked
    /// for now, once, while they are here: allowed, it is this copy's own from then on (`FilingSecrets`), and
    /// the suggestions Explorer starts by itself can use it again. So opening the sheet is enough, with no loose
    /// file to ask about either (as is a press of Suggest Places where it asks at once). Where the key can be had
    /// quietly, or none is kept, nothing is asked.
    func askForWaitingKey() {
        guard !keyAskedFor else { return }
        keyAskedFor = true
        guard setup.has(waitingKey), setup.quietSecret(waitingKey) == nil else { return }
        _ = setup.secret(waitingKey)
    }

    /// After the credit service's first answer the sheet shows the way of paying that can be used, unless the user
    /// has changed something already. Later answers (a look while a payment is awaited, a lost connection) move nothing.
    func followCredit() {
        guard !providerSettled, creditState != .checking else { return }
        providerSettled = true
        switch creditState {
        case .known: if wantsCredit { providerControl.selectedSegment = 0 }
        case .notOpen, .unreachable: if !hasCreditKey { providerControl.selectedSegment = 1 }
        case .checking: break
        }
    }

    /// Starts a purchase: the page to pay on opens in the browser, and the sheet looks for the payment.
    @objc func addCredit(_ sender: NSButton) {
        guard let credit, buying == nil else { return }
        let cents = sender.tag
        status = "Opening the page to pay on…"
        buying = Task { [weak self] in
            do {
                let page = try await credit.buy(cents)
                guard let self else { return }
                self.openPage(page)
                self.status = "Pay in your browser. The credit shows here when the payment is through."
                self.lookForPayment(above: self.account?.boughtCents ?? 0)
            } catch {
                self?.status = "The page to pay on could not be opened: " + Self.sentence(String(describing: error))
            }
            self?.buying = nil
            self?.render()
        }
        render()
    }

    /// Looks at the credit every few seconds until more has been bought than `before`.
    func lookForPayment(above before: Int) {
        looking?.cancel()
        awaitingMoreThan = before
        looking = Task { [weak self] in
            for _ in 0..<Self.mostLooks {
                guard let every = self?.pollEvery else { return }
                try? await Task.sleep(for: every)
                guard !Task.isCancelled, let self, self.awaitingMoreThan != nil else { return }
                await self.loadCredit()
            }
        }
    }

    func stopLooking() {
        creditWork?.cancel()
        buying?.cancel()
        looking?.cancel()
        if let comingBack { notifications.removeObserver(comingBack) }
        comingBack = nil
    }

    // MARK: Actions

    @objc func somethingChanged(_ sender: Any?) {
        providerSettled = true
        render()
    }

    @objc func serverChanged(_ sender: Any?) {
        providerSettled = true
        // The same model on the newly chosen server, when it is one of the measured ones; otherwise its first.
        let bare = modelText.split(separator: "/").last.map(String.init) ?? ""
        let same = server.models.first { $0 == bare || $0.hasSuffix("/" + bare) }
        fillOwnModels(choosing: same ?? (server == .other ? modelText : ""))
        render()
    }

    @objc func confirm(_ sender: Any?) {
        render()
        guard suggestButton.isEnabled else { return }
        var choice = initial
        choice.provider = provider
        switch provider {
        case .credit:
            choice.creditModel = creditModel
        case .ownKey:
            choice.server = FilingService.address(serverText)?.absoluteString ?? serverText
            choice.model = modelText
        }
        stopLooking()
        onDone?(Answer(choice: choice, key: provider == .ownKey && !typedKey.isEmpty ? typedKey : nil, automatic: automaticBox.state == .on))
    }

    @objc func cancel(_ sender: Any?) {
        stopLooking()
        onDone?(nil)
    }
}

extension FilingAskSheet: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        providerSettled = true
        render()
    }
}
