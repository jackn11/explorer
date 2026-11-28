import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

/// Gallery view, in a window nobody can see, on folders that exist only in the test.
extension UITests {
    @Suite struct GalleryViewTests {
        private typealias Rig = ViewRig<GalleryViewController>

        /// Counts what the large preview is asked to show.
        private final class RecordingSurface: PreviewSurface {
            let view = NSView()
            private(set) var itemsSet: [URL?] = []
            private(set) var closeCount = 0
            var item: URL? {
                didSet { itemsSet.append(item) }
            }
            private(set) var refreshCount = 0
            func refresh() { refreshCount += 1 }
            func close() { closeCount += 1 }
        }

        private func makeRig(_ world: TestWorld = TestWorld()) throws -> (Rig, () -> RecordingSurface?) {
            Fixtures.tree(in: world)
            var made: RecordingSurface?
            let gallery = GalleryViewController(services: world.services, makeSurface: {
                let surface = RecordingSurface()
                made = surface
                return surface
            })
            let rig = try ViewRigs.make(gallery, in: world, size: NSSize(width: 800, height: 520))
            return (rig, { made })
        }

        private func show(_ rig: Rig, _ path: String, selecting urls: [URL] = []) async {
            rig.content.show(Fixtures.place(path), selecting: urls)
            _ = await HiddenWindows.waitUntil { rig.content.summary.state != .loading }
            rig.display()
        }

        private func url(_ name: String) -> URL { URL(fileURLWithPath: "/fixtures/root/" + name) }

        /// The path a URL names, without a folder's trailing "/".
        private func path(_ url: URL?) -> String? { url?.standardizedFileURL.path }

        @Test func theFirstItemIsShownLargeOverAStripOfThumbnails() async throws {
            defer { HiddenWindows.closeAll() }
            let (rig, surface) = try makeRig()
            await show(rig, "/fixtures/root")
            // As in Finder, the first item is selected when nothing else was asked for, and shown large.
            #expect(await HiddenWindows.waitUntil { rig.content.selectedItems.map(\.name) == ["Alpha"] })
            #expect(path(rig.content.shownItem) == url("Alpha").path)
            #expect(path(surface()?.item) == url("Alpha").path)
            // The strip: one row, left to right, thumbnails without names, along the bottom.
            let strip = rig.content.strip
            #expect(strip.style == .strip)
            let frames = (0..<5).map { strip.collection.frameForItem(at: $0) }
            #expect(frames.allSatisfy { $0.minY == frames[0].minY })
            #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.minX < $1.minX })
            let first = try #require(strip.collection.item(at: IndexPath(item: 0, section: 0)) as? IconItem)
            #expect(!first.showsName && first.nameField.isHidden)
            #expect(first.iconView.frame.size == NSSize(width: IconViewController.stripThumbnail, height: IconViewController.stripThumbnail))
            // (Taller by the scroll bar's room while scroll bars are always shown, as Finder's is.)
            #expect(strip.view.frame.height == GalleryViewController.stripHeight(for: NSScroller.preferredScrollerStyle))
            #expect(rig.content.stage.frame.minY >= strip.view.frame.maxY)
            #expect(rig.content.summary == ContentSummary(state: .loaded, itemCount: 5, selectedCount: 1))
        }

        /// A selection made by code (a file revealed) is told to the window, so that its preview pane shows
        /// the item the stage shows: it went on showing the first item (seen in a picture, 2026-11-27).
        @Test func aSelectionMadeByCodeIsToldToTheWindow() async throws {
            defer { HiddenWindows.closeAll() }
            let (rig, _) = try makeRig()
            await show(rig, "/fixtures/root")
            #expect(await HiddenWindows.waitUntil { rig.content.selectedItems.map(\.name) == ["Alpha"] })
            let before = rig.spy.selectionChanges
            rig.content.select([url("Beta")])
            #expect(rig.content.selectedItems.map(\.name) == ["Beta"])
            #expect(rig.spy.selectionChanges == before + 1)
        }

        /// The large preview follows the selected file itself, not only which file is selected: one that
        /// is only in iCloud is not handed to the preview (its cloud stands in); once it has arrived it is;
        /// and a file that was written again is drawn again. (Only another file counted: the cloud stayed
        /// after the file had come down, and a changed file kept its old picture.)
        @Test func theLargePreviewFollowsTheSelectedFileAsItChanges() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let (rig, surface) = try makeRig(world)
            let root = Fixtures.folder("/fixtures/root")
            var cloudy = FileItem.fixture("/fixtures/root/zebra.pdf", size: 5_000_000, kind: "PDF Document", file: 5)
            cloudy.cloud = CloudState(download: .notDownloaded)
            world.sources.folders[root] = (world.sources.folders[root] ?? []).map { $0.name == "zebra.pdf" ? cloudy : $0 }
            await show(rig, "/fixtures/root", selecting: [url("zebra.pdf")])
            #expect(await HiddenWindows.waitUntil { rig.content.selectedItems.map(\.name) == ["zebra.pdf"] })
            // Only in iCloud: nothing is handed to the preview.
            #expect(surface()?.item == nil)
            // It arrives: the same file, now on this Mac.
            let listing = try #require(world.sources.latest(for: Fixtures.place("/fixtures/root")))
            var arrived = cloudy
            arrived.cloud = CloudState(download: .current)
            listing.send(.updated([arrived]))
            #expect(await HiddenWindows.waitUntil { self.path(surface()?.item) == self.url("zebra.pdf").path })
            // Written again: drawn again.
            let drawn = surface()?.refreshCount ?? 0
            var written = arrived
            written.size = 6_000_000
            written.modified = Date(timeIntervalSince1970: 1_800_000_000)
            listing.send(.updated([written]))
            #expect(await HiddenWindows.waitUntil { (surface()?.refreshCount ?? 0) > drawn })
            // Nothing changed: nothing is drawn again.
            let after = surface()?.refreshCount ?? 0
            listing.send(.updated([written]))
            await HiddenWindows.settle(0.2)
            #expect(surface()?.refreshCount == after)
        }

        /// Finder's Use Groups in gallery view: the strip's thumbnails stand group after group in their one
        /// row, each group's heading before its first thumbnail; the first item of the first group is the
        /// one shown large, and without groups the strip is one run again.
        @Test func theStripStandsGroupAfterGroupUnderUseGroups() async throws {
            defer { HiddenWindows.closeAll() }
            let (rig, surface) = try makeRig()
            rig.content.group = .size
            await show(rig, "/fixtures/root")
            let strip = rig.content.strip
            let collection = strip.collection
            #expect(strip.sections.map(\.title) == ["From 1 MB to 100 MB", "Under 10 KB", "---"])
            #expect(collection.numberOfSections == 3)
            #expect((0..<3).map { collection.numberOfItems(inSection: $0) } == [1, 1, 3])
            // The first of the first group is selected and shown large.
            #expect(await HiddenWindows.waitUntil { rig.content.selectedItems.map(\.name) == ["zebra.pdf"] })
            #expect(path(surface()?.item) == url("zebra.pdf").path)
            // One row, group after group, each heading before its group's first thumbnail.
            rig.display()
            let frames = [IndexPath(item: 0, section: 0), IndexPath(item: 0, section: 1), IndexPath(item: 0, section: 2), IndexPath(item: 2, section: 2)]
                .map { collection.layoutAttributesForItem(at: $0)?.frame ?? .zero }
            #expect(frames.allSatisfy { $0.minY == frames[0].minY })
            #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.maxX <= $1.minX })
            let heading = try #require(collection.supplementaryView(forElementKind: NSCollectionView.elementKindSectionHeader,
                                                                     at: IndexPath(item: 0, section: 1)) as? StripGroupHeadingView)
            #expect(heading.label.stringValue == "Under 10 KB")
            #expect(heading.frame.minX >= frames[0].maxX && heading.frame.maxX <= frames[1].minX)
            #expect(heading.frame.width == StripGroupHeadingView.width(for: "Under 10 KB"))
            #expect(rig.content.summary.itemCount == 5)
            // Without groups: one run, in the list's order.
            rig.content.group = .none
            rig.display()
            #expect(collection.numberOfSections == 1 && collection.numberOfItems(inSection: 0) == 5)
            #expect(rig.content.selectedItems.map(\.name) == ["zebra.pdf"])
        }

        /// View Options' "Thumbnail size" for gallery view: the strip's thumbnails are that large and the
        /// strip as tall as they need; "Show icon preview" off shows the files' icons there.
        @Test func theStripFollowsTheThumbnailSizeOfViewOptions() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let (rig, _) = try makeRig(world)
            await show(rig, "/fixtures/root")
            rig.content.fitStrip(to: .overlay)
            rig.content.view.layoutSubtreeIfNeeded()
            let strip = rig.content.strip
            #expect(strip.view.frame.height == IconViewController.stripHeight)
            world.settings.update { $0.galleryThumbnailSize = 96 }
            rig.content.fitStrip(to: .overlay)
            rig.content.view.layoutSubtreeIfNeeded()
            rig.display()
            #expect(strip.view.frame.height == IconViewController.stripHeight(thumbnail: 96))
            #expect(IconViewController.stripHeight(thumbnail: 96) == IconViewController.stripHeight + 48)
            let first = try #require(strip.collection.item(at: IndexPath(item: 0, section: 0)) as? IconItem)
            #expect(first.iconView.frame.size == NSSize(width: 96, height: 96))
            // A mouse plugged in: the scroll bar's room on top of that.
            rig.content.fitStrip(to: .legacy)
            rig.content.view.layoutSubtreeIfNeeded()
            #expect(strip.view.frame.height == IconViewController.stripHeight(thumbnail: 96) + 17)
        }

        @Test func theStripMakesRoomForAScrollBarThatIsAlwaysShown() async throws {
            // Finder's thumbnails stand 17 points higher with a mouse plugged in, above the scroll bar; with a
            // trackpad the bar comes and goes over them (measured pixel by pixel, 2026-11-26). The strip
            // follows when the system's choice changes.
            defer { HiddenWindows.closeAll() }
            let (rig, _) = try makeRig()
            await show(rig, "/fixtures/root")
            rig.content.fitStrip(to: .legacy)
            rig.content.view.layoutSubtreeIfNeeded()
            #expect(rig.content.strip.view.frame.height == IconViewController.stripHeight + 17)
            rig.content.fitStrip(to: .overlay)
            rig.content.view.layoutSubtreeIfNeeded()
            #expect(rig.content.strip.view.frame.height == IconViewController.stripHeight)
            // The large preview's room does not move with the strip.
            #expect(rig.content.stage.frame.minY >= rig.content.strip.view.frame.maxY)
        }

        @Test func leftAndRightMoveAlongTheStripAndThePreviewFollows() async throws {
            defer { HiddenWindows.closeAll() }
            let (rig, surface) = try makeRig()
            await show(rig, "/fixtures/root")
            #expect(await HiddenWindows.waitUntil { rig.content.selectedItems.map(\.name) == ["Alpha"] })
            rig.content.focus()
            rig.right()
            #expect(await HiddenWindows.waitUntil { rig.content.selectedItems.map(\.name) == ["Beta"] })
            #expect(path(surface()?.item) == url("Beta").path)
            rig.right()
            rig.right()
            #expect(await HiddenWindows.waitUntil { rig.content.selectedItems.map(\.name) == ["notes.txt"] })
            rig.left()
            #expect(await HiddenWindows.waitUntil { path(surface()?.item) == url("Empty").path })
            // The window hears the gallery, not its strip.
            #expect(rig.spy.selectionChanges > 0)
        }

        @Test func whatWasAskedForIsSelectedNotTheFirst() async throws {
            defer { HiddenWindows.closeAll() }
            let (rig, surface) = try makeRig()
            await show(rig, "/fixtures/root", selecting: [url("zebra.pdf")])
            #expect(await HiddenWindows.waitUntil { rig.content.selectedItems.map(\.name) == ["zebra.pdf"] })
            #expect(path(surface()?.item) == url("zebra.pdf").path)
            rig.content.select([url("Beta")])
            #expect(await HiddenWindows.waitUntil { path(surface()?.item) == url("Beta").path })
            // Renaming is not offered in the gallery (its strip has no names).
            #expect(!rig.content.beginRename(with: nil))
            rig.content.close()
            #expect(surface()?.closeCount == 1)
        }
    }
}
