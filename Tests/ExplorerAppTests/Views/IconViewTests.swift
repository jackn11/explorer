import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
import UniformTypeIdentifiers
@testable import ExplorerApp

/// Icon view, in a window nobody can see, on folders that exist only in the test.
extension UITests {
    @Suite struct IconViewTests {
        private typealias Rig = ViewRig<IconViewController>

        private func makeRig(_ world: TestWorld = TestWorld(), placement: HiddenPlacement = .offDisplay) throws -> Rig {
            Fixtures.tree(in: world)
            return try ViewRigs.make(IconViewController(services: world.services), in: world,
                                     size: NSSize(width: 700, height: 480), placement: placement)
        }

        private func show(_ rig: Rig, _ path: String, selecting urls: [URL] = []) async {
            rig.content.show(Fixtures.place(path), selecting: urls)
            _ = await HiddenWindows.waitUntil { rig.content.summary.state != .loading }
            rig.display()
        }

        private func names(_ rig: Rig) -> [String] { rig.content.selectedItems.map(\.name) }

        private func item(_ rig: Rig, _ row: Int) -> IconItem? {
            rig.content.collection.item(at: IndexPath(item: row, section: 0)) as? IconItem
        }

        private func center(_ rig: Rig, _ row: Int) -> NSPoint {
            let frame = rig.content.collection.frameForItem(at: row)
            return NSPoint(x: frame.midX, y: frame.minY + 30)
        }

        private func url(_ name: String) -> URL { URL(fileURLWithPath: "/fixtures/root/" + name) }

        /// What the user selects while a place is still being read is the selection: the item the window
        /// had asked for is not selected again (and scrolled back to) with the next items to arrive. And
        /// what is asked for by a path that spells the folder another way, as through a link, is found by
        /// its name in the folder shown, as the list and column views find it.
        @Test func aSelectionMadeWhileThePlaceIsReadIsNotTakenBack() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.sources.manual = true
            let rig = try makeRig(world)
            rig.content.show(Fixtures.place("/fixtures/root"), selecting: [url("zebra.pdf")])
            let source = try #require(world.sources.made.last?.source)
            source.send(.reset)
            source.send(.added([.fixture("/fixtures/root/notes.txt", file: 4), .fixture("/fixtures/root/zebra.pdf", file: 5)]))
            rig.display()
            #expect(names(rig) == ["zebra.pdf"])
            // The user clicks the other one while more is still to come.
            let collection = rig.content.collection
            collection.selectionIndexPaths = [IndexPath(item: 0, section: 0)]
            rig.content.collectionView(collection, didSelectItemsAt: [IndexPath(item: 0, section: 0)])
            #expect(names(rig) == ["notes.txt"])
            source.send(.added([.fixture("/fixtures/root/Alpha", isDirectory: true, file: 1)]))
            rig.display()
            #expect(names(rig) == ["notes.txt"])
            source.send(.finishedInitialLoad)
            rig.display()
            #expect(names(rig) == ["notes.txt"])
            // Asked for under another spelling of the folder: found by its name.
            rig.content.select([URL(fileURLWithPath: "/another/way/to/root/zebra.pdf")])
            #expect(names(rig) == ["zebra.pdf"])
        }

        /// View Options' "Show icon preview" applies to the icons in view at once (an icon reads it when
        /// it is made).
        @Test func showIconPreviewAppliesToTheIconsInViewAtOnce() async throws {
            defer { HiddenWindows.closeAll() }
            var settings = BrowserSettings()
            settings.iconShowsThumbnails = false
            let world = TestWorld(settings: settings)
            let rig = try makeRig(world)
            await show(rig, "/fixtures/root")
            await HiddenWindows.settle(0.2)
            #expect(world.icons.thumbnailRequests.isEmpty)
            world.settings.update { $0.iconShowsThumbnails = true }
            rig.display()
            #expect(await HiddenWindows.waitUntil { !world.icons.thumbnailRequests.isEmpty })
        }

        @Test func itemsShowTheirNamesAndIconsInTheSortOrderWithoutHiddenFiles() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            #expect(rig.content.summary == ContentSummary(state: .loaded, itemCount: 5, selectedCount: 0))
            let shown = (0..<5).compactMap { item(rig, $0)?.nameField.stringValue }
            #expect(shown == ["Alpha", "Beta", "Empty", "notes.txt", "zebra.pdf"])
            #expect(item(rig, 0)?.iconView.image === rig.world.icons.blank)
            // The icon is a square of the icon size at the top of its cell, the name under it.
            let first = try #require(item(rig, 0))
            #expect(first.iconView.frame.size == NSSize(width: 64, height: 64))
            #expect(first.nameField.frame.minY >= first.iconView.frame.maxY)
            // Items are laid out left to right, then in rows.
            let frames = (0..<5).map { rig.content.collection.frameForItem(at: $0) }
            #expect(frames[1].minX > frames[0].minX && frames[1].minY == frames[0].minY)
        }

        /// Finder's icon view options: with "Label position: Right" the name stands beside its icon and the
        /// cells are wider than they are tall; with "Show item info" a second line under the name says how
        /// many items a folder holds (or a picture's size), read off the main thread; a background colour
        /// is drawn behind the icons. A folder's own options (Finder's, per folder) come before the general
        /// ones.
        @Test func labelPositionItemInfoAndBackgroundAreAsViewOptionsSay() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.services.itemInfo = { item in
                item.isFolder ? ItemInfo.words(forItems: item.name == "Alpha" ? 3 : 1) : (item.name == "zebra.pdf" ? nil : ItemInfo.words(forWidth: 1280, height: 720))
            }
            let rig = try makeRig(world)
            await show(rig, "/fixtures/root")
            let alpha = try #require(item(rig, 0))
            // At first: names under the icons, no info line.
            #expect(alpha.nameField.frame.minY >= alpha.iconView.frame.maxY)
            #expect(alpha.infoField.isHidden)
            let under = alpha.view.frame.size

            world.settings.update { $0.iconShowsItemInfo = true }
            rig.display()
            #expect(rig.content.showsItemInfo)
            #expect(await HiddenWindows.waitUntil { self.item(rig, 0)?.infoField.stringValue == "3 items" })
            #expect(item(rig, 1)?.infoField.stringValue == "1 item")
            #expect(await HiddenWindows.waitUntil { self.item(rig, 3)?.infoField.stringValue == "1,280 × 720" })
            // Nothing to say about an item: no line.
            #expect(item(rig, 4)?.infoField.isHidden == true)
            let withInfo = try #require(item(rig, 0))
            #expect(!withInfo.infoField.isHidden)
            #expect(withInfo.infoField.frame.minY >= withInfo.nameField.frame.maxY)
            #expect(withInfo.view.frame.height > under.height)
            #expect(withInfo.view.frame.width == under.width)

            world.settings.update { $0.iconLabelOnBottom = false }
            rig.display()
            let beside = try #require(item(rig, 0))
            #expect(!rig.content.labelOnBottom)
            #expect(beside.nameField.frame.minX >= beside.iconView.frame.maxX)
            #expect(beside.infoField.frame.minX == beside.nameField.frame.minX)
            #expect(beside.infoField.frame.minY >= beside.nameField.frame.maxY)
            #expect(beside.nameField.alignment == .left)
            #expect(beside.view.frame.width > beside.view.frame.height)
            #expect(beside.infoField.stringValue == "3 items")

            // The background.
            #expect(rig.content.backgroundColour == nil)
            world.settings.update { $0.iconBackground = "#204060" }
            #expect(rig.content.backgroundColour.map(IconViewController.hex(of:)) == "#204060")
            world.settings.update { $0.iconBackground = nil }
            #expect(rig.content.backgroundColour == nil)
            #expect(IconViewController.colour(fromHex: "blue") == nil)
            // A picture: it stands behind the icons at its own size, from the top left, and scrolls with them.
            let scratch = try ScratchFolder()
            let wall = try scratch.file("wall.png", try SystemIconsTests.drawPNG(width: 40, height: 30))
            world.settings.update { $0.iconBackground = wall.path }
            #expect(rig.content.backgroundPicture == wall.path)
            await rig.content.backgroundTask?.value
            let behind = try #require(rig.content.collection.backgroundView as? NSImageView)
            #expect(behind.image?.representations.first?.pixelsWide == 40)
            #expect(behind.imageScaling == .scaleNone && behind.imageAlignment == .alignTopLeft)
            #expect(rig.content.collection.backgroundViewScrollsWithContent)
            #expect(rig.content.backgroundColour == nil)
            // A file that is not there: nothing behind the icons. And back to the window's own.
            world.settings.update { $0.iconBackground = "/fixtures/missing/wall.png" }
            await rig.content.backgroundTask?.value
            #expect(rig.content.collection.backgroundView == nil)
            world.settings.update { $0.iconBackground = nil }
            #expect(rig.content.backgroundPicture == nil && rig.content.collection.backgroundView == nil)

        }

        /// A folder with icon view options of its own (Finder keeps them per folder): its label position
        /// and item info come before the general ones.
        @Test func aFoldersOwnLabelPositionAndItemInfoComeFirst() async throws {
            defer { HiddenWindows.closeAll() }
            var general = BrowserSettings()
            general.iconLabelOnBottom = false
            general.iconShowsItemInfo = true
            let world = TestWorld(settings: general)
            let own: IconViewOptions = {
                var options = IconViewOptions()
                options.labelOnBottom = true
                options.showsItemInfo = false
                return options
            }()
            world.services.folderViewSettings = { url in url.lastPathComponent == "Alpha" ? FolderViewSettings(iconView: own) : nil }
            let rig = try makeRig(world)
            await show(rig, "/fixtures/root")
            await rig.content.waitForFolderOptions()
            #expect(!rig.content.labelOnBottom && rig.content.showsItemInfo)
            await show(rig, "/fixtures/root/Alpha")
            await rig.content.waitForFolderOptions()
            #expect(rig.content.labelOnBottom && !rig.content.showsItemInfo)
        }

        /// The options a folder has of its own in Explorer's record come before the ones Finder keeps with
        /// the folder, which come before the general ones: icon size, label position and item info, in
        /// that folder only. A change there starts from what was in force (Finder's for the folder), and
        /// taken away again, Finder's are back.
        @Test func aFoldersOptionsChangedHereComeBeforeFindersAndAreItsAlone() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let finders: IconViewOptions = {
                var options = IconViewOptions()
                options.iconSize = 32
                options.showsItemInfo = true
                return options
            }()
            world.services.folderViewSettings = { url in url.lastPathComponent == "Alpha" ? FolderViewSettings(iconView: finders) : nil }
            let rig = try makeRig(world)
            let alpha = Fixtures.place("/fixtures/root/Alpha")
            await show(rig, "/fixtures/root/Alpha")
            await rig.content.waitForFolderOptions()
            #expect(rig.content.iconSize == 32 && rig.content.showsItemInfo && rig.content.labelOnBottom)
            // What View Options shows for the folder is what is in force: Finder's for it.
            let inForce = try #require(rig.content.optionsInForce)
            #expect(inForce.iconViewIconSize == 32 && inForce.iconShowsItemInfo && inForce.iconLabelOnBottom)
            // One option changed here: the folder's own, with the others as they were in force.
            world.settings.update(at: alpha, in: .icon, startingFrom: inForce) { $0.iconLabelOnBottom = false }
            #expect(!rig.content.labelOnBottom && rig.content.iconSize == 32 && rig.content.showsItemInfo)
            world.settings.update(at: alpha, in: .icon, startingFrom: rig.content.optionsInForce) { $0.iconViewIconSize = 96 }
            #expect(rig.content.iconSize == 96 && !rig.content.labelOnBottom && rig.content.showsItemInfo)
            // The general options change: not this folder's.
            world.settings.update { $0.iconViewIconSize = 48 }
            #expect(rig.content.iconSize == 96)
            // Another folder has the general ones, and back, the folder its own.
            await show(rig, "/fixtures/root")
            await rig.content.waitForFolderOptions()
            #expect(rig.content.iconSize == 48 && rig.content.labelOnBottom && !rig.content.showsItemInfo)
            #expect(rig.content.optionsInForce?.iconViewIconSize == 48)
            await show(rig, "/fixtures/root/Alpha")
            #expect(rig.content.iconSize == 96 && !rig.content.labelOnBottom)
            await rig.content.waitForFolderOptions()
            #expect(rig.content.iconSize == 96 && !rig.content.labelOnBottom && rig.content.showsItemInfo)
            // Its own taken away ("Restore to Defaults"): Finder's for the folder again.
            ViewMemory(store: world.services.store).forget(alpha, in: .icon)
            world.settings.announce()
            #expect(rig.content.iconSize == 32 && rig.content.labelOnBottom && rig.content.showsItemInfo)
        }

        /// The words of the item info line, and what is read from a real folder and a real picture.
        @Test func itemInfoCountsAFoldersItemsAndMeasuresAPicture() throws {
            #expect(ItemInfo.words(forItems: 0) == "0 items")
            #expect(ItemInfo.words(forItems: 1) == "1 item")
            #expect(ItemInfo.words(forItems: 1234) == "1,234 items")
            #expect(ItemInfo.words(forWidth: 4032, height: 3024) == "4,032 × 3,024")
            let scratch = try ScratchFolder()
            let folder = try scratch.folder("Photos")
            try Data([1]).write(to: folder.appendingPathComponent("a.txt"))
            try Data([2]).write(to: folder.appendingPathComponent("b.txt"))
            try Data([3]).write(to: folder.appendingPathComponent(".hidden"))
            #expect(ItemInfo.text(for: FileItem(url: folder, name: "Photos", displayName: "Photos", isDirectory: true)) == "2 items")
            // A file that is not a picture has no line.
            let text = try scratch.file("notes.txt", Data("hello".utf8))
            #expect(ItemInfo.text(for: FileItem(url: text, name: "notes.txt", displayName: "notes.txt", contentType: .plainText)) == nil)
        }

        /// Finder's force click in icon view: on an item's name the name is edited, on its icon Quick Look
        /// shows it; an item that was not selected is selected first.
        @Test func aForceClickOnAnIconPreviewsAndOnItsNameRenames() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root", selecting: [url("Alpha")])
            rig.content.focus()
            rig.display()
            let collection = rig.content.collection
            let path = IndexPath(item: 3, section: 0)
            let notes = try #require(collection.item(at: path) as? IconItem)
            #expect(notes.nameField.stringValue == "notes.txt")
            let iconSpot = collection.convert(NSPoint(x: notes.iconView.bounds.midX, y: notes.iconView.bounds.midY), from: notes.iconView)
            let nameSpot = collection.convert(NSPoint(x: notes.nameField.bounds.midX, y: notes.nameField.bounds.midY), from: notes.nameField)
            // The press as AppKit hands it over, on the icon.
            collection.quickLook(with: try #require(ViewEvents.mouse(.leftMouseDown, in: collection, at: iconSpot)))
            #expect(names(rig) == ["notes.txt"])
            #expect(rig.spy.quickLookToggles == 1)
            #expect(!(rig.window.firstResponder is NSTextView))
            // On the name.
            collection.quickLook(with: try #require(ViewEvents.mouse(.leftMouseDown, in: collection, at: nameSpot)))
            #expect((rig.window.firstResponder as? NSTextView)?.string == "notes.txt")
            #expect(rig.spy.quickLookToggles == 1)
            HiddenWindows.key("\u{1b}", keyCode: 53, in: rig.window)
            #expect(rig.spy.renames.isEmpty)
        }

        /// By tags, an item with several tags has an icon under each of them, as in Finder; selected under
        /// both it is one item.
        @Test func anItemWithSeveralTagsHasAnIconUnderEachOfThem() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let root = try #require(rig.world.sources.latest(for: Fixtures.place("/fixtures/root")))
            root.send(.added([.fixture("/fixtures/root/both.txt", tags: ["Red", "Work"], file: 90)]))
            #expect(await HiddenWindows.waitUntil { rig.content.summary.itemCount == 6 })
            rig.content.group = .tags
            rig.display()
            let collection = rig.content.collection
            func names(in section: Int) -> [String] {
                (0..<collection.numberOfItems(inSection: section)).compactMap {
                    (collection.item(at: IndexPath(item: $0, section: section)) as? IconItem)?.nameField.stringValue
                }
            }
            #expect(rig.content.sections.map(\.title) == ["Red", "Work", "No Tags"])
            #expect(names(in: 0) == ["both.txt", "zebra.pdf"])
            #expect(names(in: 1) == ["both.txt"])
            collection.selectionIndexPaths = [IndexPath(item: 0, section: 0), IndexPath(item: 0, section: 1)]
            #expect(rig.content.selectedItems.map(\.name) == ["both.txt"])
            #expect(rig.content.summary.selectedCount == 1)
            // Asked for by its place, it is found under the first of its tags.
            rig.content.select([url("both.txt")])
            #expect(collection.selectionIndexPaths == [IndexPath(item: 0, section: 0)])
        }

        /// With item info shown, an item shared through iCloud says who shares it, in Finder's words.
        @Test func aSharedItemsInfoLineSaysWhoSharesIt() {
            var mine = FileItem.fixture("/fixtures/cloud/mine.pages")
            mine.cloud = CloudState(download: .current, isShared: true, sharer: .me)
            var theirs = FileItem.fixture("/fixtures/cloud/theirs.pages")
            theirs.cloud = CloudState(download: .current, isShared: true, sharer: .other("Adam Lee"))
            var unnamed = FileItem.fixture("/fixtures/cloud/unnamed.pages")
            unnamed.cloud = CloudState(download: .current, isShared: true)
            var plain = FileItem.fixture("/fixtures/cloud/plain.pages")
            plain.cloud = CloudState(download: .current)
            #expect(IconViewController.sharedWords(for: mine) == "Shared by Me")
            #expect(IconViewController.sharedWords(for: theirs) == "Shared by Adam Lee")
            #expect(IconViewController.sharedWords(for: unnamed) == "Shared")
            #expect(IconViewController.sharedWords(for: plain) == nil)
            #expect(IconViewController.sharedWords(for: .fixture("/fixtures/a/local.txt")) == nil)
        }

        /// Finder's one-row groups: a group with more icons than fit in a row shows one row of them, with
        /// "Show All (N)" at the right of its heading; shown in full, the heading says "Show Less". An icon
        /// behind Show All that is asked for is shown with its group, and Select All leaves none behind.
        @Test func aGroupShowsOneRowOfIconsUntilShowAll() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let rig = try makeRig(world)
            world.sources.folders[Fixtures.folder("/fixtures/many")] = Fixtures.many(40, in: "/fixtures/many")
            await show(rig, "/fixtures/many")
            rig.content.group = .kind
            rig.display()
            let collection = rig.content.collection
            let limit = rig.content.rowLimit
            #expect(limit >= 2 && limit < 36)
            func heading(_ section: Int) throws -> IconGroupHeadingView {
                try #require(collection.supplementaryView(forElementKind: NSCollectionView.elementKindSectionHeader,
                                                          at: IndexPath(item: 0, section: section)) as? IconGroupHeadingView)
            }
            // Four folders, thirty-six files: the files do not fit in a row.
            #expect(rig.content.sections.map(\.title) == ["Folders", "Other"])
            #expect(collection.numberOfItems(inSection: 0) == min(4, limit))
            #expect(collection.numberOfItems(inSection: 1) == limit)
            #expect(try !heading(1).toggle.isHidden)
            #expect(try heading(1).toggle.title == "Show All (36)")
            #expect(rig.content.summary.itemCount == 40)
            let last = URL(fileURLWithPath: "/fixtures/many/item 000039.dat")
            #expect(rig.content.displayedIcon(for: last) == nil)
            // The first file past the row: behind Show All now, the first of the second row afterwards.
            let files = (0..<40).filter { $0 % 10 != 0 }
            let pastTheRow = URL(fileURLWithPath: String(format: "/fixtures/many/item %06d.dat", files[limit]))
            #expect(rig.content.displayedIcon(for: pastTheRow) == nil)

            // Show All, then Show Less.
            try heading(1).toggle.performClick(nil)
            rig.display()
            #expect(rig.content.expandedGroups == ["Other"])
            #expect(collection.numberOfItems(inSection: 1) == 36)
            #expect(try heading(1).toggle.title == "Show Less")
            #expect(rig.content.displayedIcon(for: pastTheRow) != nil)
            try heading(1).toggle.performClick(nil)
            rig.display()
            #expect(collection.numberOfItems(inSection: 1) == limit)

            // An icon behind Show All that is asked for is shown, with the whole of its group.
            rig.content.select([last])
            #expect(names(rig) == ["item 000039.dat"])
            #expect(collection.numberOfItems(inSection: 1) == 36)
            // Back to one row: what went behind Show All is no longer selected, and that is said.
            let reports = rig.spy.selectionChanges
            rig.content.toggleGroup("Other")
            #expect(names(rig).isEmpty)
            #expect(rig.spy.selectionChanges == reports + 1)
            // Select All leaves nothing behind Show All.
            collection.selectAll(nil)
            #expect(rig.content.selectedItems.count == 40)
            #expect(collection.numberOfItems(inSection: 1) == 36)
            // Larger icons: fewer fit in a row, and the groups show that many at once (the row kept its
            // old number until the window was next resized).
            collection.deselectAll(nil)
            rig.content.toggleGroup("Other")
            #expect(collection.numberOfItems(inSection: 1) == limit)
            world.settings.update {
                $0.iconViewIconSize = 160
                $0.ownSettings.insert("iconViewIconSize")
            }
            let fewer = rig.content.rowLimit
            #expect(fewer < limit && fewer >= 1, "\(fewer) in a row with larger icons, \(limit) before")
            #expect(collection.numberOfItems(inSection: 1) == fewer)
        }

        /// Finder's Use Groups in icon view: the icons stand group by group under Finder's headings, each
        /// group in the sort order. What is selected stays selected through a change of grouping, the
        /// view follows its folder, and without groups it is one run of icons again.
        @Test func groupedIconsStandUnderFindersHeadings() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let collection = rig.content.collection
            /// The groups as the collection view has them: each heading with the names under it.
            func groups() -> [String] {
                (0..<collection.numberOfSections).map { section in
                    let names = (0..<collection.numberOfItems(inSection: section)).compactMap { item in
                        (collection.item(at: IndexPath(item: item, section: section)) as? IconItem)?.nameField.stringValue
                    }
                    let title = rig.content.sections.indices.contains(section) ? rig.content.sections[section].title : ""
                    return title + ": " + names.joined(separator: ", ")
                }
            }
            rig.content.select([url("notes.txt"), url("Beta")])
            #expect(names(rig) == ["Beta", "notes.txt"])

            rig.content.group = .size
            rig.display()
            #expect(groups() == ["From 1 MB to 100 MB: zebra.pdf", "Under 10 KB: notes.txt", "---: Alpha, Beta, Empty"])
            // The same items are selected, now in the order the groups show them.
            #expect(names(rig) == ["notes.txt", "Beta"])
            #expect(rig.content.summary == ContentSummary(state: .loaded, itemCount: 5, selectedCount: 2))
            // Each group has its heading above its icons.
            let heading = try #require(collection.supplementaryView(forElementKind: NSCollectionView.elementKindSectionHeader,
                                                                     at: IndexPath(item: 0, section: 1)) as? IconGroupHeadingView)
            #expect(heading.label.stringValue == "Under 10 KB")
            let firstOfGroup = try #require(collection.item(at: IndexPath(item: 0, section: 1))?.view.frame)
            #expect(heading.frame.maxY <= firstOfGroup.minY)
            #expect(heading.frame.height == IconViewController.headingHeight)
            // Quick Look's zoom finds an icon in its group.
            #expect(rig.content.displayedIcon(for: url("Empty")) != nil)

            // The folder changes: the new file is in its group.
            let root = try #require(rig.world.sources.latest(for: Fixtures.place("/fixtures/root")))
            root.send(.added([.fixture("/fixtures/root/film.mov", size: 40_000_000, file: 80)]))
            #expect(await HiddenWindows.waitUntil { rig.content.summary.itemCount == 6 })
            rig.display()
            #expect(groups().first == "From 1 MB to 100 MB: film.mov, zebra.pdf")
            #expect(names(rig) == ["notes.txt", "Beta"])

            rig.content.group = .tags
            rig.display()
            #expect(groups() == ["Red: zebra.pdf", "No Tags: Alpha, Beta, Empty, film.mov, notes.txt"])
            rig.content.group = .none
            rig.display()
            #expect(collection.numberOfSections == 1)
            #expect(groups() == [": Alpha, Beta, Empty, film.mov, notes.txt, zebra.pdf"])
            #expect(names(rig) == ["Beta", "notes.txt"])
        }

        /// Finder keeps icon view options per folder where one was given its own (here icons of 64 points and
        /// names of 12, against general sizes of 104 and 17). Explorer draws such a folder with its own, and
        /// the next folder with the general ones.
        @Test func aFolderWithIconOptionsOfItsOwnIsDrawnWithThem() async throws {
            defer { HiddenWindows.closeAll() }
            var settings = BrowserSettings()
            settings.iconViewIconSize = 104
            settings.iconGridSpacing = 54
            settings.iconTextSize = 17
            let world = TestWorld(settings: settings)
            let own: IconViewOptions = {
                var options = IconViewOptions()
                options.iconSize = 48
                options.gridSpacing = 40
                options.textSize = 11
                return options
            }()
            world.services.folderViewSettings = { url in
                url.path == "/fixtures/root/Alpha" ? FolderViewSettings(iconView: own) : nil
            }
            let rig = try makeRig(world)
            await show(rig, "/fixtures/root")
            await rig.content.waitForFolderOptions()
            #expect(rig.content.iconSize == 104)
            #expect(rig.content.folderOptions == nil)
            #expect(rig.content.collection.frameForItem(at: 0).size == IconItem.cellSize(iconSize: 104, textSize: 17, gridSpacing: 54))

            await show(rig, "/fixtures/root/Alpha")
            await rig.content.waitForFolderOptions()
            #expect(rig.content.folderOptions == own)
            #expect(rig.content.iconSize == 48)
            let cell = IconItem.cellSize(iconSize: 48, textSize: 11, gridSpacing: 40)
            #expect(rig.content.collection.frameForItem(at: 0).size == cell)
            rig.display()
            let first = try #require(item(rig, 0))
            first.view.layoutSubtreeIfNeeded()
            #expect(first.iconView.frame.size == NSSize(width: 48, height: 48))
            #expect(first.nameField.font?.pointSize == 11)
            // A size chosen here stays while the folder's own does not change...
            rig.content.increaseIconSize(nil)
            let chosen = rig.content.iconSize
            #expect(chosen > 48)
            await show(rig, "/fixtures/root/Alpha")
            await rig.content.waitForFolderOptions()
            #expect(rig.content.iconSize == chosen)

            // ...and the next folder, which has none of its own, gets Finder's general sizes again.
            await show(rig, "/fixtures/root/Beta")
            await rig.content.waitForFolderOptions()
            #expect(rig.content.folderOptions == nil)
            #expect(rig.content.iconSize == 104)
            #expect(rig.content.collection.frameForItem(at: 0).size == IconItem.cellSize(iconSize: 104, textSize: 17, gridSpacing: 54))
            // A place that is not a folder has none either.
            rig.content.show(.computer, selecting: [])
            await rig.content.waitForFolderOptions()
            #expect(rig.content.folderOptions == nil)
        }

        @Test func theGridIsFindersAtLargeIconsAndNames() async throws {
            defer { HiddenWindows.closeAll() }
            // Measured in a Finder window: icon size 104, grid spacing 54 and 17-point names give cells of
            // 150 by 168, side by side from 10 points inside the left edge, the icon 6 points under the
            // cell's top and the name 9 under the icon.
            var settings = BrowserSettings()
            settings.iconViewIconSize = 104
            settings.iconGridSpacing = 54
            settings.iconTextSize = 17
            #expect(IconItem.cellSize(iconSize: 104, textSize: 17, gridSpacing: 54) == NSSize(width: 150, height: 168))
            let rig = try makeRig(TestWorld(settings: settings))
            await show(rig, "/fixtures/root")
            #expect(rig.content.iconSize == 104)
            let frames = (0..<5).map { rig.content.collection.frameForItem(at: $0) }
            #expect(frames[0] == NSRect(x: 10, y: 10, width: 150, height: 168))
            // The rig is 700 wide: four cells fit, they touch, and the fifth starts the next row.
            #expect(frames[1].minX == 160 && frames[2].minX == 310 && frames[3].minX == 460)
            #expect(frames[3].minY == 10)
            #expect(frames[4] == NSRect(x: 10, y: 178, width: 150, height: 168))
            let first = try #require(item(rig, 0))
            #expect(first.iconView.frame == NSRect(x: 23, y: 6, width: 104, height: 104))
            #expect(first.nameField.frame.minY == 119)
            #expect(first.nameField.frame.width <= 145)
            // AppKit copies cells bit for bit: a copy of the name's cell must be safe to make and let go.
            for _ in 0..<50 {
                autoreleasepool {
                    let copy = first.nameField.cell?.copy() as? IconLabelCell
                    #expect(copy?.stringValue == first.nameField.stringValue)
                    _ = copy?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 145, height: 60))
                }
            }
            #expect(first.nameField.font?.pointSize == 17)
            // Finder's icon size changing is followed; so are its grid spacing and text size.
            rig.world.settings.update { $0.iconViewIconSize = 64 }
            #expect(rig.content.iconSize == 64)
            rig.display()
            #expect(rig.content.collection.frameForItem(at: 0).width == 110)
            // A size chosen here stays when something else changes in Finder's settings.
            rig.content.increaseIconSize(nil)
            rig.world.settings.update { $0.iconGridSpacing = 60 }
            #expect(rig.content.iconSize == 96)
            rig.display()
            #expect(rig.content.collection.frameForItem(at: 0).width == 148)
        }

        @Test func aLongNameIsBrokenOntoTwoLinesAndTheSecondIsCutInTheMiddle() {
            let font = NSFont.systemFont(ofSize: 17)
            func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
            // A name that fits stays one line.
            #expect(IconLabelCell.lines(of: "Fonts", font: font, width: 140) == ["Fonts"])
            // Words go to the second line whole.
            let words = IconLabelCell.lines(of: "Address Book Plug-Ins", font: font, width: 140)
            #expect(words.count == 2)
            #expect(words[0] == "Address Book")
            #expect(words[1] == "Plug-Ins")
            // A name without a place to break is broken where the line is full; nothing is lost.
            let long = "_AppIntents_AppKit.framework"
            let broken = IconLabelCell.lines(of: long, font: font, width: 140)
            #expect(broken.count == 2)
            #expect(broken.joined() == long)
            #expect(width(broken[0]) <= 140 && width(broken[1]) <= 140)
            // A name longer than two lines keeps the start and the end of what is left, each end getting
            // half the room by width.
            let longer = "_AuthenticationServices_SwiftUI.framework"
            let cut = IconLabelCell.lines(of: longer, font: font, width: 140)
            #expect(cut.count == 2)
            #expect(longer.hasPrefix(cut[0]))
            #expect(cut[1].contains("…"))
            #expect(cut[1].hasSuffix("work"))
            #expect(width(cut[1]) <= 140)
            let parts = cut[1].components(separatedBy: "…")
            #expect(parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty)
            #expect(abs(width(parts[0]) - width(parts[1])) < 20)
            // The cut itself: untouched when it fits, never wider than asked.
            #expect(IconLabelCell.cutInTheMiddle("short", font: font, width: 140) == "short")
            #expect(width(IconLabelCell.cutInTheMiddle(String(repeating: "wide name ", count: 20), font: font, width: 90)) <= 90)
            #expect(IconLabelCell.cutInTheMiddle("abcdef", font: font, width: 1) == "…")
        }

        @Test(arguments: [
            ("_AppIntents_AppKit.framework", "_AppIntents_App", "Kit.framework"),
            ("_AppIntents_HealthKit.framework", "_AppIntents_Heal", "thKit.framework"),
            ("_AppIntents_SwiftUI.framework", "_AppIntents_Swift", "UI.framework"),
            ("_ARKit_SwiftUI.framework", "_ARKit_SwiftUI.fra", "mework"),
            ("_AuthenticationServices_SwiftUI.framework", "_AuthenticationSe", "rvices_S…mework"),
            ("_AVKit_SwiftUI.framework", "_AVKit_SwiftUI.fra", "mework"),
            ("_CompositorServices_SwiftUI.framework", "_CompositorServi", "ces_Swi…mework"),
            ("_Contacts_AppIntents.framework", "_Contacts_AppInt", "ents.framework"),
        ])
        func namesBreakWhereFindersDo(name: String, first: String, second: String) {
            // What a Finder window showed under the first eight icons of /System/Library/Frameworks at icon
            // size 104 and 17-point names (2026-11-25). A cell of 150 points leaves the name 141.
            let lines = IconLabelCell.lines(of: name, font: .systemFont(ofSize: 17), width: 141)
            #expect(lines == [first, second])
        }

        @Test func aSelectionMadeByTheUserIsReportedAndADoubleClickOpens() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let collection = rig.content.collection
            // A click handed to a collection view in a window that is on no screen does not select (seen on
            // macOS 27.0: the click reaches the right item and is tracked to its end, and nothing is
            // selected), so what the collection view does on a user's click is done here by hand: it changes
            // its selection and tells its delegate. Clicking itself is checked by hand.
            collection.selectionIndexPaths = [IndexPath(item: 0, section: 0)]
            rig.content.collectionView(collection, didSelectItemsAt: [IndexPath(item: 0, section: 0)])
            #expect(names(rig) == ["Alpha"])
            collection.selectionIndexPaths = [IndexPath(item: 0, section: 0), IndexPath(item: 3, section: 0)]
            rig.content.collectionView(collection, didSelectItemsAt: [IndexPath(item: 3, section: 0)])
            #expect(names(rig) == ["Alpha", "notes.txt"])
            #expect(rig.spy.selectionChanges == 2)
            #expect(rig.content.summary.selectedCount == 2)
            // A double-click on an item outside the selection opens just that item.
            rig.content.focus()
            HiddenWindows.click(collection, at: center(rig, 1), clickCount: 2)
            #expect(rig.spy.opens.last?.items.map(\.name) == ["Beta"])
            // On an item of the selection it opens the whole selection.
            HiddenWindows.click(collection, at: center(rig, 3), clickCount: 2, modifiers: [.command])
            #expect(rig.spy.opens.last?.items.map(\.name) == ["Alpha", "notes.txt"])
            #expect(rig.spy.opens.last?.modifiers == [.command])
        }

        @Test func keysSelectByNameStartAPathAndToggleQuickLook() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            rig.content.focus()
            rig.space()
            #expect(rig.spy.quickLookToggles == 1)
            rig.type("no")
            #expect(names(rig) == ["notes.txt"])
            rig.type("/")
            #expect(rig.spy.pathEntries == ["/"])
            rig.tab()
            #expect(names(rig) == ["zebra.pdf"])
            rig.tab()
            #expect(names(rig) == ["Alpha"])
            rig.shiftTab()
            #expect(names(rig) == ["zebra.pdf"])
            // Return opens the selected item, as a double-click does.
            rig.returnKey()
            #expect(rig.spy.opens.map { $0.items.map(\.name) } == [["zebra.pdf"]])
            #expect(!(rig.window.firstResponder is NSTextView))
            // F2 starts renaming it, and Escape gives that up.
            rig.f2()
            #expect(rig.spy.opens.count == 1)
            #expect(rig.window.firstResponder is NSTextView)
            HiddenWindows.key("\u{1b}", keyCode: 53, in: rig.window)
            #expect(!(rig.window.firstResponder is NSTextView))
            #expect(rig.sink.leftovers.isEmpty)
        }

        @Test func theListIsFollowedAndTheSelectionStaysOnItsItems() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root", selecting: [url("Beta")])
            #expect(names(rig) == ["Beta"])
            let source = try #require(rig.world.sources.latest(for: Fixtures.place("/fixtures/root")))
            source.send(.added([.fixture("/fixtures/root/Aardvark.txt", file: 50)]))
            #expect(await HiddenWindows.waitUntil { rig.content.summary.itemCount == 6 })
            rig.display()
            #expect(item(rig, 0)?.nameField.stringValue == "Aardvark.txt")
            #expect(names(rig) == ["Beta"])
            let changesBefore = rig.spy.selectionChanges
            source.send(.removed([Fixtures.folder("/fixtures/root/Beta")]))
            #expect(await HiddenWindows.waitUntil { rig.content.summary.itemCount == 5 })
            #expect(names(rig).isEmpty)
            #expect(rig.spy.selectionChanges == changesBefore + 1)
            // A burst larger than the view applies item by item: everything is reloaded, the selection kept.
            rig.content.select([url("notes.txt")])
            source.send(.added(Fixtures.many(100, in: "/fixtures/root")))
            #expect(await HiddenWindows.waitUntil { rig.content.summary.itemCount == 105 })
            #expect(names(rig) == ["notes.txt"])
        }

        @Test func theIconSizeStepsUpAndDownWithinFindersRange() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let layout = try #require(rig.content.collection.collectionViewLayout as? NSCollectionViewFlowLayout)
            let before = layout.itemSize
            rig.content.increaseIconSize(nil)
            #expect(rig.content.iconSize == 96)
            #expect(layout.itemSize.width > before.width && layout.itemSize.height > before.height)
            rig.display()
            #expect(item(rig, 0)?.iconView.frame.size == NSSize(width: 96, height: 96))
            for _ in 0..<12 { rig.content.decreaseIconSize(nil) }
            #expect(rig.content.iconSize == 16)
            for _ in 0..<12 { rig.content.increaseIconSize(nil) }
            #expect(rig.content.iconSize == 512)
        }

        @Test func aRightClickSelectsTheItemAndTheBackgroundHasItsOwnMenu() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let collection = rig.content.collection
            rig.content.select([url("Alpha")])
            #expect(ViewEvents.rightClickMenu(in: collection, at: center(rig, 4)) === rig.spy.menu)
            // The menu is Explorer's own: AppKit appends none of the system's Services to it.
            #expect(rig.spy.menu.allowsContextMenuPlugIns == false)
            #expect(rig.spy.menuRequests.last?.map(\.name) == ["zebra.pdf"])
            #expect(names(rig) == ["zebra.pdf"])
            // On empty space: the background's menu, and the selection stays.
            _ = ViewEvents.rightClickMenu(in: collection, at: NSPoint(x: 10, y: collection.bounds.maxY - 4))
            #expect(rig.spy.menuRequests.last?.isEmpty == true)
            #expect(names(rig) == ["zebra.pdf"])
        }

        @Test func theRestOfTheContract() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            await show(rig, "/fixtures/root")
            let beta = Fixtures.folder("/fixtures/root/Beta")
            let frame = try #require(rig.content.screenFrame(for: beta))
            #expect(frame.size == NSSize(width: 64, height: 64))
            #expect(rig.window.frame.contains(frame))
            #expect(rig.content.displayedIcon(for: beta) === rig.world.icons.blank)
            #expect(rig.content.screenFrame(for: url("nothing here")) == nil)
            let written = rig.content.collectionView(rig.content.collection, pasteboardWriterForItemAt: IndexPath(item: 1, section: 0))
            #expect((written as? NSURL)?.path == "/fixtures/root/Beta")
            // The place shown does not change from inside this view.
            #expect(rig.spy.moves.isEmpty)
            #expect(rig.content.location == Fixtures.place("/fixtures/root"))
            rig.content.close()
            #expect(rig.world.sources.latest(for: Fixtures.place("/fixtures/root"))?.isRunning == false)
        }

        @Test func aPlaceThatCannotBeListedSaysSo() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let locked = Fixtures.folder("/fixtures/locked")
            world.sources.failures[.folder(locked)] = .noPermission(locked)
            let rig = try makeRig(world)
            await show(rig, "/fixtures/locked")
            #expect(rig.content.summary.state == .failed(.noPermission(locked)))
            #expect(rig.content.summary.itemCount == 0)
        }

        @Test(.enabled(if: HiddenWindows.picturesPossible)) func pictureOfIconView() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig(placement: .belowDesktop)
            await show(rig, "/fixtures/root", selecting: [url("Beta")])
            await HiddenWindows.settle(0.5)
            try HiddenWindows.checkNothingVisible()
            try HiddenWindows.saveSnapshot(rig.window, named: "icon-view")
        }
    }
}
