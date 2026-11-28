import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

/// The name cell: what Finder shows for a file in a row.
extension UITests {
    @Suite struct FileNameCellTests {
        private func makeCell() -> FileNameCellView {
            FileNameCellView(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        }

        private func show(_ item: FileItem, in cell: FileNameCellView, world: TestWorld, textSize: CGFloat = 13,
                          arrow: Bool = false, icons: (any IconProviding)? = nil) {
            cell.show(item, metrics: FileRowMetrics(textSize: textSize), showsFolderArrow: arrow,
                      icons: icons ?? world.icons, tagColors: world.tagColors)
            cell.layoutSubtreeIfNeeded()
        }

        // MARK: Icons

        @Test func theTypeIconShowsAtOnceAndTheFilesOwnIconIsSwappedInWhenItArrives() async {
            let world = TestWorld()
            let icons = GatedIcons()
            let cell = makeCell()
            let item = FileItem.fixture("/fixtures/a/Report.pdf")
            show(item, in: cell, world: world, icons: icons)
            #expect(cell.iconView.image === icons.typeImage)
            #expect(cell.nameField.stringValue == "Report.pdf")
            #expect(await HiddenWindows.waitUntil { icons.requests == [item.url] })
            #expect(cell.iconView.image === icons.typeImage)
            let own = NSImage(size: NSSize(width: 16, height: 16))
            icons.deliver(own, for: item.url)
            #expect(await HiddenWindows.waitUntil { cell.iconView.image === own })
            #expect(!cell.isLoadingIcon)
        }

        /// Finder's "Show icon preview": a file's row shows a small picture of its contents.
        @Test func withIconPreviewsARowShowsAPictureOfTheFilesContentsWhenItHasOne() async {
            let world = TestWorld()
            let cell = makeCell()
            func show(_ item: FileItem, previews: Bool) {
                cell.show(item, metrics: FileRowMetrics(textSize: 13), showsFolderArrow: false, showsThumbnail: previews,
                          icons: world.icons, tagColors: world.tagColors)
            }
            let photo = FileItem.fixture("/fixtures/a/photo.jpg")
            let picture = NSImage(size: NSSize(width: 16, height: 16))
            world.icons.thumbnails[photo.url] = picture
            show(photo, previews: true)
            #expect(cell.iconView.image === world.icons.blank)                 // the type's icon at once
            #expect(await HiddenWindows.waitUntil { cell.iconView.image === picture })
            #expect(!cell.isLoadingIcon)

            // A file that has no such picture keeps its icon.
            let plain = FileItem.fixture("/fixtures/a/data.bin")
            show(plain, previews: true)
            #expect(await HiddenWindows.waitUntil { world.icons.thumbnailRequests.contains(plain.url) && !cell.isLoadingIcon })
            #expect(cell.iconView.image === world.icons.blank)

            // A folder is not asked about; nor is anything while the setting is off.
            let folder = FileItem.fixture("/fixtures/a/Folder", isDirectory: true)
            show(folder, previews: true)
            #expect(await HiddenWindows.waitUntil { !cell.isLoadingIcon })
            let other = FileItem.fixture("/fixtures/a/other.jpg")
            world.icons.thumbnails[other.url] = picture
            show(other, previews: false)
            #expect(await HiddenWindows.waitUntil { !cell.isLoadingIcon })
            #expect(world.icons.thumbnailRequests == [photo.url, plain.url])
            #expect(cell.iconView.image === world.icons.blank)
        }

        @Test func aFileWithNoIconOfItsOwnKeepsTheTypeIcon() async {
            let world = TestWorld()
            let icons = GatedIcons()
            let cell = makeCell()
            let item = FileItem.fixture("/fixtures/a/plain.txt")
            show(item, in: cell, world: world, icons: icons)
            #expect(await HiddenWindows.waitUntil { icons.pendingCount == 1 })
            icons.deliver(nil, for: item.url)
            #expect(await HiddenWindows.waitUntil { !cell.isLoadingIcon })
            #expect(cell.iconView.image === icons.typeImage)
        }

        @Test func anIconThatArrivesLateIsNotPutIntoACellThatShowsAnotherFileByThen() async {
            let world = TestWorld()
            let icons = GatedIcons()
            let cell = makeCell()
            let first = FileItem.fixture("/fixtures/a/first.png")
            let second = FileItem.fixture("/fixtures/a/second.png")
            show(first, in: cell, world: world, icons: icons)
            #expect(await HiddenWindows.waitUntil { icons.pendingCount == 1 })
            // The cell is reused for another file while the first icon is still on its way.
            show(second, in: cell, world: world, icons: icons)
            #expect(await HiddenWindows.waitUntil { icons.pendingCount == 2 })
            let firstIcon = NSImage(size: NSSize(width: 16, height: 16))
            icons.deliver(firstIcon, for: first.url)
            await HiddenWindows.settle(0.1)
            #expect(cell.iconView.image === icons.typeImage)
            #expect(cell.item?.url == second.url)
            let secondIcon = NSImage(size: NSSize(width: 16, height: 16))
            icons.deliver(secondIcon, for: second.url)
            #expect(await HiddenWindows.waitUntil { cell.iconView.image === secondIcon })
        }

        @Test func aCellTakenOutOfItsTableStopsWaitingForItsIcon() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let icons = GatedIcons()
            let window = ExplorerWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 100),
                                        styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let cell = makeCell()
            window.contentView?.addSubview(cell)
            try HiddenWindows.show(window, .offDisplay)
            let item = FileItem.fixture("/fixtures/a/photo.jpg")
            show(item, in: cell, world: world, icons: icons)
            #expect(await HiddenWindows.waitUntil { icons.pendingCount == 1 })
            #expect(cell.isLoadingIcon)
            cell.removeFromSuperview()
            #expect(!cell.isLoadingIcon)
            icons.deliver(NSImage(size: NSSize(width: 16, height: 16)), for: item.url)
            await HiddenWindows.settle(0.1)
            #expect(cell.iconView.image === icons.typeImage)
        }

        // MARK: Marks

        @Test func tagDotsShowTheTagsColoursAndNeverMoreThanThree() {
            let world = TestWorld()
            let cell = makeCell()
            show(.fixture("/fixtures/a/one.txt", tags: ["Red"]), in: cell, world: world)
            #expect(!cell.tagDots.isHidden)
            #expect(cell.tagDots.colors == [.systemRed])

            show(.fixture("/fixtures/a/two.txt", tags: ["Blue", "Green"]), in: cell, world: world)
            #expect(cell.tagDots.colors == [.systemBlue, .systemGreen])

            // Five tags: the first three that have a colour. A tag without one draws no dot.
            show(.fixture("/fixtures/a/many.txt", tags: ["Plain", "Orange", "Purple", "Yellow", "Gray"]), in: cell, world: world)
            #expect(cell.tagDots.colors == [.systemOrange, .systemPurple, .systemYellow])
            #expect(cell.tagDots.colors.count == TagDotsView.limit)

            show(.fixture("/fixtures/a/none.txt"), in: cell, world: world)
            #expect(cell.tagDots.isHidden)
            #expect(cell.tagDots.colors.isEmpty)
            show(.fixture("/fixtures/a/uncoloured.txt", tags: ["Plain"]), in: cell, world: world)
            #expect(cell.tagDots.isHidden)
        }

        @Test func theFolderArrowShowsOnlyForFoldersAndOnlyWhereItIsAskedFor() {
            let world = TestWorld()
            let cell = makeCell()
            show(.fixture("/fixtures/a/Folder", isDirectory: true), in: cell, world: world, arrow: true)
            #expect(!cell.folderArrow.isHidden)
            #expect(cell.folderArrow.image != nil)
            show(.fixture("/fixtures/a/file.txt"), in: cell, world: world, arrow: true)
            #expect(cell.folderArrow.isHidden)
            show(.fixture("/fixtures/a/Folder", isDirectory: true), in: cell, world: world, arrow: false)
            #expect(cell.folderArrow.isHidden)
            // A package is a file to the user: no arrow.
            var package = FileItem.fixture("/fixtures/a/Tool.app", isDirectory: true)
            package.isPackage = true
            show(package, in: cell, world: world, arrow: true)
            #expect(cell.folderArrow.isHidden)
            // A link to a folder is browsed into as Finder's column view does: it has the arrow.
            var link = FileItem.fixture("/fixtures/a/Link")
            link.isSymbolicLink = true
            link.linksToFolder = true
            show(link, in: cell, world: world, arrow: true)
            #expect(!cell.folderArrow.isHidden)
        }

        /// In Recents Finder's rows carry no cloud mark (seen side by side, 2026-11-25): a row that is told
        /// so shows none and asks for no room for one, whatever the item's state.
        @Test func aRowToldSoShowsNoCloudMark() {
            let world = TestWorld()
            let cell = makeCell()
            var item = FileItem.fixture("/fixtures/a/cloud.txt")
            item.cloud = CloudState(download: .notDownloaded)
            let metrics = FileRowMetrics(textSize: 13)
            cell.show(item, metrics: metrics, showsFolderArrow: false, showsCloudMark: false, icons: world.icons, tagColors: world.tagColors)
            #expect(cell.cloudMark == nil)
            #expect(cell.cloudView.isHidden)
            let with = FileNameCellView.fittingWidth(for: item, metrics: metrics, showsFolderArrow: false, tagColors: world.tagColors)
            let without = FileNameCellView.fittingWidth(for: item, metrics: metrics, showsFolderArrow: false, showsCloudMark: false, tagColors: world.tagColors)
            #expect(with - without == metrics.markGap + metrics.cloudSize)
            // Told otherwise (the default), the same cell shows it again.
            cell.show(item, metrics: metrics, showsFolderArrow: false, icons: world.icons, tagColors: world.tagColors)
            #expect(cell.cloudMark == .notDownloaded)
            #expect(!cell.cloudView.isHidden)
        }

        @Test func cloudMarksFollowTheItemsCloudState() {
            let world = TestWorld()
            let cell = makeCell()
            func mark(_ state: CloudState?) -> CloudMark? {
                var item = FileItem.fixture("/fixtures/a/cloud.txt")
                item.cloud = state
                show(item, in: cell, world: world)
                // What the cell shows must be what it says it shows.
                #expect(cell.cloudView.isHidden == (cell.cloudMark == nil))
                if cell.cloudMark != nil { #expect(cell.cloudView.image != nil) }
                return cell.cloudMark
            }
            #expect(mark(nil) == nil)
            #expect(mark(CloudState(download: .current)) == nil)
            #expect(mark(CloudState(download: .notDownloaded)) == .notDownloaded)
            #expect(mark(CloudState(download: .notDownloaded, isDownloading: true)) == .downloading)
            #expect(mark(CloudState(download: .current, isUploading: true, isUploaded: false)) == .uploading)
            #expect(mark(CloudState(download: .current, hasUnresolvedConflicts: true)) == .conflict)
            // A conflict outranks everything else that is going on.
            #expect(mark(CloudState(download: .notDownloaded, isDownloading: true, hasUnresolvedConflicts: true)) == .conflict)
            #expect(mark(CloudState(download: .downloaded)) == nil)
            // Every mark has a symbol the system knows.
            for each in [CloudMark.notDownloaded, .downloading, .uploading, .conflict] {
                #expect(NSImage(systemSymbolName: each.symbolName, accessibilityDescription: nil) != nil)
            }
            // Nothing drives the progress indicator yet.
            #expect(cell.progressIndicator.isHidden)
        }

        @Test func hiddenFilesAreDrawnDimmed() {
            let world = TestWorld()
            let cell = makeCell()
            show(.fixture("/fixtures/a/.hidden", isHidden: true), in: cell, world: world)
            #expect(cell.isDimmed)
            #expect(cell.iconView.alphaValue == 0.5)
            #expect(cell.nameField.textColor == .secondaryLabelColor)
            show(.fixture("/fixtures/a/shown.txt"), in: cell, world: world)
            #expect(!cell.isDimmed)
            #expect(cell.iconView.alphaValue == 1)
            #expect(cell.nameField.textColor == .labelColor)
        }

        // MARK: Sizes and layout

        @Test func rowHeightAndIconSizeFollowTheTextSize() {
            #expect(FileRowMetrics(textSize: 13).rowHeight == 24)
            #expect(FileRowMetrics(textSize: 13).iconSize == 16)
            // Finder's own rows at a text size of 17 points, measured in a Finder window: a column row is 28
            // points, a list row 26, the icon 22 in both, at the cell's left edge with the name 4 points
            // after it.
            #expect(FileRowMetrics(textSize: 17).rowHeight == 28)
            #expect(FileRowMetrics(textSize: 17, kind: .list).rowHeight == 26)
            #expect(FileRowMetrics(textSize: 17).iconSize == 22)
            #expect(FileRowMetrics(textSize: 17, kind: .list).iconSize == 22)
            #expect(FileRowMetrics(textSize: 17).leadingPadding == 0)
            #expect(FileRowMetrics(textSize: 17, kind: .list).leadingPadding == 1)
            #expect(FileRowMetrics(textSize: 17).iconGap == 3)
            // Finder's arrow is 3.5 by 6 points: a bold chevron of 6.5 points (7 drew 4 by 6.5).
            #expect(FileRowMetrics(textSize: 17).arrowPointSize == 6.5)
            #expect(FileRowMetrics(textSize: 17).arrowWidth == 7)
            // A damaged setting never gives a row that cannot be used.
            #expect(FileRowMetrics(textSize: 0).rowHeight == 20)
            #expect(FileRowMetrics(textSize: 0).iconSize == 12)
            #expect(FileRowMetrics(textSize: .nan).textSize == 13)
            #expect(FileRowMetrics(textSize: 500).textSize == 64)
        }

        @Test func aLongNameIsCutWhereFinderCutsIt() {
            // The 23 names Finder cut in a column of /System/Library/Frameworks, 245 points wide at 17-point
            // text (read from its window, 2026-11-26), where Explorer's name field has 176.5 points of text.
            let cut: [(String, String)] = [
                ("_AppIntents_AppKit.framework", "_AppInten…framework"), ("_AppIntents_HealthKit.framework", "_AppInten…framework"),
                ("_AppIntents_SwiftUI.framework", "_AppInten…framework"), ("_ARKit_SwiftUI.framework", "_ARKit_S…I.framework"),
                ("_AuthenticationServices_SwiftUI.framework", "_Authenti…I.framework"), ("_AVKit_SwiftUI.framework", "_AVKit_S…I.framework"),
                ("_CompositorServices_SwiftUI.framework", "_Composi….framework"), ("_Contacts_AppIntents.framework", "_Contacts….framework"),
                ("_CoreData_CloudKit.framework", "_CoreData…framework"), ("_CoreSpotlight_FoundationModels.framework", "_CoreSpot…framework"),
                ("_DeviceActivity_SwiftUI.framework", "_DeviceAc…framework"), ("_FinanceKit_AppIntents.framework", "_FinanceK…framework"),
                ("_FoundationModels_AppKit.framework", "_Foundati….framework"), ("_FoundationModels_SwiftUI.framework", "_Foundati….framework"),
                ("_GeoToolbox_AppIntents.framework", "_GeoToolb…framework"), ("_GroupActivities_AppKit.framework", "_GroupAct…framework"),
                ("_Intents_TipKit.framework", "_Intents_T…framework"), ("_LinkPresentation_AppIntents.framework", "_LinkPres….framework"),
                ("_LocalAuthentication_SwiftUI.framework", "_LocalAut….framework"), ("_LocationEssentials.framework", "_Location….framework"),
                ("_ManagedAppDistribution_SwiftUI.framework", "_Managed…framework"), ("_MapKit_SwiftUI.framework", "_MapKit_…I.framework"),
                ("_MediaIntents_AppIntents.framework", "_MediaInt….framework"),
            ]
            let font = NSFont.systemFont(ofSize: 17)
            for (name, finder) in cut {
                #expect(FinderTruncation.middle(name, font: font, room: 176.5) == finder, "\(name)")
            }
            // A name that fits is shown whole.
            #expect(FinderTruncation.middle("DuetActivityScheduler", font: font, room: 176.5) == "DuetActivityScheduler")
        }

        @Test func theNameIsCutInTheMiddleAndTheMarksSitAtTheRight() {
            let world = TestWorld()
            let cell = makeCell()
            var item = FileItem.fixture("/fixtures/a/A very long folder name that cannot possibly fit in a narrow row",
                                        isDirectory: true, tags: ["Red", "Blue"])
            item.cloud = CloudState(download: .notDownloaded)
            show(item, in: cell, world: world, textSize: 17, arrow: true)
            #expect(cell.nameField.lineBreakMode == .byTruncatingMiddle)
            #expect(cell.nameField.font?.pointSize == 17)
            #expect(!cell.nameField.isEditable)
            // Left to right: icon, name, tag dots, cloud mark, arrow. Nothing overlaps, nothing sticks out.
            #expect(cell.iconView.frame.size == NSSize(width: 22, height: 22))
            #expect(cell.iconView.frame.minX == 0)
            #expect(cell.nameField.frame.minX == 25)
            // Finder's small bold arrow, its box ending half a point outside the cell (and its drawing half a
            // point left of the box's middle).
            #expect(cell.arrowPointSize == 6.5)
            #expect(cell.folderArrow.frame.maxX == cell.bounds.maxX + 0.5)
            #expect(cell.iconView.frame.maxX <= cell.nameField.frame.minX)
            #expect(cell.nameField.frame.maxX <= cell.tagDots.frame.minX)
            #expect(cell.tagDots.frame.maxX <= cell.cloudView.frame.minX)
            #expect(cell.cloudView.frame.maxX <= cell.folderArrow.frame.minX)
            #expect(cell.folderArrow.frame.maxX <= cell.bounds.maxX + 1)
            #expect(cell.nameField.frame.width > 60)
            // Everything is centred on the row.
            for view in [cell.iconView, cell.nameField, cell.cloudView, cell.folderArrow] as [NSView] {
                #expect(abs(view.frame.midY - cell.bounds.midY) <= 1)
            }
            // The width asked for to show the whole name is more than the cell has, and grows with the name.
            let metrics = FileRowMetrics(textSize: 17)
            let needed = FileNameCellView.fittingWidth(for: item, metrics: metrics, showsFolderArrow: true, tagColors: world.tagColors)
            #expect(needed > cell.bounds.width)
            let short = FileItem.fixture("/fixtures/a/ab", isDirectory: true)
            #expect(FileNameCellView.fittingWidth(for: short, metrics: metrics, showsFolderArrow: true, tagColors: world.tagColors) < 100)
        }

        /// In a column a file's name ends where a folder's does, before the arrow's place (Finder's rows
        /// have one text column); in the list, which has no arrows, the name runs to the cell's edge.
        @Test func inAColumnAFilesNameEndsWhereAFoldersDoes() {
            let world = TestWorld()
            let folder = makeCell()
            let file = makeCell()
            show(FileItem.fixture("/fixtures/a/A folder with a rather long name", isDirectory: true), in: folder, world: world, textSize: 17, arrow: true)
            show(FileItem.fixture("/fixtures/a/A file with a rather long name.pdf"), in: file, world: world, textSize: 17, arrow: true)
            #expect(file.folderArrow.isHidden && !folder.folderArrow.isHidden)
            #expect(file.nameField.frame.maxX == folder.nameField.frame.maxX)
            // (Half a point before the arrow's box: the room Finder's names have, see `FinderTruncation`.)
            #expect(file.nameField.frame.maxX == file.bounds.maxX + 1 - 7 - 0.5)
            let inList = makeCell()
            show(FileItem.fixture("/fixtures/a/A file with a rather long name.pdf"), in: inList, world: world, textSize: 17, arrow: false)
            #expect(inList.nameField.frame.maxX == inList.bounds.maxX + 1)
            // The width that fits a name counts the arrow's room for a file in a column too.
            let metrics = FileRowMetrics(textSize: 17)
            let item = FileItem.fixture("/fixtures/a/notes.txt")
            let inColumn = FileNameCellView.fittingWidth(for: item, metrics: metrics, showsFolderArrow: true, tagColors: world.tagColors)
            let plain = FileNameCellView.fittingWidth(for: item, metrics: metrics, showsFolderArrow: false, tagColors: world.tagColors)
            #expect(inColumn == plain + metrics.markGap + metrics.arrowWidth)
        }

        // MARK: In the real views

        @Test func columnPanesShowTheArrowAndTheListDoesNot() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            Fixtures.tree(in: world)
            let columns = try ViewRigs.columns(world)
            columns.content.show(Fixtures.place("/fixtures/root"), selecting: [])
            #expect(await HiddenWindows.waitUntil { columns.content.summary.state == .loaded })
            columns.display()
            let pane = try #require(columns.content.panes.first)
            let folderCell = try #require(pane.cell(atRow: 0))
            #expect(folderCell.item?.name == "Alpha")
            #expect(!folderCell.folderArrow.isHidden)
            let fileCell = try #require(pane.cell(atRow: 3))
            #expect(fileCell.item?.name == "notes.txt")
            #expect(fileCell.folderArrow.isHidden)
            columns.content.close()

            let list = try ViewRigs.list(world)
            list.content.show(Fixtures.place("/fixtures/root"), selecting: [])
            #expect(await HiddenWindows.waitUntil { list.content.summary.state == .loaded })
            list.display()
            let listCell = try #require(list.content.outline.view(atColumn: 0, row: 0, makeIfNecessary: true) as? FileNameCellView)
            #expect(listCell.item?.name == "Alpha")
            #expect(listCell.folderArrow.isHidden)
            list.content.close()
        }

        @Test(arguments: [13, 17]) func rowsAreAsHighAsTheTextSizeAsks(textSize: Int) async throws {
            defer { HiddenWindows.closeAll() }
            var settings = BrowserSettings()
            settings.columnTextSize = CGFloat(textSize)
            settings.listTextSize = CGFloat(textSize)
            let world = TestWorld(settings: settings)
            Fixtures.tree(in: world)
            let expected = CGFloat(textSize + 11)

            let columns = try ViewRigs.columns(world)
            columns.content.show(Fixtures.place("/fixtures/root"), selecting: [])
            #expect(await HiddenWindows.waitUntil { columns.content.summary.state == .loaded })
            columns.display()
            let table = try #require(columns.content.panes.first?.table)
            #expect(table.rect(ofRow: 0).height == expected)
            #expect(table.rect(ofRow: 1).minY - table.rect(ofRow: 0).minY == expected)
            let cell = try #require(columns.content.panes.first?.cell(atRow: 0))
            #expect(cell.nameField.font?.pointSize == CGFloat(textSize))
            #expect(cell.iconView.frame.width == (textSize == 17 ? 22 : 16))
            columns.content.close()

            let list = try ViewRigs.list(world)
            list.content.show(Fixtures.place("/fixtures/root"), selecting: [])
            #expect(await HiddenWindows.waitUntil { list.content.summary.state == .loaded })
            list.display()
            // Finder's list rows are 2 points closer together than its column rows (26 at 17-point text).
            #expect(list.content.outline.rect(ofRow: 0).height == expected - 2)
            #expect(list.content.outline.rect(ofRow: 2).minY - list.content.outline.rect(ofRow: 1).minY == expected - 2)
            list.content.close()
        }

        @Test func aNewTextSizeInTheSettingsChangesTheRowsThatAreShown() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            Fixtures.tree(in: world)
            let columns = try ViewRigs.columns(world)
            columns.content.show(Fixtures.place("/fixtures/root"), selecting: [Fixtures.folder("/fixtures/root/Beta")])
            #expect(await HiddenWindows.waitUntil { columns.content.summary.state == .loaded })
            columns.display()
            let pane = try #require(columns.content.panes.first)
            #expect(pane.table.rect(ofRow: 0).height == 24)
            #expect(pane.selectedItems.map(\.name) == ["Beta"])
            let moves = columns.spy.moves.count
            world.settings.update { $0.columnTextSize = 17 }
            columns.display()
            #expect(pane.table.rect(ofRow: 0).height == 28)
            #expect(pane.cell(atRow: 0)?.nameField.font?.pointSize == 17)
            // The same rows are selected, and nothing was reported as browsing.
            #expect(pane.selectedItems.map(\.name) == ["Beta"])
            #expect(columns.spy.moves.count == moves)
            columns.content.close()
        }
    }
}
