import AppKit
import ExplorerCore
import ExplorerSystem

/// Suggest Places: the filing assistant asked from the Filing page. Pressed with a way of paying set up, it asks at
/// once; only while none is (the first time, or when the Keychain refused the key) a sheet (`FilingAskSheet`) comes
/// first, taking how the asking is paid for (what is sent, and to whom, is said in the README; the sheet's own line
/// about it was taken out). The same sheet, Payment and Model,
/// is what the round button beside Suggest Places opens, for changing that later. The run reads the home off the main thread and asks about the
/// loose files a batch at a time, with its progress and Stop on the page; its suggestions join To Review, and the
/// run is kept whole (what was sent and what came back), which the banner's Show Record opens.
///
/// The run is the app's (`FilingRunner`), not the page's: this page starts it, shows it while it is under way
/// (also one that another page started) and says what it brought. Nothing of the run depends on the page lasting.
extension FilingViewController {
    @objc func suggestClicked(_ sender: Any?) { suggestPlaces(about: []) }

    /// Files dropped on the page: where each belongs is asked at once (after the sheet, when nothing is set up yet).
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
        suggestPlaces(about: files)
    }

    /// What a press of Suggest Places and a drop on the page both do: ask about `files` (dropped, or asked another
    /// place for: `elsewhere`, as `FilingRunner.start` takes it) or, with none, about the loose files, at once where a
    /// way of paying is set up. The sheet comes first only where it is not.
    func suggestPlaces(about files: [URL], elsewhere: [String: [String]] = [:]) {
        guard let asking = services.filing?.asking, !asking.runner.isRunning else { return }
        // The person asked for this, so the Keychain may ask them now: a key they refused its dialog for is asked
        // about once more, and a key an earlier copy of Explorer kept is read here (the suggestions Explorer makes
        // by itself never read it that way). Done before anything else, so that a press with nothing loose is
        // still enough for them.
        asking.setup.askAgain()
        guard asking.setup.service() != nil else {
            // A Deny to the dialog just now stands: the sheet does not ask the same again.
            showSheet(.run, about: files, elsewhere: elsewhere, asksAgain: false)
            return
        }
        if files.isEmpty, FilingAutopilot.looseItems(home: asking.home).isEmpty {
            showBannerMessage("No loose files in Downloads or on the Desktop.")
            return
        }
        startSuggesting(about: files, elsewhere: elsewhere)
    }

    /// The round button beside Suggest Places: Payment and Model, the sheet for how suggestions are paid for, which
    /// model makes them, whether they are also made automatically and the month's limit for those, with what this
    /// month has cost and the record of runs. It keeps what is chosen and asks nothing.
    @objc func showPaymentAndModel(_ sender: Any?) {
        showSheet(.options, about: [])
    }

    /// The sheet: before a run (then a run about `files` when some were dropped, else about the loose files), or
    /// for its options. `asksAgain` false: the Keychain was asked just now, and a refusal then stands.
    func showSheet(_ purpose: FilingAskSheet.Purpose, about files: [URL], elsewhere: [String: [String]] = [:], asksAgain: Bool = true) {
        guard let asking = services.filing?.asking, let window = view.window, window.attachedSheet == nil else { return }
        if purpose == .run, asking.runner.isRunning { return }
        // What is loose: the files, and the folders too (each asked about with what is in it). Opened for its
        // options, the sheet is about no files.
        let loose = files.isEmpty && purpose == .run ? FilingAutopilot.looseItems(home: asking.home) : []
        let folders = loose.filter { Self.isFolder(HomeSurvey.url(of: $0.path, home: asking.home)) }.count
        let count = files.isEmpty ? loose.count : files.count
        let noun = elsewhere.isEmpty ? "dropped item" : "item"
        var subject: String? = files.isEmpty ? nil : (files.count == 1 ? "1 \(noun)." : "\(files.count) \(noun)s.")
        if folders > 0 {
            let fileCount = loose.count - folders
            subject = (fileCount > 0 ? "\(fileCount) loose file\(fileCount == 1 ? "" : "s") and " : "")
                + "\(folders) loose folder\(folders == 1 ? "" : "s") in Downloads and on the Desktop."
        }
        let workspace = services.workspace
        let money = asking.money
        let spent = money.spent()
        var runs: (() -> Void)?
        if let folder = asking.runs.folder { runs = { [weak self] in self?.showRuns(folder) } }
        let sheet = FilingAskSheet(setup: asking.setup, credit: asking.credit, looseCount: count, subject: subject, purpose: purpose,
                                   asksAgain: asksAgain, limit: money.limit, spent: spent, showRuns: runs,
                                   openPage: { workspace.open([$0], withApplicationAt: nil) })
        sheet.onDone = { [weak self, weak window, weak sheet] answer in
            if let sheetWindow = sheet?.view.window, let window { window.endSheet(sheetWindow) }
            guard let self, let answer else { return }
            guard answer.save(to: asking.setup) else {
                self.showBannerMessage("The key could not be kept in your Keychain.")
                return
            }
            if let limit = answer.limit {
                // The note a press left when the old limit was reached goes once the limit is no longer reached.
                let pressNote = Self.limitNote(money.limit)
                money.limit = limit
                // A limit raised lets waiting items be asked about at the next look.
                money.note = nil
                // Still reached, it stays, naming the limit there is now.
                if self.noteLabel.stringValue == pressNote {
                    self.noteLabel.stringValue = money.isReached() ? Self.limitNote(limit) : ""
                    self.noteLabel.toolTip = self.noteLabel.stringValue.isEmpty ? nil : self.noteLabel.stringValue
                }
            }
            // What is set up decides the button's title.
            self.render()
            // Suggest Places pressed in the sheet is a press like the page's: a key the Keychain refused the
            // dialog for is asked about once more. (The sheet offers the kept key though it was refused, and
            // the run it started found no key and said one was needed.)
            if purpose == .run {
                self.services.filing?.asking?.setup.askAgain()
                self.startSuggesting(about: files, elsewhere: elsewhere)
            }
        }
        let sheetWindow = NSWindow(contentViewController: sheet)
        // Swift owns it: AppKit must not release it a second time when it closes.
        sheetWindow.isReleasedWhenClosed = false
        window.beginSheet(sheetWindow)
    }

    /// Runs the assistant with what is set up (the server, key and model), about `files` (dropped on the page) or, when there are
    /// none, about the loose files. Its suggestions join To Review when it ends, whether or not this page is still there.
    func startSuggesting(about files: [URL] = [], elsewhere: [String: [String]] = [:]) {
        guard let filing = services.filing, let asking = filing.asking, !asking.runner.isRunning else { return }
        guard let service = asking.setup.service() else {
            // A key that is kept and was not given (Deny in the Keychain's dialog) is not a key that is missing.
            let setup = asking.setup
            let kept: FilingKeychain.Item = setup.choice().provider == .credit ? .creditKey : .ownKey
            showBannerMessage(setup.has(kept) ? "The Keychain did not give Explorer its key. Press Suggest Places to be asked again."
                                              : "Suggest Places needs credit or a key first.")
            return
        }
        // One limit for every run: once this month's runs have cost it, a press asks nothing either.
        if asking.money.isReached() {
            showBannerMessage(Self.limitNote(asking.money.limit))
            return
        }
        let started = asking.runner.start(filing: filing, asking: asking, service: service, files: files, elsewhere: elsewhere) { [weak self] requests, estimate, model in
            // Asked on the page that started the run; with that page gone there is nobody to ask, and nothing is spent.
            await self?.confirmCost(requests: requests, estimate: estimate, model: model) ?? false
        }
        guard started else {
            showBannerMessage("Explorer is already asking about new files; their suggestions will show here.")
            return
        }
        // What the banner said before (the last filing and its Undo, the last run) goes with it.
        showBannerMessage("")
        runChanged()
    }

    /// What the run a person started is doing, shown on this page whichever page started it; and what a run
    /// brought that ended with no page to say so.
    func runChanged() {
        guard isViewLoaded, let runner else { return }
        if let progress = runner.progress {
            progressBar.isIndeterminate = !progress.counted
            if progress.counted {
                progressBar.maxValue = Double(max(1, progress.total))
                progressBar.doubleValue = Double(progress.done)
            }
            progressBar.startAnimation(nil)
            follow(runner)
        } else if suggesting == nil {
            showEnding(of: runner)
        }
        // A step of a run that is already showing changes its line and its bar only. The lists are left as they
        // are: filled again they lose what is selected in them, and steps come several a second while a model
        // writes its answers.
        if runner.progress != nil, !progressBar.isHidden {
            infoLabel.stringValue = suggestingLine
            return
        }
        keepingSelections { render() }
    }

    /// Waits for the run under way to end, then shows what it brought. The run is kept by the runner: this is
    /// only the page's own showing, so a page that is gone by then loses nothing.
    private func follow(_ runner: FilingRunner) {
        guard suggesting == nil, let finishing = runner.finishing else { return }
        suggesting = Task { [weak self] in
            await finishing.value
            // (A page closed in the meantime leaves the run's ending to the page shown next.)
            guard let self, !Task.isCancelled else { return }
            self.suggesting = nil
            self.progressBar.stopAnimation(nil)
            self.showEnding(of: runner)
            if self.mode != .review { self.setMode(.review) }
            self.reload()
            // The run's last suggestions land as it ends, and their arrival may begin a reading of its own while
            // this one is under way (`showArrivals`), which leaves the earlier reading with nothing to show: the
            // page shows the run whole once the latest reading is done.
            var waited: Task<Void, Never>?
            while let latest = self.loading, latest != waited {
                waited = latest
                await latest.value
            }
        }
    }

    /// The banner for a run that ended, on the first page to look.
    private func showEnding(of runner: FilingRunner) {
        switch runner.takeEnding() {
        case .ran(let run, let record)?:
            lastRunFile = record
            showBannerMessage(Self.summary(of: run), action: .showRecord)
        case .nothing?:
            showBannerMessage("Nothing was asked.")
        case nil:
            break
        }
    }

    /// What a press says when this month's runs have cost the limit: "This month’s limit of $10 is reached."
    static func limitNote(_ limit: Double) -> String {
        let line = FilingMoney.reached(limit)
        return line.prefix(1).uppercased() + line.dropFirst() + "."
    }

    /// Asks before a run that would cost more than a little: how many requests, and about how much. True to go
    /// on.
    func confirmCost(requests: Int, estimate: Double, model: String) async -> Bool {
        let alert = NSAlert()
        alert.messageText = "This takes about \(requests) request\(requests == 1 ? "" : "s"): roughly \(FilingMoney.said(estimate))"
        alert.informativeText = "That is what \(model) usually costs for this much. Nothing moves until you file the suggestions."
        alert.addButton(withTitle: "Suggest Places")
        alert.addButton(withTitle: "Cancel")
        return await services.windows.ask(alert, in: view.window) == .alertFirstButtonReturn
    }

    // MARK: The record of runs

    /// The folder of kept runs, shown in this window (Payment and Model has closed by then, keeping what was chosen).
    func showRuns(_ folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        (view.window?.windowController as? BrowserWindowController)?.open(.folder(folder))
    }

    @objc func stopSuggesting(_ sender: Any?) {
        runner?.stop()
    }

    @objc func showRunRecord(_ sender: Any?) {
        guard let file = lastRunFile else { return }
        (view.window?.windowController as? BrowserWindowController)?.open(.folder(file.deletingLastPathComponent()), selecting: [file])
    }

    /// Says one line, in place of whatever was said before: in the banner when it comes with a button (Undo, Show
    /// Record), otherwise as the note at the right-hand end of the line under the switch.
    func showBannerMessage(_ text: String, action: BannerAction = .none) {
        let inBanner = action != .none
        bannerAction = action
        bannerLabel.stringValue = inBanner ? text : ""
        noteLabel.stringValue = inBanner ? "" : text
        noteLabel.toolTip = noteLabel.stringValue.isEmpty ? nil : noteLabel.stringValue
        renderBanner()
    }

    /// One line on what a run did: how many loose files and folders got a place, how many are best left, what in
    /// folders goes elsewhere, what it took and cost, and what went wrong when something did.
    static func summary(of run: FilingRun) -> String {
        let top = run.proposals.filter { $0.inside == nil }
        let placed = top.filter { $0.action != .leave }.count
        let left = top.count - placed
        let inside = run.proposals.count - top.count
        let asked = run.calls.flatMap(\.answered).count
        // Nothing asked, and nothing kept of an answer that was stopped while it was being written.
        if asked == 0 && run.proposals.isEmpty {
            let error = run.calls.compactMap(\.error).first { $0 != "stopped" }
            return error.map { "The model could not be asked: \($0)" } ?? "Stopped before anything was asked."
        }
        // "files" where only files were asked about; "items" with folders among them.
        let word = (run.insideItems ?? 0) > 0 || top.contains { FilingViewController.isFolder($0.itemURL) } ? "item" : "file"
        var parts = ["Suggested places for \(placed) of \(run.looseFiles) \(word)\(run.looseFiles == 1 ? "" : "s")"]
        if inside > 0 { parts.append(inside == 1 ? "1 item inside a folder goes elsewhere" : "\(inside) items inside folders go elsewhere") }
        if left > 0 { parts.append("\(left) best left where \(left == 1 ? "it is" : "they are")") }
        var line = parts.joined(separator: "; ") + "."
        var facts = [run.model, Duration.seconds(run.seconds).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated))]
        if let cost = run.cost { facts.append(FilingMoney.said(cost)) }
        line += " " + facts.joined(separator: " · ")
        if run.stopped { line += asked > 0 ? " · stopped after \(asked) files" : " · stopped" }
        if let unanswered = run.unanswered, !unanswered.isEmpty { line += " · \(unanswered.count) got no answer" }
        // What a failed request asked about, unless a later request was answered for it (the smaller requests
        // after a large one that the server would not take).
        let notAsked = run.filesNotAsked
        if !notAsked.isEmpty, let failed = run.calls.first(where: { $0.error != nil && $0.error != "stopped" && $0.files.contains(notAsked[0]) }) {
            line += " · \(notAsked.count) files not asked: \(failed.error ?? "")"
        }
        return line
    }
}
