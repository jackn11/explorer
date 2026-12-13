import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

extension UITests {
    /// Pictures of Explorer's real window in each view and of a search by meaning, over a folder of
    /// made-up files with a made-up sidebar, so that nothing of whoever runs it is shown. The README shows two
    /// of them, the column view and a search by meaning in columns, and one of the Filing page, which
    /// `FilingPictures` takes in the same run: `scripts/readme-pictures.sh` puts those three in `docs/images`.
    /// The windows stand behind the desktop picture, as every picture test's do, and are drawn as the window
    /// in front (`ExplorerWindow.drawAsFocusedWindow`) without taking the keyboard.
    ///
    /// Runs only when the pictures folder is named `readme-pictures` (`scripts/readme-pictures.sh`). The
    /// made-up files are written to `/Users/Shared/Explorer Demo`, so that the path the window shows reads
    /// naturally, and are taken away afterwards; the test refuses to run if that folder is already there.
    @Suite(.serialized) struct ReadmePictures {
        nonisolated static var requested: Bool {
            (ProcessInfo.processInfo.environment["EXPLORER_SNAPSHOT_DIR"] ?? "").hasSuffix("readme-pictures")
        }

        nonisolated static let root = URL(fileURLWithPath: "/Users/Shared/Explorer Demo", isDirectory: true)

        /// Answers a few questions about the made-up files, as the search by meaning would.
        private nonisolated final class DemoSearch: SemanticSearching, @unchecked Sendable {
            let folders = ["Documents", "Desktop", "Downloads"].map { ReadmePictures.root.appendingPathComponent($0, isDirectory: true) }
            func status() async -> SemanticIndexStatus {
                var status = SemanticIndexStatus()
                status.files = 23
                status.passages = 61
                status.seconds = 4.2
                status.revision = 1
                status.closeScore = 0.33
                return status
            }
            func build(fresh: Bool, onProgress: @escaping @Sendable (SemanticIndexStatus) -> Void) async -> SemanticIndexStatus { await status() }
            func search(_ query: String, limit: Int, within folders: [URL]?) async -> [SemanticMatch] {
                let documents = ReadmePictures.root.appendingPathComponent("Documents")
                let downloads = ReadmePictures.root.appendingPathComponent("Downloads")
                return [
                    SemanticMatch(url: documents.appendingPathComponent("Trip to Lisbon.pdf"), score: 0.71,
                                  snippet: "We stay at a small guesthouse in Alfama, two streets below the castle, from the 12th to the 18th."),
                    SemanticMatch(url: downloads.appendingPathComponent("Lisbon Map.pdf"), score: 0.58,
                                  snippet: "Alfama, Baixa and Chiado on foot; the 28 tram climbs to the castle."),
                    SemanticMatch(url: documents.appendingPathComponent("Budget 2026.csv"), score: 0.44,
                                  snippet: "Travel, Lisbon guesthouse, 6 nights, 540"),
                    SemanticMatch(url: documents.appendingPathComponent("Reading List.txt"), score: 0.39,
                                  snippet: "The Book of Disquiet, Fernando Pessoa; a walk through Lisbon in the poet's words."),
                ]
            }
        }

        @Test(.enabled(if: HiddenWindows.picturesPossible && ReadmePictures.requested))
        func picturesOfEachViewAndOfSemanticSearch() async throws {
            let fm = FileManager.default
            guard !fm.fileExists(atPath: Self.root.path) else {
                Issue.record("\(Self.root.path) is there already; it is left alone")
                return
            }
            defer {
                HiddenWindows.closeAll()
                try? fm.removeItem(at: Self.root)
            }
            try DemoFiles.make(at: Self.root)
            let documents = Self.root.appendingPathComponent("Documents", isDirectory: true)
            let photos = documents.appendingPathComponent("Photos", isDirectory: true)

            let sidebar = FixtureSidebarContent(Self.sidebar(), allTags: Self.tags)
            // A sidebar wide enough for "Semantic Search" whole.
            var settings = BrowserSettings()
            settings.sidebarWidth = 220
            let world = TestWorld(settings: settings)
            let volumes = VolumeMonitor()
            volumes.start()
            let tagColors = FinderTagColors(content: sidebar)
            let demo = DemoSearch()
            world.services.sources = LiveSources(volumes: volumes, tagColors: tagColors, semanticSearch: { demo })
            world.services.icons = SystemIcons()
            world.services.places = SidebarPlaces(content: sidebar, home: Self.root)
            world.services.tagColors = tagColors
            world.services.components = LiveComponents(sidebarContent: sidebar, volumes: volumes, home: Self.root)
            world.services.semanticSearch = demo

            let controller = BrowserWindowController(services: world.services, location: .folder(documents), places: SystemPlaces(home: Self.root))
            let window = try #require(controller.window as? ExplorerWindow)
            window.appearance = NSAppearance(named: .aqua)
            // Tall enough for the sidebar down to its last place (Trash); the tags are below it, out of view,
            // as in a window of that height.
            window.setContentSize(NSSize(width: 1000, height: 670))
            try HiddenWindows.show(window, .belowDesktop)
            window.drawAsFocusedWindow()

            func take(_ name: String) async throws {
                // Told again before each picture: AppKit can redraw a button of the title bar as a background
                // window's in between (the yellow one once came out grey from the third picture on).
                window.drawAsFocusedWindow()
                // Long enough for icons, pictures of the files and the preview to be drawn.
                await HiddenWindows.settle(2.5)
                // Scroll bars as a Mac without a mouse draws them: out of sight until something scrolls.
                func overlay(_ view: NSView) {
                    (view as? NSScrollView)?.scrollerStyle = .overlay
                    view.subviews.forEach(overlay)
                }
                if let frame = window.contentView?.superview { overlay(frame) }
                await HiddenWindows.settle(0.5)
                try HiddenWindows.checkNothingVisible()
                try HiddenWindows.saveSnapshot(window, named: name)
            }
            func loaded() async {
                _ = await HiddenWindows.waitUntil(15) { controller.content.summary.state == .loaded }
            }

            // Columns: Documents, then Photos, a picture selected and shown in the preview column.
            controller.setViewStyle(.column)
            controller.open(.folder(photos))
            await loaded()
            controller.content.select([photos.appendingPathComponent("Lake.png")])
            // The keyboard in the column of the selected picture, as after a click on it.
            let strip = try #require(controller.content as? ColumnStripViewController)
            window.makeFirstResponder(try #require(strip.panes.last).table)
            try await take("1-columns")

            // The list of Documents, a file selected.
            controller.setViewStyle(.list)
            controller.open(.folder(documents))
            await loaded()
            controller.content.select([documents.appendingPathComponent("Trip to Lisbon.pdf")])
            try await take("2-list")

            // Icons, and the gallery, of the photos.
            controller.setViewStyle(.icon)
            controller.open(.folder(photos))
            await loaded()
            controller.content.select([])
            try await take("3-icons")
            controller.setViewStyle(.gallery)
            await loaded()
            controller.content.select([photos.appendingPathComponent("Harbour.png")])
            try await take("4-gallery")

            // Search by meaning: a question typed in the search field, the files that answer it in the
            // window's columns, the best first, and what the best one says beside them.
            controller.setViewStyle(.column)
            controller.open(.folder(documents))
            await loaded()
            controller.searchWith(.semantic)
            // The search field open with the question in it, as after typing it there. (In a window this
            // narrow the field is a button until it is used; the toolbar opens it and gives it the keyboard
            // a moment later, which must not come after the keyboard has gone on to the matches.)
            controller.focusSearchField(nil)
            let field = try #require(controller.toolbarController.searchItem?.searchField)
            _ = await HiddenWindows.waitUntil(5) { field.currentEditor() != nil }
            await HiddenWindows.settle(0.6)
            controller.search("where are we staying")
            func found() async {
                _ = await HiddenWindows.waitUntil(15) { controller.content.summary.state == .loaded && controller.content.summary.itemCount == 4 }
                controller.content.select([documents.appendingPathComponent("Trip to Lisbon.pdf")])
                // The keyboard in the matches, as after a click on the first one.
                controller.content.focus()
            }
            await found()
            _ = await HiddenWindows.waitUntil { controller.scopeBar.note == "23 documents" }
            try await take("5-semantic-search")
            // The same search as a list.
            controller.setViewStyle(.list)
            await found()
            try await take("5-semantic-search-list")
            controller.window?.close()
        }

        /// Finder's sidebar as it is on a new Mac, over the made-up folders, with a made-up user's home.
        static func sidebar() -> SidebarSnapshot {
            func folder(_ id: Int, _ title: String, _ url: URL) -> SidebarItem {
                SidebarItem(id: "favorite:\(id)", title: title, kind: .folder(url), url: url)
            }
            let disk = URL(fileURLWithPath: "/", isDirectory: true)
            return SidebarSnapshot(sections: [
                SidebarSection(kind: .top, title: nil, items: [
                    SidebarItem(id: "recents", title: "Recents", kind: .recents),
                    SidebarItem(id: "shared", title: "Shared", kind: .shared),
                ]),
                SidebarSection(kind: .favorites, title: "Favorites", items: [
                    folder(1, "Applications", URL(fileURLWithPath: "/Applications", isDirectory: true)),
                    folder(2, "Desktop", root.appendingPathComponent("Desktop", isDirectory: true)),
                    folder(3, "Documents", root.appendingPathComponent("Documents", isDirectory: true)),
                    folder(4, "Downloads", root.appendingPathComponent("Downloads", isDirectory: true)),
                ]),
                SidebarSection(kind: .locations, title: "Locations", items: [
                    SidebarItem(id: "location:icloud", title: "iCloud Drive", kind: .iCloudDrive),
                    SidebarItem(id: "location:home", title: "alex", kind: .home, url: root),
                    SidebarItem(id: "volume:/", title: "Macintosh HD", kind: .volume(disk, ejectable: false), url: disk),
                    SidebarItem(id: "location:airdrop", title: "AirDrop", kind: .airDrop),
                    SidebarItem(id: "location:network", title: "Network", kind: .network),
                    SidebarItem(id: "location:trash", title: "Trash", kind: .trash),
                ]),
                SidebarSection(kind: .tags, title: "Tags", items: tags.map {
                    SidebarItem(id: "tag:\($0.name)", title: $0.name, kind: .tag(name: $0.name, colorIndex: $0.colorIndex))
                } + [SidebarItem(id: "all-tags", title: "All Tags…", kind: .allTags)]),
            ])
        }

        /// Finder's own tags on a new Mac.
        static let tags = [
            SidebarTag(name: "Red", colorIndex: 6), SidebarTag(name: "Orange", colorIndex: 7), SidebarTag(name: "Yellow", colorIndex: 5),
            SidebarTag(name: "Green", colorIndex: 2), SidebarTag(name: "Blue", colorIndex: 4), SidebarTag(name: "Purple", colorIndex: 3),
            SidebarTag(name: "Gray", colorIndex: 1),
        ]
    }
}

/// A folder of made-up files for pictures: documents, pictures drawn here, PDFs written here.
enum DemoFiles {
    static func make(at root: URL) throws {
        let fm = FileManager.default
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let photos = documents.appendingPathComponent("Photos", isDirectory: true)
        let projects = documents.appendingPathComponent("Projects", isDirectory: true)
        let recipes = documents.appendingPathComponent("Recipes", isDirectory: true)
        let desktop = root.appendingPathComponent("Desktop", isDirectory: true)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        for folder in [photos, projects, recipes, desktop, downloads] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        // Pictures: a sky, a sun, and hills or water, in the colours of a time of day.
        let scenes: [(String, NSColor, NSColor, NSColor, Bool)] = [
            ("Lake.png", .systemTeal, .systemBlue, .systemGreen, true),
            ("Harbour.png", .systemOrange, .systemPink, .systemIndigo, true),
            ("Mountains.png", .systemCyan, .systemBlue, .systemBrown, false),
            ("Sunset.png", .systemYellow, .systemRed, .systemPurple, false),
            ("Forest.png", .systemMint, .systemTeal, .systemGreen, false),
            ("Beach.png", .systemCyan, .systemYellow, .systemOrange, true),
        ]
        for (name, top, bottom, land, water) in scenes {
            try picture(top: top, bottom: bottom, land: land, water: water).write(to: photos.appendingPathComponent(name))
        }
        try picture(top: .systemGray, bottom: .white, land: .systemBlue, water: false).write(to: desktop.appendingPathComponent("Screenshot 2026-11-20.png"))
        try pdf(title: "Trip to Lisbon", lines: ["12 to 18 March", "", "We stay at a small guesthouse in Alfama, two streets below the castle.",
                                                  "Day 1: Baixa and the river. Day 2: Belém. Day 3: Sintra by train.",
                                                  "Dinner on the 14th at a fado house in Mouraria."]).write(to: documents.appendingPathComponent("Trip to Lisbon.pdf"))
        try pdf(title: "Garden Plan", lines: ["Spring", "", "Tomatoes along the south fence; herbs by the kitchen door.",
                                              "Move the rosemary. New bed for squash and beans."]).write(to: projects.appendingPathComponent("Garden Plan.pdf"))
        try pdf(title: "Lisbon Map", lines: ["Alfama, Baixa and Chiado on foot.", "The 28 tram climbs to the castle."]).write(to: downloads.appendingPathComponent("Lisbon Map.pdf"))
        try pdf(title: "Concert Tickets", lines: ["Two seats, row F", "Doors open at 7 pm"]).write(to: downloads.appendingPathComponent("Concert Tickets.pdf"))
        let texts: [(URL, String)] = [
            (documents.appendingPathComponent("Reading List.txt"), "The Book of Disquiet, Fernando Pessoa\nA Field Guide to Getting Lost, Rebecca Solnit\n"),
            (documents.appendingPathComponent("Budget 2026.csv"), "Item,Amount\nRent,1200\nTravel,540\nBooks,60\n"),
            (documents.appendingPathComponent("Notes.md"), "# Notes\n\n- Call the plumber\n- Return the library books\n"),
            (projects.appendingPathComponent("Bookshelf.txt"), "Oak, 180 by 90 cm, five shelves.\n"),
            (projects.appendingPathComponent("Paint Colours.csv"), "Room,Colour\nKitchen,Sage\nHall,Warm white\n"),
            (recipes.appendingPathComponent("Lemon Cake.txt"), "200 g flour, 200 g sugar, 3 eggs, 2 lemons.\n"),
            (recipes.appendingPathComponent("Tomato Soup.txt"), "1 kg tomatoes, an onion, basil.\n"),
            (desktop.appendingPathComponent("Ideas.txt"), "A bench for the garden.\n"),
        ]
        for (url, text) in texts { try text.write(to: url, atomically: true, encoding: .utf8) }
        // Dates spread over the last weeks, so the list reads like a real one.
        let now = Date()
        var offset = 0.0
        if let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let url as URL in walker {
                offset += 1
                let date = now.addingTimeInterval(-offset * 3600 * 19)
                try? fm.setAttributes([.modificationDate: date, .creationDate: date], ofItemAtPath: url.path)
            }
        }
        // A few of Finder's tags.
        for (url, tags) in [(documents.appendingPathComponent("Trip to Lisbon.pdf"), ["Blue"]),
                            (documents.appendingPathComponent("Budget 2026.csv"), ["Green"]),
                            (photos.appendingPathComponent("Harbour.png"), ["Orange"])] {
            try (url as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
        }
    }

    /// A landscape: a sky from one colour to another, a sun, and hills (or water with hills behind).
    static func picture(top: NSColor, bottom: NSColor, land: NSColor, water: Bool) throws -> Data {
        let width = 1600, height = 1067
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { throw CocoaError(.fileWriteUnknown) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let all = NSRect(x: 0, y: 0, width: width, height: height)
        NSGradient(starting: bottom.blended(withFraction: 0.3, of: .white) ?? bottom, ending: top)?.draw(in: all, angle: 90)
        NSColor.white.withAlphaComponent(0.85).setFill()
        NSBezierPath(ovalIn: NSRect(x: 1050, y: 640, width: 220, height: 220)).fill()
        let hills = NSBezierPath()
        hills.move(to: NSPoint(x: 0, y: 0))
        hills.line(to: NSPoint(x: 0, y: 380))
        hills.curve(to: NSPoint(x: 800, y: 420), controlPoint1: NSPoint(x: 250, y: 560), controlPoint2: NSPoint(x: 520, y: 300))
        hills.curve(to: NSPoint(x: 1600, y: 460), controlPoint1: NSPoint(x: 1050, y: 540), controlPoint2: NSPoint(x: 1350, y: 330))
        hills.line(to: NSPoint(x: 1600, y: 0))
        hills.close()
        (land.blended(withFraction: 0.25, of: .black) ?? land).setFill()
        hills.fill()
        if water {
            NSGradient(starting: top.blended(withFraction: 0.4, of: .black) ?? top, ending: bottom)?.draw(in: NSRect(x: 0, y: 0, width: width, height: 300), angle: 90)
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    /// A one-page PDF: a title and some lines of text.
    static func pdf(title: String, lines: [String]) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        (title as NSString).draw(at: NSPoint(x: 60, y: 740), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 28)])
        var y: CGFloat = 690
        for line in lines {
            (line as NSString).draw(at: NSPoint(x: 60, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: 14)])
            y -= 24
        }
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}
