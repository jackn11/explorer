import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// The sidebar in a window that can never be seen, fed with fixture sections: what it shows, what a click
/// on each kind of row does, the highlight, "All Tags…", and what happens when Finder's lists change.
extension UITests {
    @Suite struct SidebarTests {
        private struct Rig {
            let world: TestWorld
            let content: FixtureSidebarContent
            let volumes: RecordingVolumes
            let sidebar: SidebarViewController
            let spy: SidebarSpy
            let window: ExplorerWindow

            var outline: SidebarOutlineView { sidebar.outlineView }

            /// The titles of every line, top to bottom, headings in brackets.
            var lines: [String] {
                (0..<outline.numberOfRows).compactMap { row in
                    guard let node = outline.item(atRow: row) as? SidebarNode else { return nil }
                    switch node.content {
                    case .heading(let title): return "[\(title)]"
                    case .row(let item): return item.title
                    }
                }
            }

            func row(_ title: String) -> Int? {
                (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? SidebarNode)?.item?.title == title }
            }

            /// Holds a drag over a row, `height` of the way down it, and tells the list as the system tells it
            /// at every move of a drag. What a drop there would do, as the list settled it.
            func hold(_ drag: FakeDraggingInfo, over title: String, at height: CGFloat = 0.5) throws -> NSDragOperation {
                let row = try #require(row(title))
                // (The list answers only for what it shows.)
                outline.scrollRowToVisible(row)
                let rect = outline.rect(ofRow: row)
                drag.draggingLocation = outline.convert(NSPoint(x: rect.midX, y: rect.minY + rect.height * height), to: nil)
                return outline.draggingUpdated(drag)
            }

            func node(_ title: String) -> SidebarNode? {
                row(title).flatMap { outline.item(atRow: $0) as? SidebarNode }
            }

            func heading(_ title: String) -> SidebarNode? {
                (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? SidebarNode }
                    .first { $0.content == .heading(title: title) }
            }

            func cell(_ title: String) -> SidebarCellView? {
                row(title).flatMap { outline.view(atColumn: 0, row: $0, makeIfNecessary: true) as? SidebarCellView }
            }

            /// A real click in the middle of the row, with the modifier keys held.
            func click(_ title: String, modifiers: NSEvent.ModifierFlags = []) throws {
                let row = try #require(self.row(title))
                outline.scrollRowToVisible(row)
                let rect = outline.rect(ofRow: row)
                HiddenWindows.click(outline, at: NSPoint(x: rect.midX, y: rect.midY), modifiers: modifiers)
            }

            /// The title of the highlighted row, if any.
            var highlighted: String? {
                outline.selectedRow >= 0 ? (outline.item(atRow: outline.selectedRow) as? SidebarNode)?.item?.title : nil
            }
        }

        private func makeRig(_ snapshot: SidebarSnapshot = Fixture.snapshot(), world: TestWorld = TestWorld(),
                             following: Bool = true) throws -> Rig {
            let content = FixtureSidebarContent(snapshot)
            let volumes = RecordingVolumes()
            let sidebar = SidebarViewController(content: content, volumes: volumes, disks: FixtureDisks(),
                                                services: world.services, home: Fixture.home)
            let spy = SidebarSpy()
            sidebar.delegate = spy
            if following { spy.follows = sidebar }
            let window = try hostOffDisplay(sidebar)
            return Rig(world: world, content: content, volumes: volumes, sidebar: sidebar, spy: spy, window: window)
        }

        // MARK: Drops

        /// The end of a drag is told to every view the drag passed over, the sidebar's list among them. The
        /// system's list class has no method for that, so there is nothing to pass it on to: passed on all the
        /// same, it raised an exception inside the system's own end of the drag, after which no window showed
        /// its resize arrows again until Explorer was opened anew. (With that mistake back, the exception ends
        /// this whole test run.)
        @Test func theEndOfADragIsPassedOnOnlyWhereTheSystemsListTakesIt() throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let outline = rig.sidebar.outlineView
            #expect(SidebarOutlineView.systemListEndsDrags == NSOutlineView.instancesRespond(to: #selector(NSDraggingDestination.draggingEnded(_:))))
            let told = outline.onDragLeft
            var ends = 0
            outline.onDragLeft = {
                told?()
                ends += 1
            }
            outline.draggingEnded(FakeDraggingInfo(files: [], sequence: 1))
            #expect(ends == 1)
        }

        /// Files dropped on a favourite folder's row go into it, moved on the same disk; on the Trash's row
        /// they go to the Trash; between rows nothing (no favourite is added from Explorer).
        @Test func filesDroppedOnAFolderRowGoIntoItAndOnTheTrashToTheTrash() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let folder = scratch.url.appendingPathComponent("Projects", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = scratch.url.appendingPathComponent("notes.txt")
            FileManager.default.createFile(atPath: file.path, contents: Data("x".utf8))
            let projects = SidebarItem(id: "favorite:9", title: "Projects", kind: .folder(folder), url: folder)
            let trash = SidebarItem(id: "location:trash", title: "Trash", kind: .trash)
            let rig = try makeRig(Fixture.snapshot(favorites: [projects], locations: [trash]))
            let outline = rig.sidebar.outlineView
            rig.sidebar.drops.modifiers = { [] }
            func node(_ title: String) throws -> SidebarNode {
                try #require((0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? SidebarNode }.first { $0.item?.title == title })
            }
            let drag = FakeDraggingInfo(files: [file], sequence: 1)
            let projectsNode = try node("Projects")
            #expect(rig.sidebar.outlineView(outline, validateDrop: drag, proposedItem: projectsNode, proposedChildIndex: NSOutlineViewDropOnItemIndex) == .move)
            #expect(rig.sidebar.outlineView(outline, acceptDrop: drag, item: projectsNode, childIndex: NSOutlineViewDropOnItemIndex))
            #expect(rig.spy.dropped.count == 1)
            #expect(rig.spy.dropped.first?.folder == folder)
            #expect(rig.spy.dropped.first?.action == .move)
            // Between rows: nothing.
            #expect(rig.sidebar.outlineView(outline, validateDrop: drag, proposedItem: nil, proposedChildIndex: 1) == [])
            // On the Trash.
            let trashNode = try node("Trash")
            #expect(rig.sidebar.outlineView(outline, validateDrop: drag, proposedItem: trashNode, proposedChildIndex: NSOutlineViewDropOnItemIndex) == .move)
            #expect(rig.sidebar.outlineView(outline, acceptDrop: drag, item: trashNode, childIndex: NSOutlineViewDropOnItemIndex))
            #expect(rig.spy.trashed.map { $0.map(\.lastPathComponent) } == [["notes.txt"]])
            // On a row that is no folder (Recents): nothing.
            let recents = try node("Recents")
            #expect(rig.sidebar.outlineView(outline, validateDrop: drag, proposedItem: recents, proposedChildIndex: NSOutlineViewDropOnItemIndex) == [])

            // A drag that rests on the folder's row shows that folder in the window (spring-loading), once the
            // user's spring-loading delay is over; on Recents and on the Trash nothing springs.
            func point(_ title: String) throws -> NSPoint {
                let rect = outline.rect(ofRow: outline.row(forItem: try node(title)))
                return outline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            }
            var clock: TimeInterval = 100
            let resting = outline.restingDrag
            resting.now = { clock }
            resting.settings = { SpringLoading(isEnabled: true, delay: 0.5) }
            resting.flashStep = 0
            let before = rig.spy.chosen.count
            for title in ["Recents", "Trash"] {
                let rest = FakeDraggingInfo(files: [file], sequence: 2)
                rest.draggingLocation = try point(title)
                _ = outline.draggingEntered(rest)
                clock += 1
                _ = outline.draggingUpdated(rest)
                outline.draggingExited(rest)
            }
            try await Task.sleep(for: .milliseconds(50))
            #expect(rig.spy.chosen.count == before)
            // Held still on Projects: nothing before the delay is over, then the folder opens.
            let rest = FakeDraggingInfo(files: [file], sequence: 3)
            rest.draggingLocation = try point("Projects")
            _ = outline.draggingEntered(rest)
            clock += 0.3
            _ = outline.draggingUpdated(rest)
            try await Task.sleep(for: .milliseconds(50))
            #expect(rig.spy.chosen.count == before)
            clock += 0.3
            _ = outline.draggingUpdated(rest)
            #expect(await HiddenWindows.waitUntil { rig.spy.chosen.count == before + 1 })
            #expect(rig.spy.chosen.last?.location == .folder(folder))
            // Once for each rest: held there longer, it does not open again.
            clock += 2
            _ = outline.draggingUpdated(rest)
            try await Task.sleep(for: .milliseconds(50))
            #expect(rig.spy.chosen.count == before + 1)
            outline.draggingExited(rest)

            // With spring-loading switched off in System Settings, nothing opens.
            resting.settings = { SpringLoading(isEnabled: false, delay: 0.5) }
            let off = FakeDraggingInfo(files: [file], sequence: 4)
            off.draggingLocation = try point("Projects")
            _ = outline.draggingEntered(off)
            clock += 2
            _ = outline.draggingUpdated(off)
            try await Task.sleep(for: .milliseconds(50))
            #expect(rig.spy.chosen.count == before + 1)
            outline.draggingExited(off)
        }

        // MARK: What it shows

        /// A picture of the user's own, named after a row, is that row's icon, a template as large as the
        /// system's glyphs.
        @Test func aRowTakesThePictureNamedAfterIt() throws {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sidebar-pictures-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            // A small PDF with a filled square, as the pictures are.
            let data = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: 22, height: 22)
            let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
            let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
            context.beginPDFPage(nil)
            context.fill(CGRect(x: 4, y: 4, width: 14, height: 14))
            context.endPDFPage()
            context.closePDF()
            try (data as Data).write(to: folder.appendingPathComponent("Holiday Photos.pdf"))

            let original = SidebarViewController.ownPicturesFolder
            SidebarViewController.ownPicturesFolder = folder
            defer { SidebarViewController.ownPicturesFolder = original }
            let picture = try #require(SidebarViewController.ownPicture(forRowTitled: "Holiday Photos"))
            #expect(picture.isTemplate)
            #expect(picture.size == NSSize(width: 22, height: 22))
            #expect(SidebarViewController.ownPicture(forRowTitled: "Documents") == nil)
            #expect(SidebarViewController.ownPicture(forRowTitled: "a/b") == nil)
            // Asked again, it is the picture already read.
            #expect(SidebarViewController.ownPicture(forRowTitled: "Holiday Photos") === picture)

            // The file is replaced (a new picture): the picture is read again, without Explorer being reopened.
            let file = folder.appendingPathComponent("Holiday Photos.pdf")
            try (data as Data).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: file.path)
            let replaced = try #require(SidebarViewController.ownPicture(forRowTitled: "Holiday Photos"))
            #expect(replaced !== picture)
            #expect(replaced.isTemplate)
            // Taken away, the row has its own glyph again.
            try FileManager.default.removeItem(at: file)
            #expect(SidebarViewController.ownPicture(forRowTitled: "Holiday Photos") == nil)
        }

        @Test func showsFindersSectionsInOrderWithTheirHeadings() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            #expect(rig.lines == [
                "Recents", "Shared",
                "[Favorites]", "Projects", "Applications", "Notes.txt", "Gone",
                "[Locations]", "iCloud Drive", "tester", "Computer", "Startup", "Stick", "Network", "AirDrop", "Trash",
                "[Tags]", "Red", "Work", "All Tags…",
            ])
            // Headings are group rows; Recents and Shared have none above them.
            let groups = (0..<rig.outline.numberOfRows).filter { row in
                rig.outline.item(atRow: row).map { rig.sidebar.outlineView(rig.outline, isGroupItem: $0) } ?? false
            }
            #expect(groups == [2, 7, 16])
            #expect(rig.outline.style == .sourceList)
            #expect(rig.outline.rowSizeStyle == .default)
            try HiddenWindows.checkNothingVisible()
        }

        @Test func aSectionWithoutRowsHasNoHeading() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig(Fixture.snapshot(favorites: []))
            #expect(!rig.lines.contains("[Favorites]"))
            #expect(rig.lines.prefix(3) == ["Recents", "Shared", "[Locations]"])
        }

        @Test func aRowListedTwiceIsShownOnce() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig(Fixture.snapshot(favorites: [Fixture.projectsRow, Fixture.applicationsRow, Fixture.projectsRow],
                                                   locations: [Fixture.startupRow]))
            #expect(rig.lines.prefix(5) == ["Recents", "Shared", "[Favorites]", "Projects", "Applications"])
            #expect(rig.lines.filter { $0 == "Projects" }.count == 1)
            // And a change that would bring the second one in changes nothing.
            rig.content.set(Fixture.snapshot(favorites: [Fixture.applicationsRow, Fixture.projectsRow, Fixture.projectsRow],
                                             locations: [Fixture.startupRow]))
            #expect(rig.lines.prefix(5) == ["Recents", "Shared", "[Favorites]", "Applications", "Projects"])
        }

        @Test func rowsShowAnIconTheTitleAndAnEjectButtonOnlyWhereAVolumeCanBeEjected() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            var ejectable: [String] = []
            for title in rig.lines where !title.hasPrefix("[") {
                let cell = try #require(rig.cell(title))
                #expect(cell.titleField.stringValue == title)
                #expect(cell.iconView.image != nil, "\(title) has no icon")
                if !cell.ejectButton.isHidden { ejectable.append(title) }
            }
            #expect(ejectable == ["Stick"])
            // The button sits at the right of the row and the title ends before it.
            let cell = try #require(rig.cell("Stick"))
            cell.layoutSubtreeIfNeeded()
            #expect(cell.ejectButton.frame.maxX <= cell.bounds.maxX)
            #expect(cell.ejectButton.frame.minX > cell.bounds.midX)
            #expect(cell.titleField.frame.maxX <= cell.ejectButton.frame.minX)
            #expect(cell.iconView.frame.maxX <= cell.titleField.frame.minX)
        }

        /// The title of a row keeps clear of a limit on its right whenever its frame is set, also after
        /// the row has laid itself out (macOS 26 places a row's title once more afterwards), and takes the
        /// width it was asked to have again when the limit goes.
        @Test func aRowsTitleKeepsToItsLimitWhoeverPlacesItAndWhen() {
            let title = SidebarTitleField(labelWithString: "A disk with a long name")
            let asked = NSRect(x: 40, y: 5, width: 148, height: 18)
            title.frame = asked
            #expect(title.frame == asked)
            title.trailingLimit = 164
            #expect(title.frame.minX == 40 && title.frame.maxX == 164)
            // Placed again, as wide as before: it stays inside.
            title.frame = asked
            #expect(title.frame.maxX == 164)
            title.setFrameSize(NSSize(width: 300, height: 18))
            #expect(title.frame.maxX == 164)
            // Moved: the limit counts from where it starts now.
            title.setFrameOrigin(NSPoint(x: 60, y: 5))
            #expect(title.frame.minX == 60 && title.frame.maxX == 164)
            title.setFrameOrigin(NSPoint(x: 200, y: 5))
            #expect(title.frame.width == 0)
            // A limit further right than it reaches changes nothing; no limit gives back what was asked.
            title.frame = asked
            title.trailingLimit = 400
            #expect(title.frame == asked)
            title.trailingLimit = nil
            title.setFrameSize(NSSize(width: 300, height: 18))
            #expect(title.frame.width == 300)
        }

        /// A row view that showed a disk with an eject button and is used again for a row without one
        /// gives its title the whole width back.
        @Test func aRowWithoutAnEjectButtonGivesItsTitleTheWidthBack() {
            let cell = SidebarCellView(identifier: NSUserInterfaceItemIdentifier("row"))
            cell.frame = NSRect(x: 0, y: 0, width: 188, height: 28)
            cell.show(title: "A disk with a long name", image: nil, isDimmed: false, canEject: true)
            cell.titleField.frame = NSRect(x: 40, y: 5, width: 148, height: 18)
            cell.layoutSubtreeIfNeeded()
            #expect(!cell.ejectButton.isHidden)
            #expect(cell.titleField.frame.maxX <= cell.ejectButton.frame.minX)
            // AppKit placing the title again does not put it under the button.
            cell.titleField.frame = NSRect(x: 40, y: 5, width: 148, height: 18)
            #expect(cell.titleField.frame.maxX <= cell.ejectButton.frame.minX)
            cell.show(title: "Documents", image: nil, isDimmed: false, canEject: false)
            cell.layoutSubtreeIfNeeded()
            #expect(cell.ejectButton.isHidden)
            cell.titleField.frame = NSRect(x: 40, y: 5, width: 148, height: 18)
            #expect(cell.titleField.frame.width == 148)
        }

        @Test func aFavouriteThatCannotBeReachedIsDimmedAndOnlyMakesTheErrorSound() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let gone = try #require(rig.cell("Gone"))
            let plain = try #require(rig.cell("Projects"))
            #expect(gone.isDimmed)
            #expect(!plain.isDimmed)
            #expect(gone.titleField.textColor == .tertiaryLabelColor)
            #expect(gone.iconView.alphaValue < 1)
            #expect(plain.iconView.alphaValue == 1)

            rig.sidebar.showCurrent(.folder(Fixture.projects))
            try rig.click("Gone")
            #expect(rig.world.feedback.errorSounds == 1)
            #expect(rig.spy.chosen.isEmpty)
            #expect(rig.world.workspace.opened.isEmpty)
            // The highlight stays on the place the window shows.
            #expect(rig.highlighted == "Projects")
        }

        @Test func theIconOfEachRowIsTheSymbolOfItsKind() async throws {
            let glyphs = SidebarGlyphs(home: Fixture.home)
            #expect(glyphs.glyph(for: Fixture.recents) == SidebarGlyph("clock"))
            #expect(glyphs.glyph(for: Fixture.shared) == SidebarGlyph("person.2"))
            #expect(glyphs.glyph(for: Fixture.projectsRow) == SidebarGlyph("folder"))
            #expect(glyphs.glyph(for: Fixture.applicationsRow) == SidebarGlyph("square.grid.2x2", picture: "SidebarApplicationsFolder"))
            #expect(glyphs.glyph(for: Fixture.notesRow) == SidebarGlyph("doc"))
            #expect(glyphs.glyph(for: Fixture.goneRow) == SidebarGlyph("questionmark.folder"))
            #expect(glyphs.glyph(for: Fixture.iCloudRow) == SidebarGlyph("icloud"))
            #expect(glyphs.glyph(for: Fixture.homeRow) == SidebarGlyph("house"))
            #expect(glyphs.glyph(for: Fixture.computerRow) == SidebarGlyph("desktopcomputer"))
            #expect(glyphs.glyph(for: Fixture.startupRow, volumeKind: .hardDisk, isStartupDisk: true) == SidebarGlyph("internaldrive"))
            #expect(glyphs.glyph(for: Fixture.stickRow, volumeKind: .ejectable) == SidebarGlyph("externaldrive"))
            #expect(glyphs.glyph(for: Fixture.stickRow, volumeKind: .hardDisk) == SidebarGlyph("internaldrive"))
            #expect(glyphs.glyph(for: Fixture.stickRow, volumeKind: .network) == SidebarGlyph("externaldrive.connected.to.line.below"))
            #expect(glyphs.glyph(for: Fixture.networkRow) == SidebarGlyph("network"))
            #expect(glyphs.glyph(for: Fixture.airDropRow) == SidebarGlyph("dot.radiowaves.left.and.right", picture: "SidebarAirDrop"))
            // Finder's own pictures for the two rows that have no public symbol: read from the system,
            // tinted like a symbol.
            for name in ["SidebarAirDrop", "SidebarApplicationsFolder"] {
                let picture = try #require(SidebarViewController.systemPicture(named: name), "\(name)")
                #expect(picture.isTemplate)
            }
            #expect(SidebarViewController.systemPicture(named: "SidebarNoSuchThing") == nil)
            #expect(SidebarViewController.image(for: SidebarGlyph("folder", picture: "SidebarNoSuchThing")) != nil)
            #expect(glyphs.glyph(for: Fixture.trashRow) == SidebarGlyph("trash"))
            #expect(glyphs.glyph(for: Fixture.redRow) == SidebarGlyph("circle.fill", labelNumber: 6))
            #expect(glyphs.glyph(for: Fixture.workRow) == SidebarGlyph("circle"))
            #expect(glyphs.glyph(for: Fixture.allTagsRow) == SidebarGlyph("circlebadge.2"))
            // The standard folders of the home folder given get their own symbols too (a made-up home's).
            for (name, symbol) in [("Desktop", "menubar.dock.rectangle"), ("Documents", "doc"), ("Downloads", "arrow.down.circle")] {
                let url = Fixture.home.appendingPathComponent(name, isDirectory: true)
                #expect(glyphs.glyph(for: SidebarItem(id: "x", title: name, kind: .folder(url), url: url)) == SidebarGlyph(symbol))
            }
            // The standard folders of the real home folder get their own symbols; the paths are asked from
            // the system, nothing is read.
            let real = SidebarGlyphs()
            for (directory, symbol) in [(FileManager.SearchPathDirectory.desktopDirectory, "menubar.dock.rectangle"),
                                        (.documentDirectory, "doc"), (.downloadsDirectory, "arrow.down.circle"),
                                        (.moviesDirectory, "film"), (.musicDirectory, "music.note"), (.picturesDirectory, "photo")] {
                let url = try #require(FileManager.default.urls(for: directory, in: .userDomainMask).first)
                #expect(real.glyph(for: SidebarItem(id: "x", title: "x", kind: .folder(url), url: url)) == SidebarGlyph(symbol))
            }
            // Every symbol in the table exists on this macOS, so no row can end up without an icon.
            for name in SidebarGlyphs.allSymbols {
                #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "no symbol named \(name)")
            }
        }

        @Test func aTagsDotKeepsItsColourAndOtherIconsTakeTheSidebarsTint() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let tint = { (title: String) -> NSTintConfiguration? in
                rig.node(title).flatMap { rig.sidebar.outlineView(rig.outline, tintConfigurationForItem: $0) }
            }
            #expect(tint("Red")?.baseTintColor == TagPalette.color(forLabelNumber: 6))
            #expect(tint("Red")?.adaptsToUserAccentColor == false)
            #expect(tint("Work") == .monochrome)
            #expect(tint("Projects") == .default)
            // Recents, Shared and the favourites take the accent colour; the rows under Locations stay
            // grey, as in Finder.
            #expect(tint("Recents") == .default)
            for title in ["iCloud Drive", "tester", "Startup", "Stick", "AirDrop", "Trash"] {
                #expect(tint(title) == .monochrome, "\(title)")
            }
            // The volume rows take their symbols from what the monitor says the volumes are.
            #expect(rig.sidebar.glyph(for: Fixture.startupRow) == SidebarGlyph("internaldrive"))
            #expect(rig.sidebar.glyph(for: Fixture.stickRow) == SidebarGlyph("externaldrive"))
        }

        // MARK: Clicks

        @Test func aClickOnEachKindOfPlaceTellsTheDelegateThatPlace() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let expected: [(String, Location)] = [
                ("Recents", .recents),
                ("Shared", .shared),
                ("Projects", .folder(Fixture.projects)),
                ("Applications", .folder(Fixture.applications)),
                ("iCloud Drive", .folder(Fixture.home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true))),
                ("tester", .folder(Fixture.home)),
                ("Computer", .computer),
                ("Startup", .folder(URL(fileURLWithPath: "/", isDirectory: true))),
                ("Stick", .folder(Fixture.stickURL)),
                ("Trash", .folder(Fixture.home.appendingPathComponent(".Trash", isDirectory: true))),
                ("Red", .tag("Red")),
                ("Work", .tag("Work")),
            ]
            for (index, (title, location)) in expected.enumerated() {
                try rig.click(title)
                #expect(rig.spy.chosen.count == index + 1, "a click on \(title) was not reported")
                #expect(rig.spy.chosen.last?.location == location, "\(title)")
                #expect(rig.spy.chosen.last?.modifiers == [], "\(title)")
                // The window showed the place, so its row is the highlighted one.
                #expect(rig.highlighted == title, "\(title)")
            }
            #expect(rig.world.workspace.opened.isEmpty)
            #expect(rig.world.feedback.errorSounds == 0)
            try HiddenWindows.checkNothingVisible()
        }

        @Test func aClickReportsTheModifierKeysHeld() async throws {
            defer { HiddenWindows.closeAll() }
            // A window that does not follow the click (as for Command: the place opens in a new tab).
            let rig = try makeRig(following: false)
            rig.sidebar.showCurrent(.folder(Fixture.projects))
            try rig.click("Applications", modifiers: .command)
            try rig.click("Stick", modifiers: .option)
            try rig.click("Red", modifiers: [.command, .shift])
            #expect(rig.spy.chosen.map(\.location) == [.folder(Fixture.applications), .folder(Fixture.stickURL), .tag("Red")])
            #expect(rig.spy.chosen.map(\.modifiers) == [.command, .option, [.command, .shift]])
            // This window still shows Projects, so that is what stays highlighted.
            #expect(rig.highlighted == "Projects")
        }

        @Test func airDropAndNetworkArePlacesOfTheWindow() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            rig.sidebar.showCurrent(.recents)
            // AirDrop is a page in the window, as in Finder: the window is told to show it, nothing is started.
            try rig.click("AirDrop")
            #expect(rig.spy.chosen.map(\.location) == [.airDrop])
            #expect(rig.world.workspace.opened.isEmpty)
            rig.sidebar.showCurrent(.airDrop)
            #expect(rig.highlighted == "AirDrop")
            // Network is a page in the window too: nothing is handed to Finder.
            try rig.click("Network")
            #expect(rig.world.workspace.opened.isEmpty)
            #expect(rig.spy.chosen.map(\.location) == [.airDrop, .network])
            rig.sidebar.showCurrent(.network)
            #expect(rig.highlighted == "Network")
        }

        @Test func aFavouriteThatIsAFileIsOpenedNotShown() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            rig.sidebar.showCurrent(.folder(Fixture.home))
            try rig.click("Notes.txt")
            #expect(rig.world.workspace.opened.count == 1)
            #expect(rig.world.workspace.opened.first?.urls == [Fixture.notes])
            #expect(rig.world.workspace.opened.first?.application == nil)
            #expect(rig.spy.chosen.isEmpty)
            #expect(rig.highlighted == "tester")
        }

        /// Files dropped on a tag's row get that tag, as in Finder; "All Tags…" takes nothing.
        @Test func filesDroppedOnATagGetThatTag() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let file = URL(fileURLWithPath: "/fixtures/a/report.pdf")
            let drag = FakeDraggingInfo(files: [file], sequence: 1)
            let red = try #require(rig.node("Red"))
            #expect(rig.sidebar.outlineView(rig.outline, validateDrop: drag, proposedItem: red, proposedChildIndex: NSOutlineViewDropOnItemIndex) == .generic)
            #expect(rig.sidebar.outlineView(rig.outline, acceptDrop: drag, item: red, childIndex: NSOutlineViewDropOnItemIndex))
            #expect(rig.spy.tagged.count == 1)
            #expect(rig.spy.tagged.first?.urls == [file])
            #expect(rig.spy.tagged.first?.tag == "Red")
            let allTags = try #require(rig.node("All Tags…"))
            #expect(rig.sidebar.outlineView(rig.outline, validateDrop: drag, proposedItem: allTags, proposedChildIndex: NSOutlineViewDropOnItemIndex) == [])
            // A drag without files (nothing to tag).
            let empty = FakeDraggingInfo(files: [], sequence: 2)
            #expect(rig.sidebar.outlineView(rig.outline, validateDrop: empty, proposedItem: red, proposedChildIndex: NSOutlineViewDropOnItemIndex) == [])
        }

        /// Files dropped on the Filing row are asked about, as on the Filing page; not while something is
        /// being asked already, and not a drag without files.
        @Test func filesDroppedOnTheFilingRowAreAskedAbout() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            var records = FilingRecords.inMemory()
            records.asking = FilingAsking(home: Fixture.home, reading: .bytes, runs: FilingRunStore(),
                                          setup: .inMemory(key: "sk-test", automatic: false),
                                          model: { _ in FilingAutopilotTests.Model() })
            world.services.useFiling(records)
            let rig = try makeRig(world: world)
            let filing = try #require(rig.node("Filing"))
            let file = URL(fileURLWithPath: "/fixtures/a/seed catalogue.pdf")
            let drag = FakeDraggingInfo(files: [file], sequence: 1)
            #expect(rig.sidebar.outlineView(rig.outline, validateDrop: drag, proposedItem: filing, proposedChildIndex: NSOutlineViewDropOnItemIndex) == .generic)
            #expect(rig.sidebar.outlineView(rig.outline, acceptDrop: drag, item: filing, childIndex: NSOutlineViewDropOnItemIndex))
            #expect(rig.spy.askedAbout == [[file]])
            // A drag without files.
            let empty = FakeDraggingInfo(files: [], sequence: 2)
            #expect(rig.sidebar.outlineView(rig.outline, validateDrop: empty, proposedItem: filing, proposedChildIndex: NSOutlineViewDropOnItemIndex) == [])
            // While a run is under way the drop is refused, so the files slide back.
            let asking = try #require(records.asking)
            #expect(asking.gate.take())
            #expect(rig.sidebar.outlineView(rig.outline, validateDrop: drag, proposedItem: filing, proposedChildIndex: NSOutlineViewDropOnItemIndex) == [])
            #expect(!rig.sidebar.outlineView(rig.outline, acceptDrop: drag, item: filing, childIndex: NSOutlineViewDropOnItemIndex))
            asking.gate.release()
            #expect(rig.spy.askedAbout == [[file]])
        }

        /// Files dropped on AirDrop's row go to the system's AirDrop window, as files dropped on the AirDrop
        /// page do. When AirDrop cannot take them, the drop fails with the error sound.
        @Test func filesDroppedOnTheAirDropRowGoToAirDrop() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let airDrop = try #require(rig.node("AirDrop"))
            let file = URL(fileURLWithPath: "/fixtures/a/seed catalogue.pdf")
            let drag = FakeDraggingInfo(files: [file], sequence: 1)
            #expect(rig.sidebar.outlineView(rig.outline, validateDrop: drag, proposedItem: airDrop, proposedChildIndex: NSOutlineViewDropOnItemIndex) == .copy)
            #expect(rig.sidebar.outlineView(rig.outline, acceptDrop: drag, item: airDrop, childIndex: NSOutlineViewDropOnItemIndex))
            #expect(rig.world.workspace.airDropped == [[file]])
            #expect(rig.world.feedback.errorSounds == 0)
            // A drag without files.
            let empty = FakeDraggingInfo(files: [], sequence: 2)
            #expect(rig.sidebar.outlineView(rig.outline, validateDrop: empty, proposedItem: airDrop, proposedChildIndex: NSOutlineViewDropOnItemIndex) == [])
            // AirDrop refuses (Wi-Fi off).
            rig.world.workspace.airDropAccepts = false
            #expect(!rig.sidebar.outlineView(rig.outline, acceptDrop: drag, item: airDrop, childIndex: NSOutlineViewDropOnItemIndex))
            #expect(rig.world.feedback.errorSounds == 1)
        }

        /// Files held over a place that cannot take them (a folder that may not be changed, as the top of the
        /// startup disk) get Finder's no-entry pointer; over a row that takes them the pointer is the drag's own
        /// again (with the plus for a copy), and so it is over a row that is no place for files (Recents), and
        /// when the drag leaves the sidebar. A favourite moved among the favourites never gets it.
        @Test func filesHeldOverARowThatCannotTakeThemGetTheNoEntryPointer() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let open = scratch.url.appendingPathComponent("Open", isDirectory: true)
            let locked = scratch.url.appendingPathComponent("Locked", isDirectory: true)
            for folder in [open, locked] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
            let file = scratch.url.appendingPathComponent("notes.txt")
            FileManager.default.createFile(atPath: file.path, contents: Data("x".utf8))
            let world = TestWorld()
            var pointers: [NSCursor] = []
            world.services.dragPointer = { pointers.append($0) }
            let rig = try makeRig(Fixture.snapshot(favorites: [
                SidebarItem(id: "favorite:8", title: "Open", kind: .folder(open), url: open),
                SidebarItem(id: "favorite:9", title: "Locked", kind: .folder(locked), url: locked),
            ]), world: world)
            rig.sidebar.drops.modifiers = { [] }
            let drag = FakeDraggingInfo(files: [file], sequence: 1)
            // The drag is held over the middle of a row, and the list is told as the system tells it.
            func hold(over title: String, _ drag: FakeDraggingInfo = drag) throws -> NSDragOperation {
                try rig.hold(drag, over: title)
            }
            #expect(try hold(over: "Open") == .move)
            #expect(pointers.isEmpty)
            #expect(try hold(over: "Locked") == [])
            #expect(pointers.last == NSCursor.operationNotAllowed)
            // Recents takes nothing, and is no place for files: the drag's own pointer, as in Finder.
            #expect(try hold(over: "Recents") == [])
            #expect(pointers.last == NSCursor.arrow && !rig.sidebar.showsNoEntryPointer)
            #expect(try hold(over: "Locked") == [])
            #expect(pointers.last == NSCursor.operationNotAllowed)
            #expect(try hold(over: "Open") == .move)
            #expect(pointers.last == NSCursor.arrow)
            let count = pointers.count
            #expect(try hold(over: "Open") == .move)
            #expect(pointers.count == count)
            // Back to a refusal, then out of the sidebar.
            #expect(try hold(over: "Locked") == [])
            rig.outline.draggingExited(drag)
            #expect(pointers.last == NSCursor.arrow)
            #expect(!rig.sidebar.showsNoEntryPointer)
            // A copy (only copying allowed by where the files come from): the pointer with the plus.
            let copying = FakeDraggingInfo(files: [file], sequence: 2, allows: [.copy])
            #expect(try hold(over: "Locked", copying) == [])
            #expect(try hold(over: "Open", copying) == .copy)
            #expect(pointers.last == NSCursor.dragCopy)
            // A favourite moved where it already is, or held over a row: refused, with no pointer of the sidebar's.
            let before = pointers.count
            let moving = FakeDraggingInfo(files: [], sequence: 3)
            moving.draggingPasteboard.declareTypes([SidebarFavorites.dragType], owner: nil)
            moving.draggingPasteboard.setString("9", forType: SidebarFavorites.dragType)
            let heading = try #require((0..<rig.outline.numberOfRows).compactMap { rig.outline.item(atRow: $0) as? SidebarNode }.first { $0.id == "section:favorites" })
            #expect(rig.sidebar.outlineView(rig.outline, validateDrop: moving, proposedItem: heading, proposedChildIndex: 2) == [])
            #expect(try hold(over: "Locked", moving) == [])
            #expect(try hold(over: "Recents", moving) == [])
            #expect(pointers.count == before && !rig.sidebar.showsNoEntryPointer)
        }

        /// For one position of the pointer the system's list asks about more than one place: near the upper or
        /// lower edge of a row about the gap beside the row first, which takes nothing outside the favourites,
        /// and then about the row. The pointer goes by what the list settles on, once at each move: over a row
        /// that takes the files the no-entry pointer does not go up at any height. (It went up for the gap and
        /// came down again for the row, at every move of the pointer over the outer parts of such a row.)
        @Test func theNoEntryPointerDoesNotGoUpAtTheEdgeOfARowThatTakesTheFiles() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let file = scratch.url.appendingPathComponent("notes.txt")
            FileManager.default.createFile(atPath: file.path, contents: Data("x".utf8))
            let world = TestWorld()
            var pointers: [NSCursor] = []
            world.services.dragPointer = { pointers.append($0) }
            let rig = try makeRig(world: world)
            rig.sidebar.drops.modifiers = { [] }
            let drag = FakeDraggingInfo(files: [file], sequence: 1)
            let heights: [CGFloat] = [0.05, 0.2, 0.5, 0.8, 0.95]
            // The Trash and a tag take the files; the gaps beside them take nothing.
            for (title, operation) in [("Trash", NSDragOperation.move), ("Red", .generic)] {
                for height in heights { #expect(try rig.hold(drag, over: title, at: height) == operation, "\(title) at \(height)") }
            }
            #expect(pointers.isEmpty && !rig.sidebar.showsNoEntryPointer)
            // A row that takes nothing: the no-entry pointer at every height, put up once at each move.
            for height in heights { #expect(try rig.hold(drag, over: "Startup", at: height) == [], "Startup at \(height)") }
            #expect(pointers == Array(repeating: NSCursor.operationNotAllowed, count: heights.count) && rig.sidebar.showsNoEntryPointer)
            // Back over the outer part of a row that takes them: the drag's own pointer, once, and it stays.
            for height in heights { #expect(try rig.hold(drag, over: "Trash", at: height) == .move) }
            #expect(pointers.count == heights.count + 1 && pointers.last == NSCursor.arrow && !rig.sidebar.showsNoEntryPointer)
        }

        /// A drag held still while the list scrolls under it (near its top or its foot the list scrolls by itself,
        /// and a turn of the wheel under a drag does it too): a drop goes to what lies under the pointer now. The
        /// system's outline view goes by the pointer's position in the window, which has not changed, and kept the
        /// row from before the scroll as the place of the drop, still highlighted: let go there, the files went
        /// into that row, wherever it had got to.
        @Test func aDropAfterTheListScrolledUnderTheDragGoesToWhatIsUnderThePointer() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let file = scratch.url.appendingPathComponent("notes.txt")
            FileManager.default.createFile(atPath: file.path, contents: Data("x".utf8))
            let world = TestWorld()
            var pointers: [NSCursor] = []
            world.services.dragPointer = { pointers.append($0) }
            let rig = try makeRig(world: world)
            rig.sidebar.drops.modifiers = { [] }
            // A window too low for the whole list, so that the list scrolls.
            rig.window.setContentSize(NSSize(width: 220, height: 240))
            rig.window.layoutIfNeeded()
            let outline = rig.outline
            let scroll = try #require(outline.enclosingScrollView)
            let clip = scroll.contentView
            // The last three rows: two tags, which take the files, and "All Tags…", which takes nothing.
            let red = try #require(rig.row("Red")), work = try #require(rig.row("Work")), all = try #require(rig.row("All Tags…"))
            let pitch = outline.rect(ofRow: work).minY - outline.rect(ofRow: red).minY
            #expect(pitch > 0 && outline.rect(ofRow: all).minY - outline.rect(ofRow: work).minY == pitch)
            outline.scrollRowToVisible(all)
            let foot = clip.bounds.origin
            /// Scrolls the list to so many rows above its foot.
            func scrollTo(rowsAboveTheFoot rows: CGFloat) {
                clip.scroll(to: NSPoint(x: foot.x, y: foot.y - rows * pitch))
                scroll.reflectScrolledClipView(clip)
            }
            /// A drag that comes in over the middle of Red's row, the list two rows above its foot (Red its last row
            /// in view), and stays where it is in the window from then on.
            func comeIn(_ sequence: Int) throws -> FakeDraggingInfo {
                scrollTo(rowsAboveTheFoot: 2)
                let drag = FakeDraggingInfo(files: [file], sequence: sequence)
                let rect = outline.rect(ofRow: red)
                try #require(outline.visibleRect.contains(NSPoint(x: rect.midX, y: rect.midY)))
                drag.draggingLocation = outline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
                #expect(outline.draggingEntered(drag) == .generic)
                // (Told of the drag once more where it is, as the system tells a list over and over: from then
                // on the system's outline view takes a drag that has not moved to be over the same place.)
                #expect(outline.draggingUpdated(drag) == .generic)
                return drag
            }
            func isTarget(_ row: Int) -> Bool { outline.rowView(atRow: row, makeIfNecessary: false)?.isTargetForDropOperation ?? false }

            // The list scrolls one row on under the drag: Work is under the pointer, is the row shown as the
            // place of the drop, and gets the files.
            var drag = try comeIn(1)
            #expect(isTarget(red))
            scrollTo(rowsAboveTheFoot: 1)
            #expect(outline.draggingUpdated(drag) == .generic)
            #expect(isTarget(work) && !isTarget(red))
            #expect(outline.performDragOperation(drag))
            #expect(rig.spy.tagged.map(\.tag) == ["Work"])

            // Two rows on: "All Tags…" is under the pointer, which takes nothing. No row is the place of a drop.
            // It is no place for files either, so the pointer stays the drag's own, as in Finder (the drag rests
            // there to scroll the list).
            drag = try comeIn(2)
            scrollTo(rowsAboveTheFoot: 0)
            #expect(outline.draggingUpdated(drag) == [])
            #expect(!isTarget(red) && !isTarget(work) && !isTarget(all))
            #expect(pointers.isEmpty && !rig.sidebar.showsNoEntryPointer)
            outline.draggingExited(drag)

            // Let go right after a scroll, before the list was told of the drag again: what is under the pointer
            // gets the files, and where that takes nothing they are not dropped.
            drag = try comeIn(3)
            scrollTo(rowsAboveTheFoot: 1)
            #expect(outline.performDragOperation(drag))
            #expect(rig.spy.tagged.map(\.tag) == ["Work", "Work"])
            drag = try comeIn(4)
            scrollTo(rowsAboveTheFoot: 0)
            #expect(!outline.performDragOperation(drag))
            #expect(rig.spy.tagged.count == 2 && !isTarget(red))

            // Nothing scrolled: as before, the row the drag came in over.
            drag = try comeIn(5)
            #expect(outline.draggingUpdated(drag) == .generic && isTarget(red))
            #expect(outline.performDragOperation(drag))
            #expect(rig.spy.tagged.map(\.tag) == ["Work", "Work", "Red"])
        }

        /// Before a folder springs open its row flashes, where the system flashes one (macOS 27), with the system's
        /// steps and times: after the user's delay the system's four steps of a tenth of a second (which an outline
        /// view's row does not show), then on, off, on, a tenth each, then the flash goes and the folder opens (as
        /// Finder's sidebar does, seen in a recording). A pointer moved during the flash takes it away and nothing
        /// opens.
        @Test func aFolderRowFlashesTwiceBeforeItSpringsOpen() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let outline = rig.outline
            let resting = outline.restingDrag
            var clock: TimeInterval = 100
            resting.now = { clock }
            resting.settings = { SpringLoading(isEnabled: true, delay: 0.5) }
            resting.flashStep = 0.02
            resting.flashes = true
            var flashes: [(row: Int, on: Bool, at: TimeInterval)] = []
            let started = ProcessInfo.processInfo.systemUptime
            resting.flash = { row, on in flashes.append((row as? Int ?? -1, on, ProcessInfo.processInfo.systemUptime - started)) }
            let projects = try #require(rig.row("Projects"))
            let rect = outline.rect(ofRow: projects)
            let drag = FakeDraggingInfo(files: [URL(fileURLWithPath: "/fixtures/elsewhere/x.txt")], sequence: 1)
            drag.draggingLocation = outline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            _ = outline.draggingEntered(drag)
            // The delay is over, but not yet the system's four steps after it.
            clock += 0.5 + 0.02 * 3
            _ = outline.draggingUpdated(drag)
            try await Task.sleep(for: .milliseconds(30))
            #expect(flashes.isEmpty && rig.spy.chosen.isEmpty)
            clock += 0.03
            _ = outline.draggingUpdated(drag)
            #expect(await HiddenWindows.waitUntil { !rig.spy.chosen.isEmpty })
            #expect(flashes.map(\.on) == [true, false, true, false])
            #expect(flashes.allSatisfy { $0.row == projects })
            // A step apart: each change comes at least one step after the one before.
            for (earlier, later) in zip(flashes, flashes.dropFirst()) { #expect(later.at - earlier.at >= 0.015) }
            outline.draggingExited(drag)

            // Moved during the flash: the flash goes, and the folder does not open.
            flashes.removeAll()
            let chosen = rig.spy.chosen.count
            let again = FakeDraggingInfo(files: [URL(fileURLWithPath: "/fixtures/elsewhere/x.txt")], sequence: 2)
            again.draggingLocation = drag.draggingLocation
            _ = outline.draggingEntered(again)
            clock += 1
            _ = outline.draggingUpdated(again)
            #expect(await HiddenWindows.waitUntil { flashes.first?.on == true })
            again.draggingLocation.y += 30
            _ = outline.draggingUpdated(again)
            try await Task.sleep(for: .milliseconds(150))
            #expect(flashes.last?.on == false)
            #expect(rig.spy.chosen.count == chosen)
            outline.draggingExited(again)
        }

        /// Where the system does not flash a row (macOS 26: Finder's sidebar there opens the folder when the steps
        /// are over, its row's mark unchanged throughout, seen in recordings), nor does the sidebar: after the
        /// user's delay and the system's four steps the folder opens at once, with no flash and no three tenths
        /// of a second waited for one.
        @Test func whereTheSystemDoesNotFlashTheFolderOpensWhenTheStepsAreOver() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let outline = rig.outline
            let resting = outline.restingDrag
            var clock: TimeInterval = 100
            resting.now = { clock }
            resting.settings = { SpringLoading(isEnabled: true, delay: 0.5) }
            resting.flashStep = 0.02
            resting.flashes = false
            var flashes = 0
            resting.flash = { _, _ in flashes += 1 }
            let projects = try #require(rig.row("Projects"))
            let rect = outline.rect(ofRow: projects)
            let drag = FakeDraggingInfo(files: [URL(fileURLWithPath: "/fixtures/elsewhere/x.txt")], sequence: 1)
            drag.draggingLocation = outline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            _ = outline.draggingEntered(drag)
            // The delay is over, but not yet the system's four steps after it.
            clock += 0.5 + 0.02 * 3
            _ = outline.draggingUpdated(drag)
            #expect(rig.spy.chosen.isEmpty)
            // The steps are over: the folder opens in that same call, with nothing waited for.
            clock += 0.03
            _ = outline.draggingUpdated(drag)
            #expect(rig.spy.chosen.count == 1)
            #expect(flashes == 0)
            // Once for each rest.
            clock += 1
            _ = outline.draggingUpdated(drag)
            #expect(rig.spy.chosen.count == 1)
            outline.draggingExited(drag)
        }

        /// A place a drag springs open is told to the window as that, not as a click, and the sidebar says when
        /// a drag that has been over it is over and whether it was dropped on it: the window goes back to where
        /// it was when the drag ends without a drop in it, as in Finder.
        @Test func theSidebarTellsItsWindowOfAPlaceSprungOpenAndOfTheDragsEnd() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let folder = scratch.url.appendingPathComponent("Projects", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = scratch.url.appendingPathComponent("notes.txt")
            FileManager.default.createFile(atPath: file.path, contents: Data("x".utf8))
            let rig = try makeRig(Fixture.snapshot(favorites: [SidebarItem(id: "favorite:9", title: "Projects", kind: .folder(folder), url: folder)]))
            rig.sidebar.drops.modifiers = { [] }
            let outline = rig.outline
            let resting = outline.restingDrag
            var clock: TimeInterval = 100
            resting.now = { clock }
            resting.settings = { SpringLoading(isEnabled: true, delay: 0.5) }
            resting.flashStep = 0
            resting.flashes = false

            // Held on the folder until it springs open, then cancelled.
            let cancelled = FakeDraggingInfo(files: [file], sequence: 1)
            _ = outline.draggingEntered(cancelled)
            #expect(try rig.hold(cancelled, over: "Projects") == .move)
            clock += 1
            _ = outline.draggingUpdated(cancelled)
            #expect(rig.spy.sprung == [.folder(folder)])
            #expect(rig.spy.chosen.map(\.location) == [.folder(folder)])
            outline.draggingEnded(cancelled)
            #expect(rig.spy.dragsEnded == [false])

            // Dropped on the row: the system says that the drop is concluded and that the drag has ended.
            let dropped = FakeDraggingInfo(files: [file], sequence: 2)
            _ = outline.draggingEntered(dropped)
            #expect(try rig.hold(dropped, over: "Projects") == .move)
            #expect(outline.performDragOperation(dropped))
            outline.concludeDragOperation(dropped)
            outline.draggingEnded(dropped)
            #expect(rig.spy.dragsEnded == [false, true, false])
            #expect(rig.spy.dropped.count == 1)
        }

        /// The system flashes a row from macOS 27 on, and its own Finder shows which it is.
        @Test func theSidebarFlashesWhereTheSystemDoes() {
            if #available(macOS 27.0, *) {
                #expect(RestingDragSpring.systemFlashes)
            } else {
                #expect(!RestingDragSpring.systemFlashes)
            }
        }

        /// The flash itself: on a row that is the place of a drop in the key window, the colour of its mark turns to
        /// that colour's "pressed" variant and back, as the system flashes a row; in a window that is not the key
        /// one, where the system flashes through settings that are not public, nothing is changed. (Only where the
        /// system flashes: on macOS 26 the mark is built differently and nothing flashes it.)
        @Test(.enabled(if: RestingDragSpring.systemFlashes)) func theFlashTurnsTheMarksColourToItsPressedVariantAndBack() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let folder = scratch.url.appendingPathComponent("Projects", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = scratch.url.appendingPathComponent("notes.txt")
            FileManager.default.createFile(atPath: file.path, contents: Data("x".utf8))
            let rig = try makeRig(Fixture.snapshot(favorites: [SidebarItem(id: "favorite:9", title: "Projects", kind: .folder(folder), url: folder)]))
            rig.sidebar.drops.modifiers = { [] }
            let outline = rig.outline
            for (index, appearance) in [NSAppearance.Name.darkAqua, .aqua].enumerated() {
                rig.window.appearance = NSAppearance(named: appearance)
                rig.window.layoutIfNeeded()
                // (The sidebar builds its rows anew for another appearance.)
                #expect(await HiddenWindows.waitUntil { rig.row("Projects") != nil })
                await HiddenWindows.settle(0.2)
                // (A drag of its own each time: the list takes a drag it has seen leave to be over.)
                let drag = FakeDraggingInfo(files: [file], sequence: index + 1)
                // It comes in over the list, as a drag does, and is held over the folder's row.
                _ = outline.draggingEntered(drag)
                let operation = try rig.hold(drag, over: "Projects")
                #expect(operation == .move, "\(appearance.rawValue): \(operation.rawValue)")
                let row = try #require(rig.row("Projects"))
                let rowView = try #require(outline.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView)
                func markColour() -> CGColor? {
                    rowView.subviews.lazy.compactMap { $0 as? NSVisualEffectView }.first?.layer?.sublayers?.first { $0.backgroundColor != nil }?.backgroundColor
                }
                // As in the key window.
                rowView.isEmphasized = true
                await HiddenWindows.settle(0.2)
                let before = try #require(markColour())
                var pressed: CGColor?
                rowView.effectiveAppearance.performAsCurrentDrawingAppearance {
                    pressed = NSColor(cgColor: before)?.withSystemEffect(.pressed).usingColorSpace(.sRGB)?.cgColor
                }
                rowView.isSpringFlashing = true
                #expect(rowView.isSpringFlashing, "\(appearance.rawValue)")
                #expect(markColour() == pressed && markColour() != before, "\(appearance.rawValue)")
                rowView.isSpringFlashing = false
                #expect(markColour() == before, "\(appearance.rawValue)")
                // Not the key window: nothing changes.
                rowView.isEmphasized = false
                await HiddenWindows.settle(0.2)
                let grey = markColour()
                rowView.isSpringFlashing = true
                #expect(!rowView.isSpringFlashing && markColour() == grey, "\(appearance.rawValue)")
                outline.draggingExited(drag)
            }
        }

        /// A drag held still while the list scrolls under it (at its top or its foot) springs open the folder that
        /// is under the pointer when the wait is over, as Finder's sidebar does: the folders the list brings under
        /// the pointer do not start the wait over. (Started over at every new row, the wait never ended while the
        /// list scrolled.) Moving the pointer starts it over.
        @Test func aDragHeldStillWhileTheListScrollsSpringsOpenTheFolderUnderThePointer() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            // A window too low for the whole list, so that the list scrolls.
            rig.window.setContentSize(NSSize(width: 220, height: 240))
            rig.window.layoutIfNeeded()
            let outline = rig.outline
            var clock: TimeInterval = 100
            outline.restingDrag.now = { clock }
            outline.restingDrag.settings = { SpringLoading(isEnabled: true, delay: 0.5) }
            outline.restingDrag.flashStep = 0
            let scroll = try #require(outline.enclosingScrollView)
            let clip = scroll.contentView
            let projects = try #require(rig.row("Projects")), applications = try #require(rig.row("Applications"))
            let pitch = outline.rect(ofRow: applications).minY - outline.rect(ofRow: projects).minY
            #expect(pitch > 0)
            outline.scrollRowToVisible(applications)
            let rect = outline.rect(ofRow: projects)
            let drag = FakeDraggingInfo(files: [URL(fileURLWithPath: "/fixtures/elsewhere/x.txt")], sequence: 1)
            drag.draggingLocation = outline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            _ = outline.draggingEntered(drag)

            // The list scrolls one row on under the pointer, which stays where it is in the window: Applications is
            // under it now, and the wait goes on.
            clock += 0.3
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y + pitch))
            scroll.reflectScrolledClipView(clip)
            #expect(outline.row(at: outline.convert(drag.draggingLocation, from: nil)) == applications)
            _ = outline.draggingUpdated(drag)
            try await Task.sleep(for: .milliseconds(50))
            #expect(rig.spy.chosen.isEmpty)
            // The wait is over: the folder under the pointer now opens.
            clock += 0.3
            _ = outline.draggingUpdated(drag)
            #expect(await HiddenWindows.waitUntil { !rig.spy.chosen.isEmpty })
            #expect(rig.spy.chosen.last?.location == .folder(Fixture.applications))

            // The pointer moves to another folder: the wait starts over there.
            let startup = try #require(rig.row("Startup"))
            outline.scrollRowToVisible(startup)
            let other = outline.rect(ofRow: startup)
            drag.draggingLocation = outline.convert(NSPoint(x: other.midX, y: other.midY), to: nil)
            _ = outline.draggingUpdated(drag)
            clock += 0.3
            _ = outline.draggingUpdated(drag)
            try await Task.sleep(for: .milliseconds(50))
            #expect(rig.spy.chosen.count == 1)
            clock += 0.3
            _ = outline.draggingUpdated(drag)
            #expect(await HiddenWindows.waitUntil { rig.spy.chosen.count == 2 })
            outline.draggingExited(drag)
        }

        // MARK: Changing the favourites (Finder's own list; a stand-in here)

        /// Adding a favourite changes Finder's own sidebar, so the user is asked once. "Cancel" changes
        /// nothing; after "Change Favorites" the items are added in their order and nothing is asked again.
        @Test func addingAFavouriteAsksOnceThenChangesFindersList() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let list = RecordingFavorites()
            world.services.sidebarFavorites = list
            let rig = try makeRig(world: world)
            #expect(rig.sidebar.canAddFavorites)
            let a = URL(fileURLWithPath: "/fixtures/a", isDirectory: true)
            let b = URL(fileURLWithPath: "/fixtures/b", isDirectory: true)

            world.windows.answers = [.alertSecondButtonReturn]
            rig.sidebar.addFavorites([a])
            await rig.sidebar.favoritesTask?.value
            let question = try #require(world.windows.asked.first)
            #expect(question.messageText == "Do you want Explorer to change Finder’s sidebar?")
            #expect(question.buttons.map(\.title) == ["Change Favorites", "Cancel"])
            #expect(list.changes.isEmpty)

            world.windows.answers = [.alertFirstButtonReturn]
            rig.sidebar.addFavorites([a, b])
            await rig.sidebar.favoritesTask?.value
            #expect(list.changes == [.add(a, .last), .add(b, .after(100))])
            #expect(world.store.object(forKey: SidebarFavorites.consentKey) as? Bool == true)

            // Not asked again.
            rig.sidebar.addFavorites([a])
            await rig.sidebar.favoritesTask?.value
            #expect(world.windows.asked.count == 2)
            #expect(list.changes.count == 3)

            // The list refuses: that is said.
            list.accepts = false
            rig.sidebar.addFavorites([b])
            await rig.sidebar.favoritesTask?.value
            #expect(world.windows.asked.count == 3)
            #expect(world.windows.asked.last?.messageText == "“b” couldn’t be added to the sidebar.")
        }

        /// Without a list that can be changed (every test but these) nothing about favourites is offered.
        @Test func whereTheListCannotBeChangedNothingIsOffered() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            #expect(!rig.sidebar.canAddFavorites)
            let heading = try #require(rig.heading("Favorites"))
            let drag = FakeDraggingInfo(files: [URL(fileURLWithPath: "/fixtures/a", isDirectory: true)], sequence: 1)
            #expect(rig.sidebar.outlineView(rig.outline, validateDrop: drag, proposedItem: heading, proposedChildIndex: 1) == [])
            #expect(rig.sidebar.outlineView(rig.outline, pasteboardWriterForItem: try #require(rig.node("Projects"))) == nil)
            rig.sidebar.addFavorites([URL(fileURLWithPath: "/fixtures/a", isDirectory: true)])
            await rig.sidebar.favoritesTask?.value
            #expect(rig.world.windows.asked.isEmpty)
        }

        /// A favourite's menu ends with Finder's "Remove from Sidebar", which takes the entry out of the
        /// list (never the folder); a favourite that cannot be reached can be removed the same way.
        @Test func aFavouriteCanBeRemovedFromTheSidebar() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let list = RecordingFavorites()
            world.services.sidebarFavorites = list
            world.store.set(true, forKey: SidebarFavorites.consentKey)
            let rig = try makeRig(world: world)
            func titles(_ title: String) throws -> [String] {
                let row = try #require(rig.row(title))
                return rig.sidebar.menu(forRow: row)?.items.map { $0.isSeparatorItem ? "-" : $0.title } ?? []
            }
            #expect(try titles("Projects") == ["Open in New Tab", "Show in Enclosing Folder", "-", "Get Info", "-", "Remove from Sidebar"])
            #expect(try titles("Gone") == ["Remove from Sidebar"])
            // Not a favourite: a disk, a tag, Recents.
            #expect(try !titles("Stick").contains("Remove from Sidebar"))
            #expect(try titles("Recents") == ["Open in New Tab"])
            let row = try #require(rig.row("Applications"))
            let menu = try #require(rig.sidebar.menu(forRow: row))
            let item = try #require(menu.items.first { $0.title == "Remove from Sidebar" })
            #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
            await rig.sidebar.favoritesTask?.value
            #expect(list.changes == [.remove(2)])
            #expect(world.windows.asked.isEmpty)
        }

        /// Files dropped in a gap between the favourites become favourites there; a favourite's own row can
        /// be dragged to another gap. Gaps elsewhere take nothing.
        @Test func favouritesAreAddedAndMovedByDroppingBetweenThem() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let list = RecordingFavorites()
            world.services.sidebarFavorites = list
            world.store.set(true, forKey: SidebarFavorites.consentKey)
            let rig = try makeRig(world: world)
            let heading = try #require(rig.heading("Favorites"))
            let folder = URL(fileURLWithPath: "/fixtures/new", isDirectory: true)

            // After the second favourite (entry 2).
            let files = FakeDraggingInfo(files: [folder], sequence: 1)
            #expect(rig.sidebar.outlineView(rig.outline, validateDrop: files, proposedItem: heading, proposedChildIndex: 2) == .link)
            #expect(rig.sidebar.outlineView(rig.outline, acceptDrop: files, item: heading, childIndex: 2))
            await rig.sidebar.favoritesTask?.value
            #expect(list.changes == [.add(folder, .after(2))])
            // Above the first favourite.
            let top = FakeDraggingInfo(files: [folder], sequence: 2)
            #expect(rig.sidebar.outlineView(rig.outline, acceptDrop: top, item: heading, childIndex: 0))
            await rig.sidebar.favoritesTask?.value
            #expect(list.changes.last == .add(folder, .first))

            // A favourite's row carries its entry while dragged, and moves to the gap it is dropped in.
            let notes = try #require(rig.node("Notes.txt"))
            let carried = try #require(rig.sidebar.outlineView(rig.outline, pasteboardWriterForItem: notes) as? NSPasteboardItem)
            #expect(carried.string(forType: SidebarFavorites.dragType) == "3")
            let moving = FakeDraggingInfo(files: [], sequence: 3)
            moving.draggingPasteboard.declareTypes([SidebarFavorites.dragType], owner: nil)
            moving.draggingPasteboard.setString("3", forType: SidebarFavorites.dragType)
            #expect(rig.sidebar.outlineView(rig.outline, validateDrop: moving, proposedItem: heading, proposedChildIndex: 1) == .move)
            #expect(rig.sidebar.outlineView(rig.outline, acceptDrop: moving, item: heading, childIndex: 1))
            await rig.sidebar.favoritesTask?.value
            #expect(list.changes.last == .move(3, .after(1)))
            // Dropped right after itself: nothing.
            #expect(rig.sidebar.outlineView(rig.outline, validateDrop: moving, proposedItem: heading, proposedChildIndex: 3) == [])
            // A favourite is not dropped on a row, and nothing goes into the gaps of another section.
            let projects = try #require(rig.node("Projects"))
            #expect(rig.sidebar.outlineView(rig.outline, validateDrop: moving, proposedItem: projects, proposedChildIndex: NSOutlineViewDropOnItemIndex) == [])
            let locations = try #require(rig.heading("Locations"))
            #expect(rig.sidebar.outlineView(rig.outline, validateDrop: files, proposedItem: locations, proposedChildIndex: 1) == [])
            #expect(list.changes.count == 3)
        }

        @Test func aRightClickOffersWhatTheRowCanDo() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            func titles(_ title: String) throws -> [String] {
                let row = try #require(rig.row(title))
                return rig.sidebar.menu(forRow: row)?.items.map { $0.isSeparatorItem ? "-" : $0.title } ?? []
            }
            func choose(_ title: String, in rowTitle: String) throws {
                let row = try #require(rig.row(rowTitle))
                let menu = try #require(rig.sidebar.menu(forRow: row))
                let item = try #require(menu.items.first { $0.title == title })
                let action = try #require(item.action)
                #expect(NSApp.sendAction(action, to: item.target, from: item))
            }
            // A folder: a new tab, the folder around it, its Info window.
            #expect(try titles("Projects") == ["Open in New Tab", "Show in Enclosing Folder", "-", "Get Info"])
            // A search has no folder around it and no information window.
            #expect(try titles("Recents") == ["Open in New Tab"])
            #expect(try titles("Red") == ["Open in New Tab"])
            // A file among the favourites is not a place to show.
            #expect(try titles("Notes.txt") == ["Show in Enclosing Folder", "-", "Get Info"])
            // A disk that can be ejected offers that.
            #expect(try titles("Stick") == ["Open in New Tab", "Show in Enclosing Folder", "-", "Get Info", "-", "Eject “Stick”"])
            #expect(try titles("Startup") == ["Open in New Tab", "Show in Enclosing Folder", "-", "Get Info"])
            // AirDrop and Network are places without a folder; nothing for a favourite that cannot be
            // reached, a heading.
            #expect(try titles("AirDrop") == ["Open in New Tab"])
            #expect(try titles("Network") == ["Open in New Tab"])
            #expect(try titles("Gone").isEmpty)
            let heading = try #require(rig.heading("Favorites"))
            #expect(rig.sidebar.menu(forRow: rig.outline.row(forItem: heading)) == nil)

            try choose("Open in New Tab", in: "Projects")
            #expect(rig.spy.chosen.last?.location == .folder(Fixture.projects))
            #expect(rig.spy.chosen.last?.modifiers == [.command])
            try choose("Show in Enclosing Folder", in: "Projects")
            #expect(rig.spy.revealed == [Fixture.projects])
            // What holds a disk is the computer.
            try choose("Show in Enclosing Folder", in: "Startup")
            #expect(rig.spy.chosen.last?.location == .computer)
            try choose("Get Info", in: "Notes.txt")
            #expect(rig.world.info.requests.last == [Fixture.notes])
            try choose("Eject “Stick”", in: "Stick")
            await rig.sidebar.ejectTask?.value
            #expect(rig.volumes.ejected.map(\.volume.url) == [Fixture.stickURL])
        }

        @Test func aClickOnAHeadingDoesNothing() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let heading = try #require(rig.heading("Favorites"))
            let rect = rig.outline.rect(ofRow: rig.outline.row(forItem: heading))
            HiddenWindows.click(rig.outline, at: NSPoint(x: rect.minX + 30, y: rect.midY))
            #expect(rig.spy.chosen.isEmpty)
            #expect(rig.outline.selectedRow == -1)
        }

        @Test func theSidebarNeverTakesTheKeyboard() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let files = KeyboardHolder(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
            rig.window.contentView?.addSubview(files)
            rig.window.makeFirstResponder(files)
            try rig.click("Projects")
            #expect(rig.window.firstResponder === files)
            #expect(!rig.outline.acceptsFirstResponder)
        }

        // MARK: The highlight

        @Test func showCurrentHighlightsTheRowOfThePlaceAndNeverCallsTheDelegate() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            #expect(rig.highlighted == nil)
            rig.sidebar.showCurrent(.folder(Fixture.projects))
            #expect(rig.highlighted == "Projects")
            // However the folder's URL is written.
            rig.sidebar.showCurrent(.folder(URL(fileURLWithPath: "/Users/tester/./Projects")))
            #expect(rig.highlighted == "Projects")
            rig.sidebar.showCurrent(.tag("Red"))
            #expect(rig.highlighted == "Red")
            rig.sidebar.showCurrent(.recents)
            #expect(rig.highlighted == "Recents")
            rig.sidebar.showCurrent(.computer)
            #expect(rig.highlighted == "Computer")
            // The home folder is the first row that shows it, top to bottom.
            rig.sidebar.showCurrent(.folder(Fixture.home))
            #expect(rig.highlighted == "tester")
            // A folder inside a favourite is not the favourite; neither is a tag the sidebar does not list.
            rig.sidebar.showCurrent(.folder(Fixture.projects.appendingPathComponent("deeper", isDirectory: true)))
            #expect(rig.highlighted == nil)
            rig.sidebar.showCurrent(.tag("Later"))
            #expect(rig.highlighted == nil)
            rig.sidebar.showCurrent(.search("words", .thisMac))
            #expect(rig.highlighted == nil)
            #expect(rig.spy.chosen.isEmpty)
            #expect(rig.world.workspace.opened.isEmpty)
        }

        @Test func aPlaceToldBeforeTheViewExistsIsHighlightedOnceItDoes() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let sidebar = SidebarViewController(content: FixtureSidebarContent(), volumes: RecordingVolumes(), disks: FixtureDisks(),
                                                services: world.services, home: Fixture.home)
            sidebar.showCurrent(.folder(Fixture.stickURL))
            _ = try hostOffDisplay(sidebar)
            let row = sidebar.outlineView.selectedRow
            #expect((sidebar.outlineView.item(atRow: row) as? SidebarNode)?.item?.title == "Stick")
        }

        // MARK: All Tags…

        @Test func allTagsShowsTheRestOfFindersTagListInPlaceAndHidesItAgain() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let before = rig.lines
            let red = try #require(rig.node("Red"))
            rig.sidebar.showCurrent(.tag("Work"))

            try rig.click("All Tags…")
            // The whole list, in Finder's order, with "All Tags…" still last.
            #expect(Array(rig.lines.suffix(6)) == ["[Tags]", "Red", "Later", "Work", "Archive", "All Tags…"])
            #expect(rig.sidebar.showsAllTags)
            #expect(rig.spy.chosen.isEmpty)
            // The rows that were there are the same rows, and the highlight has not moved off its place.
            #expect(rig.node("Red") === red)
            #expect(rig.highlighted == "Work")
            // A tag that was hidden is a place like the others, with its colour.
            #expect(rig.sidebar.outlineView(rig.outline, tintConfigurationForItem: try #require(rig.node("Later")))?.baseTintColor
                == TagPalette.color(forLabelNumber: 4))
            try rig.click("Later")
            #expect(rig.spy.chosen.last?.location == .tag("Later"))
            #expect(rig.highlighted == "Later")

            try rig.click("All Tags…")
            #expect(rig.lines == before)
            #expect(!rig.sidebar.showsAllTags)
            // The place shown has no row any more.
            #expect(rig.highlighted == nil)
        }

        // MARK: Changes

        @Test func aChangedSnapshotInsertsAndRemovesRowsAndKeepsTheHighlight() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            rig.sidebar.showCurrent(.folder(Fixture.stickURL))
            let kept = try #require(rig.node("Stick"))
            let keptHeading = try #require(rig.heading("Locations"))
            let projects = try #require(rig.node("Projects"))
            let reloads = ReloadCounter(rig.outline)

            // A favourite is added in the middle and another removed; a second disk is mounted; a tag goes.
            let music = SidebarItem(id: "favorite:9", title: "Music", kind: .folder(URL(fileURLWithPath: "/Users/tester/Music", isDirectory: true)))
            rig.content.set(Fixture.snapshot(
                favorites: [Fixture.projectsRow, music, Fixture.notesRow, Fixture.goneRow],
                locations: [Fixture.iCloudRow, Fixture.homeRow, Fixture.computerRow, Fixture.startupRow, Fixture.secondRow,
                            Fixture.stickRow, Fixture.networkRow, Fixture.airDropRow, Fixture.trashRow],
                tags: [Fixture.workRow, Fixture.allTagsRow]))
            #expect(rig.lines == [
                "Recents", "Shared",
                "[Favorites]", "Projects", "Music", "Notes.txt", "Gone",
                "[Locations]", "iCloud Drive", "tester", "Computer", "Startup", "Second", "Stick", "Network", "AirDrop", "Trash",
                "[Tags]", "Work", "All Tags…",
            ])
            // The rows that stayed are the same objects (nothing was rebuilt), and the highlight is where
            // it was although its row number changed.
            #expect(rig.node("Stick") === kept)
            #expect(rig.heading("Locations") === keptHeading)
            #expect(rig.node("Projects") === projects)
            #expect(rig.highlighted == "Stick")
            #expect(reloads.count == 0)
            #expect(rig.spy.chosen.isEmpty)
            #expect(rig.cell("Second")?.ejectButton.isHidden == false)

            // The highlighted volume is ejected: its row goes and nothing is highlighted.
            rig.content.set(Fixture.snapshot(locations: [Fixture.iCloudRow, Fixture.homeRow, Fixture.startupRow, Fixture.trashRow]))
            #expect(rig.row("Stick") == nil)
            #expect(rig.highlighted == nil)
            // It is mounted again: the window still shows it, so it is highlighted again.
            rig.content.set(Fixture.snapshot())
            #expect(rig.highlighted == "Stick")
            #expect(reloads.count == 0)
            #expect(rig.spy.chosen.isEmpty)
        }

        @Test func aRowWhoseTitleOrKindChangedIsRedrawnInPlace() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            rig.sidebar.showCurrent(.folder(Fixture.stickURL))
            let node = try #require(rig.node("Stick"))
            // The volume is renamed (its row stays the same row), and the red tag turns blue.
            var renamed = Fixture.stickRow
            renamed.title = "Renamed"
            let blue = SidebarItem(id: "tag:Red", title: "Red", kind: .tag(name: "Red", colorIndex: 4))
            rig.content.set(Fixture.snapshot(
                locations: [Fixture.iCloudRow, Fixture.homeRow, Fixture.computerRow, Fixture.startupRow, renamed,
                            Fixture.networkRow, Fixture.airDropRow, Fixture.trashRow],
                tags: [blue, Fixture.workRow, Fixture.allTagsRow]))
            #expect(rig.node("Renamed") === node)
            #expect(rig.cell("Renamed")?.titleField.stringValue == "Renamed")
            #expect(rig.row("Stick") == nil)
            #expect(rig.highlighted == "Renamed")
            let red = try #require(rig.node("Red"))
            #expect(rig.sidebar.outlineView(rig.outline, tintConfigurationForItem: red)?.baseTintColor == TagPalette.color(forLabelNumber: 4))
        }

        @Test func theSidebarFillsWhenFindersListsArriveLater() async throws {
            defer { HiddenWindows.closeAll() }
            // Before the first read the store has no sections at all.
            let rig = try makeRig(SidebarSnapshot(sections: []))
            #expect(rig.lines.isEmpty)
            rig.sidebar.showCurrent(.folder(Fixture.projects))
            rig.content.set(Fixture.snapshot())
            #expect(rig.lines.count == 20)
            #expect(rig.lines.prefix(4) == ["Recents", "Shared", "[Favorites]", "Projects"])
            #expect(rig.highlighted == "Projects")
        }

        // MARK: Hidden sections

        @Test func aSectionTheUserHidStaysHiddenThroughChanges() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            rig.sidebar.showCurrent(.folder(Fixture.projects))
            let favorites = try #require(rig.heading("Favorites"))
            // What the outline view's own Hide button does.
            rig.outline.collapseItem(favorites)
            #expect(rig.lines.prefix(4) == ["Recents", "Shared", "[Favorites]", "[Locations]"])
            #expect(rig.highlighted == nil)

            let music = SidebarItem(id: "favorite:9", title: "Music", kind: .folder(URL(fileURLWithPath: "/Users/tester/Music", isDirectory: true)))
            rig.content.set(Fixture.snapshot(favorites: [music, Fixture.projectsRow]))
            #expect(rig.lines.prefix(4) == ["Recents", "Shared", "[Favorites]", "[Locations]"])

            // Shown again, it has the rows of the newest lists, and the highlight is back.
            rig.outline.expandItem(favorites)
            #expect(rig.lines.prefix(5) == ["Recents", "Shared", "[Favorites]", "Music", "Projects"])
            #expect(rig.highlighted == "Projects")
            // Tests save no interface state.
            #expect(rig.world.store.values[SidebarViewController.collapsedKey] == nil)
        }

        @Test func hiddenSectionsAreRememberedOnlyWhenInterfaceStateIsSaved() async throws {
            defer { HiddenWindows.closeAll() }
            // Saved into the world's memory store, never into real settings.
            let world = TestWorld()
            world.services.savesInterfaceState = true
            let rig = try makeRig(world: world)
            let tags = try #require(rig.heading("Tags"))
            rig.outline.collapseItem(tags)
            #expect(world.store.values[SidebarViewController.collapsedKey] as? [String] == ["section:tags"])

            // The next window starts with that section hidden.
            let second = SidebarViewController(content: FixtureSidebarContent(), volumes: RecordingVolumes(), disks: FixtureDisks(),
                                               services: world.services, home: Fixture.home)
            _ = try hostOffDisplay(second)
            let last = second.outlineView.item(atRow: second.outlineView.numberOfRows - 1) as? SidebarNode
            #expect(last?.content == .heading(title: "Tags"))

            rig.outline.expandItem(tags)
            #expect(world.store.values[SidebarViewController.collapsedKey] as? [String] == [])
        }

        // MARK: Pictures

        /// The sidebar as the sidebar item of a split view, as in a browser window, behind the wallpaper.
        @Test(.enabled(if: HiddenWindows.picturesPossible)) func pictureOfTheSidebar() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let content = FixtureSidebarContent(Fixture.snapshot(
                favorites: [Fixture.projectsRow, Fixture.applicationsRow, Fixture.goneRow],
                locations: [Fixture.iCloudRow, Fixture.homeRow, Fixture.startupRow, Fixture.stickRow, Fixture.airDropRow, Fixture.trashRow]))
            let volumes = RecordingVolumes([Fixture.startup, Fixture.stick])
            let sidebar = SidebarViewController(content: content, volumes: volumes, disks: FixtureDisks(),
                                                services: world.services, home: Fixture.home)
            let split = NSSplitViewController()
            split.addSplitViewItem(NSSplitViewItem(sidebarWithViewController: sidebar))
            let files = NSViewController()
            files.view = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 760))
            split.addSplitViewItem(NSSplitViewItem(viewController: files))
            let window = try hostOffDisplay(split, size: NSSize(width: 460, height: 860), placement: .belowDesktop)
            sidebar.showCurrent(.folder(Fixture.projects))
            try HiddenWindows.checkNothingVisible()
            try HiddenWindows.saveSnapshot(window, named: "sidebar")
            // With every tag listed.
            let row = try #require((0..<sidebar.outlineView.numberOfRows).first {
                (sidebar.outlineView.item(atRow: $0) as? SidebarNode)?.item?.kind == .allTags
            })
            let rect = sidebar.outlineView.rect(ofRow: row)
            HiddenWindows.click(sidebar.outlineView, at: NSPoint(x: rect.midX, y: rect.midY))
            sidebar.showCurrent(.tag("Later"))
            try HiddenWindows.saveSnapshot(window, named: "sidebar-all-tags")
        }
    }
}

/// Counts whole reloads of an outline view: a sidebar that changes row by row never needs one.
private final class ReloadCounter {
    private(set) var count = 0

    init(_ outline: SidebarOutlineView) {
        outline.onReload = { [weak self] in self?.count += 1 }
    }
}
