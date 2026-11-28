import AppKit
import ExplorerCore
import ExplorerSystem

/// Suggest Places: the filing assistant asked from the Filing page. A sheet (`FilingAskSheet`) says what is sent
/// and to whom, and takes how the asking is paid for; the run reads the home off the main thread and asks about the loose
/// files 40 at a time, with its progress and Stop on the page; its suggestions join To Review, and the run is
/// kept whole (what was sent and what came back), which the banner's Show Record opens.
extension FilingViewController {
    @objc func suggestClicked(_ sender: Any?) { askFirst(about: []) }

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
        guard suggesting == nil, let asking = services.filing?.asking else { return }
        if asking.setup.service() == nil {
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
        let workspace = services.workspace
        let sheet = FilingAskSheet(setup: asking.setup, credit: asking.credit, looseCount: count, subject: subject,
                                   openPage: { workspace.open([$0], withApplicationAt: nil) })
        sheet.onDone = { [weak self, weak window, weak sheet] answer in
            if let sheetWindow = sheet?.view.window, let window { window.endSheet(sheetWindow) }
            guard let self, let answer else { return }
            guard answer.save(to: asking.setup) else {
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

    /// Runs the assistant with what is set up (the server, key and model), about `files` (dropped on the page) or, when there are
    /// none, about the loose files. Its suggestions join To Review when it ends.
    func startSuggesting(about files: [URL] = []) {
        guard suggesting == nil, let filing = services.filing, let asking = filing.asking else { return }
        guard let service = asking.setup.service() else {
            showBannerMessage("Suggest Places needs credit or a key first.")
            return
        }
        guard asking.gate.take() else {
            showBannerMessage("Explorer is already asking about new files; their suggestions will show here.")
            return
        }
        let model = asking.model(service)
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
            return error.map { "The model could not be asked: \($0)" } ?? "Stopped before anything was asked."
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
