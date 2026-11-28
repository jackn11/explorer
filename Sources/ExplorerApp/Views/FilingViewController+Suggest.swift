import AppKit
import ExplorerCore
import ExplorerSystem

/// Suggest Places: the filing assistant asked from the Filing page. A sheet says what is sent to OpenAI and
/// takes the key and the choice of model; the run reads the home off the main thread and asks about the loose
/// files 40 at a time, with its progress and Stop on the page; its suggestions join To Review, and the run is
/// kept whole (what was sent and what came back), which the banner's Show Record opens.
extension FilingViewController {
    @objc func suggestClicked(_ sender: Any?) { askFirst(about: []) }

    /// Files dropped on the page: where each belongs is asked at once (after the sheet, when there is no key yet).
    func suggest(for dropped: [URL]) {
        // Files and folders; an app or another package is left alone.
        let files = dropped.filter { url in
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isPackageKey]) else { return false }
            return values.isRegularFile == true || (values.isDirectory == true && values.isPackage != true)
        }
        guard !files.isEmpty else {
            showBannerMessage("Only files and folders can be dropped here.")
            return
        }
        guard suggesting == nil, let asking = services.filing?.asking else { return }
        if asking.setup.key() == nil {
            askFirst(about: files)
        } else {
            startSuggesting(about: files)
        }
    }

    /// The sheet, then a run: about `files` when some were dropped, else about the loose files.
    func askFirst(about files: [URL]) {
        guard suggesting == nil, let asking = services.filing?.asking, let window = view.window else { return }
        let count = files.isEmpty ? FilingAskSheet.looseCount(in: asking.home) : files.count
        let subject = files.isEmpty ? nil : (files.count == 1 ? "1 dropped item." : "\(files.count) dropped items.")
        let sheet = FilingAskSheet(choice: asking.setup.choice(), hasKey: asking.setup.key() != nil,
                                   looseCount: count, automatic: asking.setup.automatic(), subject: subject)
        sheet.onDone = { [weak self, weak window] answer in
            if let sheetWindow = sheet.view.window, let window { window.endSheet(sheetWindow) }
            guard let self, let answer else { return }
            asking.setup.saveChoice(answer.choice)
            asking.setup.saveAutomatic(answer.automatic)
            if let key = answer.key, !key.isEmpty, !asking.setup.saveKey(key) {
                self.showBannerMessage("The key could not be kept in your Keychain.")
                return
            }
            self.startSuggesting(about: files)
        }
        let sheetWindow = NSWindow(contentViewController: sheet)
        // Swift owns it: AppKit must not release it a second time when it closes.
        sheetWindow.isReleasedWhenClosed = false
        window.beginSheet(sheetWindow)
    }

    /// Runs the assistant with the saved key and choice, about `files` (dropped on the page) or, when there are
    /// none, about the loose files. Its suggestions join To Review when it ends.
    func startSuggesting(about files: [URL] = []) {
        guard suggesting == nil, let filing = services.filing, let asking = filing.asking else { return }
        guard let key = asking.setup.key() else {
            showBannerMessage("Suggest Places needs an OpenAI key.")
            return
        }
        guard asking.gate.take() else {
            showBannerMessage("Explorer is already asking about new files; their suggestions will show here.")
            return
        }
        let model = asking.model(asking.setup.choice(), key)
        suggestingLine = "Reading your folders…"
        progressBar.isIndeterminate = true
        progressBar.startAnimation(nil)
        bannerLabel.stringValue = ""
        let work = Task.detached { () -> FilingRun? in
            let survey = HomeSurvey.make(home: asking.home, extra: files, reading: asking.reading)
            if Task.isCancelled { return nil }
            let only = files.isEmpty ? nil : Set(files.map { HomeSurvey.path(of: $0, home: asking.home) })
            return await FilingAssistant.run(survey: survey, model: model, only: only) { [weak self] progress in
                Task { @MainActor in self?.suggestingProgressed(progress, model: model.name) }
            }
        }
        suggestingWork = work
        suggesting = Task { [weak self] in
            let run = await work.value
            guard let self else { return }
            if let run {
                _ = await filing.proposals.add(run.proposals)
                self.lastRunFile = await asking.runs.keep(run)
                self.showBannerMessage(Self.summary(of: run), action: .showRecord)
            } else {
                self.showBannerMessage("Stopped before anything was asked.")
            }
            self.suggesting = nil
            self.suggestingWork = nil
            asking.gate.release()
            self.progressBar.stopAnimation(nil)
            if self.mode != .review { self.setMode(.review) }
            self.reload()
            await self.loading?.value
        }
        render()
    }

    func suggestingProgressed(_ progress: FilingProgress, model: String) {
        guard suggesting != nil else { return }
        progressBar.isIndeterminate = false
        progressBar.maxValue = Double(max(1, progress.total))
        progressBar.doubleValue = Double(progress.done)
        suggestingLine = progress.total == 0 ? "No loose files to look at."
            : "Asking \(model): \(progress.done) of \(progress.total) files done…"
        render()
    }

    @objc func stopSuggesting(_ sender: Any?) {
        suggestingWork?.cancel()
        suggestingLine = "Stopping…"
        render()
    }

    @objc func showRunRecord(_ sender: Any?) {
        guard let file = lastRunFile else { return }
        (view.window?.windowController as? BrowserWindowController)?.open(.folder(file.deletingLastPathComponent()), selecting: [file])
    }

    func showBannerMessage(_ text: String, action: BannerAction = .none) {
        bannerAction = action
        bannerLabel.stringValue = text
        renderBanner()
    }

    /// One line on what a run did: how many files got a place, how many are best left, what it took and cost,
    /// and what went wrong when something did.
    static func summary(of run: FilingRun) -> String {
        let placed = run.proposals.filter { $0.action != .leave }.count
        let left = run.proposals.count - placed
        let asked = run.calls.filter { $0.reply != nil }.flatMap(\.files).count
        if asked == 0 {
            let error = run.calls.compactMap(\.error).first { $0 != "stopped" }
            return error.map { "OpenAI could not be asked: \($0)" } ?? "Stopped before anything was asked."
        }
        var parts = ["Suggested places for \(placed) of \(run.looseFiles) file\(run.looseFiles == 1 ? "" : "s")"]
        if left > 0 { parts.append("\(left) best left where \(left == 1 ? "it is" : "they are")") }
        var line = parts.joined(separator: "; ") + "."
        var facts = [run.model, Duration.seconds(run.seconds).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated))]
        if let cost = run.cost { facts.append(cost < 0.01 ? "under 1¢" : cost.formatted(.currency(code: "USD"))) }
        line += " " + facts.joined(separator: " · ")
        if run.stopped { line += " · stopped after \(asked) files" }
        let failed = run.calls.filter { $0.error != nil && $0.error != "stopped" }
        if !failed.isEmpty { line += " · \(failed.flatMap(\.files).count) files not asked: \(failed[0].error!)" }
        return line
    }
}

/// The sheet before a run: what Suggest Places does and sends, the model, and the key when none is kept yet.
final class FilingAskSheet: NSViewController {
    struct Answer {
        var choice: OpenAIFiling.Choice
        /// A key typed now; nil to keep the one in the Keychain.
        var key: String?
        /// New loose files are asked about without pressing Suggest Places.
        var automatic: Bool
    }

    var onDone: ((Answer?) -> Void)?
    let choice: OpenAIFiling.Choice
    let hasKey: Bool
    let looseCount: Int
    let automatic: Bool
    /// What the run is about, when not the loose files ("1 dropped file.").
    let subject: String?
    let modelPopup = NSPopUpButton()
    let automaticBox = NSButton(checkboxWithTitle: "Suggest automatically for new files", target: nil, action: nil)
    let keyField = NSSecureTextField()
    let suggestButton = NSButton(title: "Suggest Places", target: nil, action: nil)
    let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)

    static let models: [(OpenAIFiling.Choice, String)] = [
        (.best, "gpt-6.2-sol: the most accurate (about 20¢ per 100 files)"),
        (.cheaper, "gpt-6-luna: cheaper (about 1¢ per 100 files)"),
    ]

    init(choice: OpenAIFiling.Choice, hasKey: Bool, looseCount: Int, automatic: Bool = true, subject: String? = nil) {
        self.subject = subject
        self.choice = choice
        self.hasKey = hasKey
        self.looseCount = looseCount
        self.automatic = automatic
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

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 300))
        let title = NSTextField(labelWithString: "Suggest places for your loose files")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let body = NSTextField(wrappingLabelWithString: subject
            ?? "\(looseCount == 1 ? "1 loose file" : "\(looseCount) loose files") in Downloads and on the Desktop.")
        let sent = NSTextField(wrappingLabelWithString: "OpenAI sees your folder names and each file’s first words.")
        sent.toolTip = "Every request and answer is kept in Filing Runs."
        sent.textColor = .secondaryLabelColor
        sent.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for (choice, label) in Self.models {
            modelPopup.addItem(withTitle: label)
            modelPopup.lastItem?.representedObject = choice.rawValue
        }
        modelPopup.selectItem(at: Self.models.firstIndex { $0.0 == choice } ?? 0)
        keyField.placeholderString = hasKey ? "Kept in your Keychain (type a new key to change it)" : "Paste your OpenAI API key"
        keyField.target = self
        keyField.action = #selector(keyChanged(_:))
        keyField.delegate = self
        let modelLabel = NSTextField(labelWithString: "Model:")
        let keyLabel = NSTextField(labelWithString: "OpenAI key:")
        for label in [modelLabel, keyLabel] { label.alignment = .right }
        automaticBox.state = automatic ? .on : .off
        let grid = NSGridView(views: [[modelLabel, modelPopup], [keyLabel, keyField], [NSGridCell.emptyContentView, automaticBox]])
        grid.rowSpacing = 10
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        keyField.widthAnchor.constraint(equalToConstant: 340).isActive = true
        suggestButton.keyEquivalent = "\r"
        suggestButton.target = self
        suggestButton.action = #selector(confirm(_:))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        for view in [title, body, sent, grid, suggestButton, cancelButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            body.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10),
            body.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            sent.topAnchor.constraint(equalTo: body.bottomAnchor, constant: 8),
            sent.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            sent.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            grid.topAnchor.constraint(equalTo: sent.bottomAnchor, constant: 16),
            grid.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: body.trailingAnchor),
            suggestButton.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 20),
            suggestButton.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            suggestButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
            cancelButton.centerYAnchor.constraint(equalTo: suggestButton.centerYAnchor),
            cancelButton.trailingAnchor.constraint(equalTo: suggestButton.leadingAnchor, constant: -10),
            root.widthAnchor.constraint(equalToConstant: 520),
        ])
        view = root
        keyChanged(nil)
    }

    @objc func keyChanged(_ sender: Any?) {
        suggestButton.isEnabled = (hasKey || !keyField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty) && looseCount > 0
    }

    @objc func confirm(_ sender: Any?) {
        keyChanged(nil)
        guard suggestButton.isEnabled else { return }
        let picked = (modelPopup.selectedItem?.representedObject as? String).flatMap(OpenAIFiling.Choice.init(rawValue:)) ?? .best
        let typed = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        onDone?(Answer(choice: picked, key: typed.isEmpty ? nil : typed, automatic: automaticBox.state == .on))
    }

    @objc func cancel(_ sender: Any?) {
        onDone?(nil)
    }
}

extension FilingAskSheet: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) { keyChanged(nil) }
}
