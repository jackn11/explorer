import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

extension UITests {
    /// Pictures of the Filing page, to be looked at before anyone else sees it: To Review with suggestions for
    /// a made-up Downloads folder (and the foot of its list, with what is left where it is closed and opened),
    /// the page after filing them, and History. The window is Explorer's real one
    /// over the README's made-up home (`DemoFiles`), drawn behind the desktop picture as every picture test's.
    ///
    /// Runs only when the pictures folder is named `filing-pictures`. The made-up files are written to
    /// `/Users/Shared/Explorer Demo` and taken away afterwards; the test refuses to run if that folder is there.
    ///
    /// The README's picture of the page is taken here too, when the README's pictures are (the folder named
    /// `readme-pictures`, `scripts/readme-pictures.sh`): To Review alone, as `6-filing`, in a window of the size
    /// of the README's other pictures.
    @Suite(.serialized) struct FilingPictures {
        nonisolated static var requested: Bool {
            (ProcessInfo.processInfo.environment["EXPLORER_SNAPSHOT_DIR"] ?? "").hasSuffix("filing-pictures")
        }

        nonisolated static var forReadme: Bool { ReadmePictures.requested }

        @Test(.enabled(if: HiddenWindows.picturesPossible && (FilingPictures.requested || FilingPictures.forReadme)))
        func picturesOfTheFilingPage() async throws {
            let fm = FileManager.default
            let root = ReadmePictures.root
            guard !fm.fileExists(atPath: root.path) else {
                Issue.record("\(root.path) is there already; it is left alone")
                return
            }
            defer {
                HiddenWindows.closeAll()
                try? fm.removeItem(at: root)
            }
            try DemoFiles.make(at: root)
            let documents = root.appendingPathComponent("Documents", isDirectory: true)
            let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
            for (name, text) in [("Water Bill November.pdf", "water"), ("Plumber Invoice.pdf", "plumber"), ("Pasta Sauce.txt", "tomatoes, garlic"),
                                 ("Explorer Setup.dmg", "installer"), ("scan0042.pdf", "")] {
                try text.write(to: downloads.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
            try DemoFiles.picture(top: .systemTeal, bottom: .systemBlue, land: .systemGreen, water: true)
                .write(to: downloads.appendingPathComponent("IMG_2041.png"))

            let sidebar = FixtureSidebarContent(ReadmePictures.sidebar(), allTags: ReadmePictures.tags)
            var settings = BrowserSettings()
            settings.sidebarWidth = 220
            settings.showsPreviewPane = false
            let world = TestWorld(settings: settings)
            let volumes = VolumeMonitor()
            volumes.start()
            let tagColors = FinderTagColors(content: sidebar)
            world.services.sources = LiveSources(volumes: volumes, tagColors: tagColors)
            world.services.icons = SystemIcons()
            world.services.places = SidebarPlaces(content: sidebar, home: root)
            world.services.tagColors = tagColors
            world.services.components = LiveComponents(sidebarContent: sidebar, volumes: volumes, home: root)
            let trashFolder = world.trash.folder
            // Suggest Places asks a stand-in that takes two seconds and answers for the files written below.
            let model = PictureModel()
            let asking = FilingAsking(home: root, reading: .bytes, runs: FilingRunStore(folder: root.appendingPathComponent("Library/Filing Runs")),
                                      setup: .inMemory(key: "sk-picture"), model: { _ in model })
            let records = FilingRecords(changes: ChangeLog(), proposals: ProposalStore(), trashFolders: { [trashFolder] }, asking: asking)
            world.services.useFiling(records)

            func file(_ name: String) -> URL { downloads.appendingPathComponent(name) }
            let bills = documents.appendingPathComponent("Bills", isDirectory: true)
            let travel = documents.appendingPathComponent("Travel/Lisbon", isDirectory: true)
            await records.proposals.add([
                Proposal(by: "Assistant", item: file("Water Bill November.pdf"), action: .move, to: bills, reason: "A household bill"),
                Proposal(by: "Assistant", item: file("Plumber Invoice.pdf"), action: .move, to: bills, reason: "An invoice for work on the house"),
                Proposal(by: "Assistant", item: file("Lisbon Map.pdf"), action: .move, to: travel, reason: "Map for the Lisbon trip"),
                Proposal(by: "Assistant", item: file("Pasta Sauce.txt"), action: .move, to: documents.appendingPathComponent("Recipes"),
                         reason: "A recipe, like the others there"),
                Proposal(by: "Assistant", item: file("IMG_2041.png"), action: .move, to: documents.appendingPathComponent("Photos"),
                         reason: "A photo of the lake, like Lake.png"),
                Proposal(by: "Assistant", item: file("Concert Tickets.pdf"), action: .move, to: documents, reason: "Tickets for a concert"),
                Proposal(by: "Assistant", item: file("Explorer Setup.dmg"), action: .trash, reason: "Installer of an app that is installed"),
                Proposal(by: "Assistant", item: file("scan0042.pdf"), action: .leave, reason: "Nothing readable in it"),
            ])

            let controller = BrowserWindowController(services: world.services, location: .filing, places: SystemPlaces(home: root))
            let window = try #require(controller.window as? ExplorerWindow)
            window.appearance = NSAppearance(named: .aqua)
            window.setContentSize(NSSize(width: Self.forReadme ? 1000 : 1100, height: 670))
            try HiddenWindows.show(window, .belowDesktop)
            window.drawAsFocusedWindow()
            let page = try #require(controller.content as? FilingViewController)
            await page.loading?.value

            func take(_ name: String, settling: Double = 2) async throws {
                window.drawAsFocusedWindow()
                await HiddenWindows.settle(settling)
                func overlay(_ view: NSView) {
                    (view as? NSScrollView)?.scrollerStyle = .overlay
                    view.subviews.forEach(overlay)
                }
                if let frame = window.contentView?.superview { overlay(frame) }
                await HiddenWindows.settle(0.5)
                try HiddenWindows.checkNothingVisible()
                try HiddenWindows.saveSnapshot(window, named: name)
            }

            // To Review: the concert tickets unticked, as the user would before filing.
            let tickets = try #require(page.proposals.first { $0.itemURL.lastPathComponent == "Concert Tickets.pdf" })
            page.setTicked([tickets.id], false)
            if Self.forReadme {
                try await take("6-filing")
                return
            }
            try await take("filing-1-review")

            // What is left where it is, at the foot of the list: closed as the page opens, then opened.
            page.reviewTable.scrollRowToVisible(page.reviewTable.numberOfRows - 1)
            try await take("filing-1b-left-closed")
            page.setShowsLeft(true)
            page.reviewTable.scrollRowToVisible(page.reviewTable.numberOfRows - 1)
            try await take("filing-1c-left-open")
            page.setShowsLeft(false)

            // Filed: the banner with Undo, and what is left to review.
            page.fileTicked(nil)
            await page.working?.value
            try await take("filing-2-filed")

            // History.
            page.setMode(.history)
            page.reload()
            await page.loading?.value
            try await take("filing-3-history")
            // One change selected: its buttons, in the row at the top, wake up.
            page.historyTable.selectRowIndexes([3], byExtendingSelection: false)
            try await take("filing-3-history-selected")
            // Narrower windows: the filter narrows, then goes, before a button does; then Put Back All goes.
            for (width, name) in [(820, "a-filter-narrowed"), (700, "b-no-filter"), (590, "c-put-back-only")] {
                window.setContentSize(NSSize(width: width, height: 670))
                try await take("filing-3-history-narrow-" + name)
            }
            page.setMode(.review)
            page.render()
            try await take("filing-3-review-narrow")
            window.setContentSize(NSSize(width: 1100, height: 670))
            page.setMode(.history)
            page.render()
            page.historyTable.deselectAll(nil)
            try await take("filing-3-history-wide-again")

            // Suggest Places: the sheet in each of its states, as the page shows it.
            let offer = FilingCreditClient.Offer(
                server: URL(string: "https://openrouter.ai/api/v1")!, factor: 1.5,
                models: [.init(id: "openai/gpt-6.2-sol", name: "Most accurate", about: "", input: 2.0, cached: 0.10, output: 10.0),
                         .init(id: "openai/gpt-6-luna", name: "Cheaper", about: "", input: 0.10, cached: 0.01, output: 0.50)],
                topUps: [500, 1000, 2000])
            func desk(_ account: FilingCreditClient.Account?) -> FilingCreditDesk {
                FilingCreditDesk(offer: { offer }, account: { account }, buy: { _ in URL(string: "https://pay.example/c/1")! })
            }
            func picture(_ name: String, _ sheet: FilingAskSheet, _ arrange: (FilingAskSheet) -> Void = { _ in }) async throws {
                sheet.loadViewIfNeeded()
                await sheet.creditWork?.value
                arrange(sheet)
                let sheetWindow = ExplorerWindow(contentRect: NSRect(origin: .zero, size: sheet.view.fittingSize), styleMask: [.titled, .fullSizeContentView],
                                                 backing: .buffered, defer: false)
                sheetWindow.isReleasedWhenClosed = false
                sheetWindow.contentViewController = sheet
                sheetWindow.titleVisibility = .hidden
                sheetWindow.titlebarAppearsTransparent = true
                sheetWindow.appearance = NSAppearance(named: .aqua)
                try HiddenWindows.show(sheetWindow, .belowDesktop)
                await HiddenWindows.settle(1)
                try HiddenWindows.checkNothingVisible()
                try HiddenWindows.saveSnapshot(sheetWindow, named: name)
                sheetWindow.orderOut(nil)
            }
            // Suggesting automatically is ticked until the user unticks it, as in the app.
            let newcomer = FilingSetup.inMemory(choice: FilingChoice(), automatic: true)
            try await picture("filing-4-sheet-credit-none", FilingAskSheet(setup: newcomer, credit: desk(nil), looseCount: 5))
            let paid = FilingCreditClient.Account(leftCents: 412, boughtCents: 500, key: "sk-picture", offer: offer)
            try await picture("filing-4-sheet-credit-some", FilingAskSheet(setup: newcomer, credit: desk(paid), looseCount: 5))
            try await picture("filing-4-sheet-own-key", FilingAskSheet(setup: newcomer, credit: desk(nil), looseCount: 5)) { sheet in
                sheet.providerControl.selectedSegment = 1
                sheet.somethingChanged(nil)
            }
            try await picture("filing-4-sheet-other-server", FilingAskSheet(setup: newcomer, credit: desk(nil), looseCount: 5)) { sheet in
                sheet.providerControl.selectedSegment = 1
                sheet.serverPopup.selectItem(at: 2)
                sheet.serverChanged(nil)
                sheet.addressField.stringValue = "http://localhost:11434/v1"
                sheet.ownModelField.stringValue = "a-model-on-this-mac"
                sheet.somethingChanged(nil)
            }
            try await picture("filing-4-sheet-no-credit-service", FilingAskSheet(setup: newcomer, credit: nil, looseCount: 5))
            // While the credit service sells nothing yet: what a newcomer is shown first, and credit when they look.
            let closed = FilingCreditDesk(
                offer: { throw FilingCreditClient.Failure.refused(status: 503, code: "not_open", message: "Explorer Credit is not open yet.") },
                account: { nil }, buy: { _ in URL(string: "https://pay.example/c/1")! })
            try await picture("filing-4-sheet-credit-not-open-first", FilingAskSheet(setup: newcomer, credit: closed, looseCount: 5))
            try await picture("filing-4-sheet-credit-not-open", FilingAskSheet(setup: newcomer, credit: closed, looseCount: 5)) { sheet in
                sheet.providerControl.selectedSegment = 0
                sheet.somethingChanged(nil)
            }
            // Payment and Model, what the round button beside Suggest Places opens: the same sheet for someone set up,
            // which keeps what is chosen, with automatic suggestions on, the month's spend and the record of runs.
            let onCredit = FilingSetup.inMemory(choice: FilingChoice(provider: .credit), automatic: true, creditAccount: "xc_picture",
                                                creditKey: "sk-picture", offer: offer)
            let spent = 0.42
            try await picture("filing-4-sheet-options-credit", FilingAskSheet(setup: onCredit, credit: desk(paid), looseCount: 0, purpose: .options,
                                                                            limit: 10, spent: spent, showRuns: {}))
            let ownKey = FilingSetup.inMemory(key: "sk-picture", choice: FilingChoice(provider: .ownKey), automatic: true, offer: offer)
            try await picture("filing-4-sheet-options-own-key", FilingAskSheet(setup: ownKey, credit: desk(nil), looseCount: 0, purpose: .options,
                                                                             limit: 10, spent: spent, showRuns: {}))
            // Automatic suggestions off: the limit waits for the box.
            let manual = FilingSetup.inMemory(choice: FilingChoice(provider: .credit), automatic: false, creditAccount: "xc_picture",
                                              creditKey: "sk-picture", offer: offer)
            try await picture("filing-4-sheet-options-automatic-off", FilingAskSheet(setup: manual, credit: desk(paid), looseCount: 0,
                                                                                   purpose: .options, limit: 10, spent: spent, showRuns: {}))

            // New loose files and folders, then the page while it asks, and after: a folder that goes whole to a
            // new place with one file in it that belongs elsewhere, a folder whose contents join a kept one, an
            // exact copy for the Trash, and a suggestion of the Trash for something that is no copy (flagged).
            for (name, text) in [("Electricity bill October.pdf", "Electricity bill for October"), ("Hotel Lisbon booking.pdf", "Hotel booking, Lisbon"),
                                 ("Pasta Sauce copy.txt", "tomatoes, garlic"), ("Old Installer.dmg", "installer"),
                                 ("Porto trip/Tickets.pdf", "Train tickets to Porto"), ("Porto trip/Map.pdf", "Map of Porto"),
                                 ("Porto trip/Gas bill.pdf", "Gas bill for October"), ("Porto trip/Day 1/IMG_0001.jpg", "Picture: a bridge"),
                                 ("Recipes from Ana/Lemon cake.txt", "lemons, flour"), ("Recipes from Ana/Bean soup.txt", "beans, onion")] {
                let url = downloads.appendingPathComponent(name)
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try text.write(to: url, atomically: true, encoding: .utf8)
            }
            // Suggest Places pressed with a key set up: no sheet, the run starts at once. Its first seconds, in a
            // window of 1000 points and in a narrow one; the stand-in takes twelve seconds here, so that the run is
            // still under way in every picture of it.
            model.delay = .seconds(12)
            window.setContentSize(NSSize(width: 1000, height: 670))
            // Pressed where the button is, on To Review; the banner of the filing above is still up until then.
            page.setMode(.review)
            page.render()
            try await take("filing-5-before-the-press", settling: 0.5)
            page.suggestClicked(nil)
            try await take("filing-5a-asking-at-once", settling: 0.3)
            try await take("filing-5b-asking-two-seconds-in", settling: 1)
            window.setContentSize(NSSize(width: 590, height: 670))
            try await take("filing-5c-asking-narrow", settling: 1)
            window.setContentSize(NSSize(width: 1100, height: 670))
            try await take("filing-5-asking", settling: 1)
            await page.suggesting?.value
            model.delay = .seconds(2)
            try await take("filing-6-suggested")

            // Filed: the folders went too, and the banner says what was done.
            page.fileTicked(nil)
            await page.working?.value
            try await take("filing-7-folders-filed")

            // What needs no button is said at the end of the line under the switch, below Suggest Places.
            page.showBannerMessage("No loose files in Downloads or on the Desktop.")
            try await take("filing-8-note")
            window.setContentSize(NSSize(width: 700, height: 670))
            try await take("filing-8-note-narrow")
            window.setContentSize(NSSize(width: 1100, height: 670))

            // More than a page: whole groups up to twenty, how many wait after them, and the next page once filed.
            var many: [Proposal] = []
            for (folder, count, stem, why) in [("Bills", 7, "Phone bill", "A household bill"), ("Recipes", 9, "Recipe card", "A recipe"),
                                               ("Garden", 8, "Seed packet", "Notes on the garden"), ("Photos", 4, "IMG_31", "A photo")] {
                for number in 1...count {
                    let url = downloads.appendingPathComponent("\(stem) \(number).pdf")
                    try "\(stem) \(number)".write(to: url, atomically: true, encoding: .utf8)
                    many.append(Proposal(by: "Assistant", item: url, action: .move, to: documents.appendingPathComponent(folder), reason: why))
                }
            }
            await records.proposals.add(many)
            page.showBannerMessage("")
            page.reload()
            await page.loading?.value
            try await take("filing-9-pages")
            page.fileTicked(nil)
            await page.working?.value
            try await take("filing-9b-next-page")
            // The note beside the line's own words, in a narrow window: the words give way before the note.
            page.showBannerMessage("No loose files in Downloads or on the Desktop.")
            window.setContentSize(NSSize(width: 820, height: 670))
            try await take("filing-9c-note-beside-the-line")
            window.setContentSize(NSSize(width: 700, height: 670))
            try await take("filing-9d-note-beside-the-line-narrow")
        }
    }

    /// A model for the pictures: two seconds, then where the files and folders written for them go; whatever else
    /// it is asked about stays where it is, and what is inside a folder goes with the folder.
    nonisolated final class PictureModel: FilingModel, @unchecked Sendable {
        let name = "gpt-6.2-sol"
        /// How long it takes to answer.
        var delay: Duration = .seconds(2)
        let price: (input: Double, cached: Double, output: Double)? = (2.0, 0.1, 10.0)
        static let known: [String: (action: String, to: String, reason: String)] = [
            "Downloads/Electricity bill October.pdf": ("move", "Documents/Bills", "A household bill, like the others"),
            "Downloads/Hotel Lisbon booking.pdf": ("move", "Documents/Travel/Lisbon", "Booking for the Lisbon trip"),
            "Downloads/Pasta Sauce copy.txt": ("trash", "", "A copy of Recipes/Pasta Sauce.txt"),
            "Downloads/Old Installer.dmg": ("trash", "", "An installer that was used"),
            "Downloads/Porto trip/": ("move", "Documents/Travel/Porto", "A new trip, beside Lisbon"),
            "Downloads/Porto trip/Gas bill.pdf": ("move", "Documents/Bills", "A household bill"),
            "Downloads/Recipes from Ana/": ("move", "Documents/Recipes", "Recipes, like the others there"),
        ]

        func answer(_ request: String, schema: Data) async throws -> FilingReply {
            try await Task.sleep(for: delay)
            let asked = request.range(of: "LOOSE FILES\n").map { request[$0.upperBound...].split(separator: "\n").filter { !$0.hasPrefix(" ") }.map(String.init) } ?? []
            let files = asked.compactMap { path -> [String: String]? in
                if let known = Self.known[path] { return ["file": path, "action": known.action, "to": known.to, "reason": known.reason] }
                if path.hasPrefix("Downloads/Porto trip/") || path.hasPrefix("Downloads/Recipes from Ana/") { return nil }
                return ["file": path, "action": "leave", "to": "", "reason": "Unclear what it is"]
            }
            let text = String(decoding: try JSONSerialization.data(withJSONObject: ["files": files]), as: UTF8.self)
            return FilingReply(text: text, model: name, inputTokens: 21_400, cachedTokens: 0, outputTokens: 1_900)
        }
    }
}

extension UITests.FilingPictures {
    /// Pictures of giving suggestions a place of one's own: a page with only files left where they are (no bar
    /// at the foot), closed and opened; that group given a folder, with Change Folder… and the trash button on
    /// the folder's heading; sent to the Trash instead; at the README's width, at a wider one (more of each name)
    /// and at a narrow one.
    @Test(.enabled(if: HiddenWindows.picturesPossible && UITests.FilingPictures.requested))
    func picturesOfGivingSuggestionsAPlace() async throws {
        let fm = FileManager.default
        let root = UITests.ReadmePictures.root
        guard !fm.fileExists(atPath: root.path) else {
            Issue.record("\(root.path) is there already; it is left alone")
            return
        }
        defer {
            HiddenWindows.closeAll()
            try? fm.removeItem(at: root)
        }
        try DemoFiles.make(at: root)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let names = ["Font Pack Installer.dmg", "Explorer Setup.dmg", "Screenshot of the garden at the end of the summer, taken from the kitchen.png"]
        for name in names { try "made up".write(to: downloads.appendingPathComponent(name), atomically: true, encoding: .utf8) }

        let sidebar = FixtureSidebarContent(UITests.ReadmePictures.sidebar(), allTags: UITests.ReadmePictures.tags)
        var settings = BrowserSettings()
        settings.sidebarWidth = 220
        settings.showsPreviewPane = false
        let world = TestWorld(settings: settings)
        let volumes = VolumeMonitor()
        volumes.start()
        let tagColors = FinderTagColors(content: sidebar)
        world.services.sources = LiveSources(volumes: volumes, tagColors: tagColors)
        world.services.icons = SystemIcons()
        world.services.places = SidebarPlaces(content: sidebar, home: root)
        world.services.tagColors = tagColors
        world.services.components = LiveComponents(sidebarContent: sidebar, volumes: volumes, home: root)
        let trashFolder = world.trash.folder
        let records = FilingRecords(changes: ChangeLog(), proposals: ProposalStore(), trashFolders: { [trashFolder] })
        world.services.useFiling(records)
        await records.proposals.add([
            Proposal(by: "Assistant", item: downloads.appendingPathComponent(names[0]), action: .leave, reason: "An installer; unclear if it was used"),
            Proposal(by: "Assistant", item: downloads.appendingPathComponent(names[1]), action: .leave, reason: "An installer; unclear if it was used"),
            Proposal(by: "Assistant", item: downloads.appendingPathComponent(names[2]), action: .leave, reason: "Nothing like it is kept"),
        ])

        let controller = BrowserWindowController(services: world.services, location: .filing, places: SystemPlaces(home: root))
        let window = try #require(controller.window as? ExplorerWindow)
        window.appearance = NSAppearance(named: .aqua)
        window.setContentSize(NSSize(width: 1000, height: 670))
        try HiddenWindows.show(window, .belowDesktop)
        window.drawAsFocusedWindow()
        let page = try #require(controller.content as? FilingViewController)
        await page.loading?.value

        func take(_ name: String) async throws {
            window.drawAsFocusedWindow()
            await HiddenWindows.settle(2)
            func overlay(_ view: NSView) {
                (view as? NSScrollView)?.scrollerStyle = .overlay
                view.subviews.forEach(overlay)
            }
            if let frame = window.contentView?.superview { overlay(frame) }
            await HiddenWindows.settle(0.5)
            try HiddenWindows.checkNothingVisible()
            try HiddenWindows.saveSnapshot(window, named: name)
        }

        // Only files to leave where they are: closed, then opened; no bar at the foot.
        try await take("filing-8-only-left-closed")
        page.setShowsLeft(true)
        try await take("filing-8b-only-left-open")
        // The group given a folder, as Change Folder… does: ticked, with the bar back.
        let ids = page.proposals.map(\.id)
        page.choose(ids, .folder(documents.appendingPathComponent("Installers", isDirectory: true)))
        try await take("filing-9-given-a-folder")
        // Wider: more of each name; narrow: the heading's buttons and the columns give way.
        window.setContentSize(NSSize(width: 1400, height: 670))
        try await take("filing-9b-given-a-folder-wide")
        window.setContentSize(NSSize(width: 700, height: 670))
        try await take("filing-9c-given-a-folder-narrow")
        window.setContentSize(NSSize(width: 1000, height: 670))
        // Sent to the Trash instead, as the trash button does.
        page.choose(ids, .trash)
        try await take("filing-9d-sent-to-trash")
    }
}
