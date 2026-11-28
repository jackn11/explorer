import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

extension UITests {
    /// Pictures of the Filing page, to be looked at before anyone else sees it: To Review with suggestions for
    /// a made-up Downloads folder, the page after filing them, and History. The window is Explorer's real one
    /// over the README's made-up home (`DemoFiles`), drawn behind the desktop picture as every picture test's.
    ///
    /// Runs only when the pictures folder is named `filing-pictures`. The made-up files are written to
    /// `/Users/Shared/Explorer Demo` and taken away afterwards; the test refuses to run if that folder is there.
    @Suite(.serialized) struct FilingPictures {
        nonisolated static var requested: Bool {
            (ProcessInfo.processInfo.environment["EXPLORER_SNAPSHOT_DIR"] ?? "").hasSuffix("filing-pictures")
        }

        @Test(.enabled(if: HiddenWindows.picturesPossible && FilingPictures.requested))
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
            let records = FilingRecords(changes: ChangeLog(), proposals: ProposalStore(), trashFolders: { [trashFolder] })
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
            window.setContentSize(NSSize(width: 1100, height: 670))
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

            // To Review: the concert tickets unticked, as the user would before filing.
            let tickets = try #require(page.proposals.first { $0.itemURL.lastPathComponent == "Concert Tickets.pdf" })
            page.setTicked([tickets.id], false)
            try await take("filing-1-review")

            // Filed: the banner with Undo, and what is left to review.
            page.fileTicked(nil)
            await page.working?.value
            try await take("filing-2-filed")

            // History.
            page.setMode(.history)
            page.reload()
            await page.loading?.value
            try await take("filing-3-history")
        }
    }
}
