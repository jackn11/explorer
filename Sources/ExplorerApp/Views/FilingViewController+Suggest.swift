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
        // The person asked for this: a key they refused the Keychain's dialog for may be asked about once more.
        asking.setup.askAgain()
        if asking.setup.service() == nil {
            askFirst(about: files)
        } else {
            startSuggesting(about: files)
        }
    }

    /// The sheet, then a run: about `files` when some were dropped, else about the loose files.
    func askFirst(about files: [URL]) {
        guard suggesting == nil, let asking = services.filing?.asking, let window = view.window else { return }
        // What is loose: the files, and the folders too (each asked about with what is in it).
        let loose = files.isEmpty ? FilingAutopilot.looseItems(home: asking.home) : []
        let folders = loose.filter { Self.isFolder(HomeSurvey.url(of: $0.path, home: asking.home)) }.count
        let count = files.isEmpty ? loose.count : files.count
        var subject: String? = files.isEmpty ? nil : (files.count == 1 ? "1 dropped item." : "\(files.count) dropped items.")
        if folders > 0 {
            let fileCount = loose.count - folders
            subject = (fileCount > 0 ? "\(fileCount) loose file\(fileCount == 1 ? "" : "s") and " : "")
                + "\(folders) loose folder\(folders == 1 ? "" : "s") in Downloads and on the Desktop."
        }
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
        let money = asking.money
        suggestingLine = "Reading your folders…"
        progressBar.isIndeterminate = true
        progressBar.startAnimation(nil)
        bannerLabel.stringValue = ""
        let work = Task.detached { [weak self] () -> FilingRun? in
            // Dropped on the page: only those are read and asked about.
            let only = files.isEmpty ? nil : Set(files.map { HomeSurvey.path(of: $0, home: asking.home) })
            // A run that would cost more than a little is the user's to confirm, with what it would cost. That is
            // told from the counts, before anything is read (reading a large folder of pictures takes a while).
            let paths = only ?? Set(FilingAutopilot.looseItems(home: asking.home).map(\.path))
            let items = FilingAutopilot.itemCounts(home: asking.home, paths: paths).values.reduce(0, +)
            let requests = (items + FilingAssistant.batchSize - 1) / FilingAssistant.batchSize
            let estimate = Double(requests) * money.perRequest(model: model.name)
            if estimate > FilingMoney.confirmAbove {
                guard await self?.confirmCost(requests: requests, estimate: estimate, model: model.name) == true else { return nil }
                await self?.suggestingRead()
            }
            let survey = HomeSurvey.make(home: asking.home, extra: files, only: only, reading: asking.reading)
            if Task.isCancelled { return nil }
            return await FilingAssistant.run(survey: survey, model: model, only: only) { [weak self] progress in
                Task { @MainActor in self?.suggestingProgressed(progress, model: model.name) }
            }
        }
        suggestingWork = work
        suggesting = Task { [weak self] in
            let run = await work.value
            guard let self else { return }
            if let run {
                _ = await filing.proposals.add(run.proposals, insideAsked: Set(run.askedFolders ?? []))
                self.lastRunFile = await asking.runs.keep(run)
                money.record(run, automatic: false)
                self.showBannerMessage(Self.summary(of: run), action: .showRecord)
            } else {
                self.showBannerMessage("Nothing was asked.")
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

    /// After the go-ahead for a costly run: the folders are read now.
    func suggestingRead() {
        suggestingLine = "Reading your folders…"
        render()
    }

    /// Asks before a run that would cost more than a little: how many requests, and about how much. True to go
    /// on.
    func confirmCost(requests: Int, estimate: Double, model: String) async -> Bool {
        suggestingLine = "Waiting for your go-ahead…"
        render()
        let alert = NSAlert()
        alert.messageText = "This takes about \(requests) requests: roughly \(FilingMoney.said(estimate))"
        alert.informativeText = "That is what \(model) usually costs for this much. Nothing moves until you file the suggestions."
        alert.addButton(withTitle: "Suggest Places")
        alert.addButton(withTitle: "Cancel")
        return await services.windows.ask(alert, in: view.window) == .alertFirstButtonReturn
    }

    // MARK: Options: what it has cost, the limit, the runs

    @objc func showOptions(_ sender: NSButton) {
        guard let asking = services.filing?.asking else { return }
        let money = asking.money
        let menu = NSMenu()
        let spent = money.spent()
        let byItself = money.spent(automaticOnly: true)
        let limit = money.limit
        var line = "This month: " + (spent > 0 ? FilingMoney.said(spent) : "nothing spent")
        if byItself > 0 { line += limit > 0 ? " (\(FilingMoney.said(byItself)) of \(FilingMoney.said(limit)) by itself)" : " (\(FilingMoney.said(byItself)) by itself)" }
        let header = NSMenuItem(title: line, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        let automatic = NSMenuItem(title: "Suggest Automatically for New Files", action: #selector(toggleAutomatic(_:)), keyEquivalent: "")
        automatic.target = self
        automatic.state = asking.setup.automatic() ? .on : .off
        menu.addItem(automatic)
        let limits = NSMenuItem(title: "Limit for Automatic Suggestions", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for amount in FilingMoney.limits {
            let item = NSMenuItem(title: amount > 0 ? "\(FilingMoney.said(amount)) a Month" : "No Limit", action: #selector(chooseLimit(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = amount
            item.state = amount == limit ? .on : .off
            submenu.addItem(item)
        }
        limits.submenu = submenu
        menu.addItem(limits)
        if let folder = asking.runs.folder {
            menu.addItem(.separator())
            let runs = NSMenuItem(title: "Show Filing Runs", action: #selector(showRuns(_:)), keyEquivalent: "")
            runs.target = self
            runs.representedObject = folder
            menu.addItem(runs)
        }
        services.windows.popUp(menu, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    @objc func toggleAutomatic(_ sender: NSMenuItem) {
        guard let setup = services.filing?.asking?.setup else { return }
        setup.saveAutomatic(!setup.automatic())
    }

    @objc func chooseLimit(_ sender: NSMenuItem) {
        guard let amount = sender.representedObject as? Double, let money = services.filing?.asking?.money else { return }
        money.limit = amount
        // A limit raised lets waiting items be asked about at the next look.
        money.note = nil
        render()
    }

    @objc func showRuns(_ sender: NSMenuItem) {
        guard let folder = sender.representedObject as? URL else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        (view.window?.windowController as? BrowserWindowController)?.open(.folder(folder))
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

    /// One line on what a run did: how many loose files and folders got a place, how many are best left, what in
    /// folders goes elsewhere, what it took and cost, and what went wrong when something did.
    static func summary(of run: FilingRun) -> String {
        let top = run.proposals.filter { $0.inside == nil }
        let placed = top.filter { $0.action != .leave }.count
        let left = top.count - placed
        let inside = run.proposals.count - top.count
        let asked = run.calls.filter { $0.reply != nil }.flatMap(\.files).count
        if asked == 0 {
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
        if run.stopped { line += " · stopped after \(asked) files" }
        if let unanswered = run.unanswered, !unanswered.isEmpty { line += " · \(unanswered.count) got no answer" }
        let failed = run.calls.filter { $0.error != nil && $0.error != "stopped" }
        if !failed.isEmpty { line += " · \(failed.flatMap(\.files).count) files not asked: \(failed[0].error!)" }
        return line
    }
}
