import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// A drag goes to the innermost view under the pointer that has signed up for drags. The system's image view
/// signs up for dragged files even when it takes none, so a picture inside a list or a page that takes files
/// took the drag away and refused it: files could not be dropped on a folder's picture in the icon view. Every
/// picture is shown in a view that signs up for nothing, and nothing inside a view that takes drags signs up
/// for any.
extension UITests {
    @Suite struct DragDestinationTests {
        /// The gallery's large preview without the system's preview view.
        private final class StandInSurface: PreviewSurface {
            let view = NSView()
            var item: URL?
            func refresh() {}
            func close() {}
        }

        private func show<Content: BrowserContentView>(_ rig: ViewRig<Content>, _ path: String) async {
            rig.content.show(Fixtures.place(path), selecting: [])
            _ = await HiddenWindows.waitUntil { rig.content.summary.state != .loading }
            rig.display()
        }

        @Test func aPictureSignsUpForNoDrags() {
            let picture = DisplayImageView()
            #expect(picture.registeredDraggedTypes.isEmpty)
            picture.image = NSImage(size: NSSize(width: 8, height: 8))
            picture.isEditable = true
            picture.isEditable = false
            #expect(picture.registeredDraggedTypes.isEmpty)
            #expect(DisplayImageView(image: NSImage(size: NSSize(width: 8, height: 8))).registeredDraggedTypes.isEmpty)
            #expect(DisplayImageView(image: NSImage(size: NSSize(width: 8, height: 8))).image != nil)
        }

        /// What the other tests look with: a view that takes drags inside another that does is found, at any
        /// depth, and one that lies in nothing that takes drags is not.
        @Test func aViewThatTakesDragsInsideAnotherIsFound() {
            let page = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
            let list = NSScrollView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
            list.registerForDraggedTypes([.fileURL])
            let row = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
            let picture = NSTextField(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
            picture.registerForDraggedTypes([.fileURL])
            let apart = NSView(frame: NSRect(x: 100, y: 0, width: 100, height: 100))
            apart.registerForDraggedTypes([.fileURL])
            page.addSubview(list)
            page.addSubview(apart)
            list.addSubview(row)
            #expect(dragTakersInsideDragTakers(in: page).isEmpty)
            row.addSubview(picture)
            #expect(dragTakersInsideDragTakers(in: page) == ["NSTextField inside NSScrollView"])
            // The text view lent to a field that is being typed in is not counted.
            let editor = NSTextView(frame: NSRect(x: 30, y: 0, width: 60, height: 20))
            editor.isFieldEditor = true
            editor.registerForDraggedTypes([.string, .fileURL])
            row.addSubview(editor)
            #expect(!editor.registeredDraggedTypes.isEmpty)
            #expect(dragTakersInsideDragTakers(in: page) == ["NSTextField inside NSScrollView"])
            editor.isFieldEditor = false
            #expect(dragTakersInsideDragTakers(in: page) == ["NSTextField inside NSScrollView", "NSTextView inside NSScrollView"])
        }

        /// The icon view: its icons (a folder's picture is what files are dropped on), their names, and the
        /// picture behind them.
        @Test func nothingInTheIconViewTakesADragAwayFromIt() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            Fixtures.tree(in: world)
            let rig = try ViewRigs.make(IconViewController(services: world.services), in: world, size: NSSize(width: 700, height: 480))
            let scratch = try ScratchFolder()
            let wall = try scratch.file("wall.png", try SystemIconsTests.drawPNG(width: 40, height: 30))
            world.settings.update { $0.iconBackground = wall.path }
            await show(rig, "/fixtures/root")
            await rig.content.backgroundTask?.value
            rig.display()
            let collection = rig.content.collection
            #expect(collection.backgroundView != nil)
            #expect(collection.visibleItems().count == 5)
            #expect(!collection.registeredDraggedTypes.isEmpty)
            #expect(dragTakersInsideDragTakers(in: rig.sink) == [])
            // The pictures themselves, and the one behind them: signed up for nothing.
            let pictures = collection.visibleItems().compactMap { ($0 as? IconItem)?.iconView }
            #expect(pictures.count == 5 && pictures.allSatisfy { $0.registeredDraggedTypes.isEmpty })
            #expect(collection.backgroundView?.registeredDraggedTypes.isEmpty == true)
        }

        /// The icons a drag carries stay in their places while they are dragged, as in Finder: the system's
        /// collection view hides them as the drag begins.
        @Test func draggedIconsStayInTheirPlaces() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            Fixtures.tree(in: world)
            let rig = try ViewRigs.make(IconViewController(services: world.services), in: world, size: NSSize(width: 700, height: 480))
            await show(rig, "/fixtures/root")
            let dragged: Set<IndexPath> = [IndexPath(item: 1, section: 0), IndexPath(item: 3, section: 0)]
            let views = dragged.compactMap { rig.content.collection.item(at: $0)?.view }
            #expect(views.count == 2)
            // As the system leaves them when it says that the drag begins.
            views.forEach { $0.isHidden = true }
            rig.content.keepDraggedIconsShown(at: dragged)
            #expect(views.allSatisfy { !$0.isHidden })
        }

        /// A folder a drag would be dropped on is drawn as a selected item, as in Finder; and for the moments in
        /// which the system flashes it before it springs it open, the square behind its icon goes while its
        /// name stays, twice, as in Finder.
        @Test func aFolderUnderADragIsDrawnSelectedAndFlashesBeforeItSpringsOpen() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            Fixtures.tree(in: world)
            let rig = try ViewRigs.make(IconViewController(services: world.services), in: world, size: NSSize(width: 700, height: 480))
            await show(rig, "/fixtures/root")
            let collection = rig.content.collection
            let folder = try #require(collection.item(at: IndexPath(item: 0, section: 0)) as? IconItem)
            let other = try #require(collection.item(at: IndexPath(item: 1, section: 0)) as? IconItem)
            #expect(folder.file?.name == "Alpha")
            #expect(!folder.showsSelectionSquare && !folder.showsNameSelected)

            // The drag comes over the folder: the collection view marks it as the place of the drop.
            folder.highlightState = .asDropTarget
            #expect(folder.showsSelectionSquare && folder.showsNameSelected)
            #expect(!other.showsSelectionSquare)

            // The system's flash, as it tells it: emphasized, standard, emphasized, standard; then it opens.
            let frame = collection.frameForItem(at: 0)
            let drag = FakeDraggingInfo(files: [URL(fileURLWithPath: "/fixtures/elsewhere/dragged.txt")], sequence: 1)
            drag.draggingLocation = collection.convert(NSPoint(x: frame.midX, y: frame.minY + 30), to: nil)
            drag.springLoadingHighlight = .standard
            #expect(collection.springLoadingEntered(drag) == .enabled)
            collection.springLoadingHighlightChanged(drag)
            #expect(folder.showsSelectionSquare)
            var seen: [Bool] = []
            for highlight in [NSSpringLoadingHighlight.emphasized, .standard, .emphasized, .standard] {
                drag.springLoadingHighlight = highlight
                collection.springLoadingHighlightChanged(drag)
                seen.append(folder.showsSelectionSquare)
                #expect(folder.showsNameSelected)
                #expect(!other.showsSelectionSquare && !other.springFlashIsOff)
            }
            #expect(seen == [false, true, false, true])

            // Opened in the middle of a flash, left in the middle of one, or the cell used for another file:
            // the square is not left off.
            drag.springLoadingHighlight = .emphasized
            collection.springLoadingHighlightChanged(drag)
            #expect(!folder.showsSelectionSquare)
            collection.springLoadingActivated(true, draggingInfo: drag)
            #expect(folder.showsSelectionSquare)
            #expect(rig.spy.sprung.map(\.name) == ["Alpha"])
            collection.springLoadingHighlightChanged(drag)
            #expect(!folder.showsSelectionSquare)
            collection.springLoadingExited(drag)
            #expect(folder.showsSelectionSquare)
            folder.springFlashIsOff = true
            folder.prepareForReuse()
            #expect(!folder.springFlashIsOff)

            // The drag goes on: the folder is as it was.
            folder.highlightState = .none
            #expect(!folder.showsSelectionSquare && !folder.showsNameSelected)
        }

        /// The picture that follows the pointer while an icon is dragged: the icon, and the name in white on the
        /// selection colour as a selected item's name is shown, as in Finder. In the gallery's strip, where the
        /// icons have no names, the icon alone.
        @Test func theDraggedPictureIsTheIconAndTheNameOnTheSelectionColour() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            Fixtures.tree(in: world)
            let rig = try ViewRigs.make(IconViewController(services: world.services), in: world, size: NSSize(width: 700, height: 480))
            await show(rig, "/fixtures/root")
            let item = try #require(rig.content.collection.item(at: IndexPath(item: 3, section: 0)) as? IconItem)
            #expect(item.file?.name == "notes.txt")
            #expect(item.iconView.image != nil)
            let colourBefore = item.nameField.textColor
            let parts = item.draggingImageComponents
            #expect(parts.map(\.key) == [.icon, .label])
            guard parts.count == 2 else { return }
            // The icon where the item shows it, as large as it is shown; the name where the item's name is,
            // with the room of the colour round it. (The parts are placed from the item's bottom edge up; the
            // item's own view counts from its top down.)
            let height = item.view.bounds.height
            func fromBelow(_ frame: NSRect) -> NSRect { NSRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height) }
            #expect(item.view.isFlipped)
            #expect(fromBelow(item.iconView.frame).insetBy(dx: -0.5, dy: -0.5).contains(parts[0].frame))
            #expect(abs(parts[0].frame.midX - item.iconView.frame.midX) < 0.5)
            #expect(abs(parts[0].frame.midY - fromBelow(item.iconView.frame).midY) < 0.5)
            #expect(parts[1].frame == fromBelow(item.nameField.frame.insetBy(dx: -3, dy: -1)))
            // The name under the icon.
            #expect(parts[1].frame.maxY <= parts[0].frame.minY)
            // The name's picture: the selection colour to its edges (more blue than red, in light and in dark),
            // nothing outside its rounded corners; and the item's own name is left in its colour.
            let image = try #require(parts[1].contents as? NSImage)
            let size = parts[1].frame.size
            let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            image.draw(in: NSRect(origin: .zero, size: size))
            NSGraphicsContext.restoreGraphicsState()
            let edge = try #require(bitmap.colorAt(x: 1, y: Int(size.height / 2)))
            #expect(edge.alphaComponent > 0.9 && edge.blueComponent > edge.redComponent + 0.2)
            let corner = try #require(bitmap.colorAt(x: 0, y: 0))
            #expect(corner.alphaComponent < 0.5)
            // The name is written on it, in white: some of it is nearly white, most of it the selection colour.
            var white = 0
            var coloured = 0
            for x in 0..<bitmap.pixelsWide {
                for y in 0..<bitmap.pixelsHigh {
                    guard let pixel = bitmap.colorAt(x: x, y: y), pixel.alphaComponent > 0.9 else { continue }
                    if pixel.redComponent > 0.85 && pixel.greenComponent > 0.85 && pixel.blueComponent > 0.85 { white += 1 }
                    if pixel.blueComponent > pixel.redComponent + 0.2 { coloured += 1 }
                }
            }
            #expect(white > 10 && coloured > white)
            #expect(item.nameField.textColor == colourBefore)

            // A picture taller than wide lies in the middle of the icon's room.
            #expect(IconItem.fitted(NSSize(width: 50, height: 100), in: NSRect(x: 10, y: 20, width: 64, height: 64))
                == NSRect(x: 26, y: 20, width: 32, height: 64))

            // The strip of the gallery: the icon alone.
            let gallery = GalleryViewController(services: world.services, makeSurface: { StandInSurface() })
            let second = try ViewRigs.make(gallery, in: world, size: NSSize(width: 800, height: 520))
            await show(second, "/fixtures/root")
            let thumb = try #require(second.content.strip.collection.item(at: IndexPath(item: 3, section: 0)) as? IconItem)
            #expect(thumb.iconView.image != nil)
            #expect(thumb.draggingImageComponents.map(\.key) == [.icon])
        }

        @Test func nothingInTheListViewTakesADragAwayFromIt() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            Fixtures.tree(in: world)
            let rig = try ViewRigs.list(world)
            await show(rig, "/fixtures/root")
            #expect(rig.content.outline.numberOfRows == 5)
            #expect(rig.content.outline.rowView(atRow: 0, makeIfNecessary: false) != nil)
            #expect(!rig.content.outline.registeredDraggedTypes.isEmpty)
            #expect(dragTakersInsideDragTakers(in: rig.sink) == [])
        }

        @Test func nothingInTheColumnViewTakesADragAwayFromIt() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            Fixtures.tree(in: world)
            let rig = try ViewRigs.columns(world)
            await show(rig, "/fixtures/root/Alpha")
            let tables = rig.content.panes.map(\.table)
            #expect(tables.count >= 2 && tables.allSatisfy { $0.numberOfRows > 0 && !$0.registeredDraggedTypes.isEmpty })
            #expect(dragTakersInsideDragTakers(in: rig.sink) == [])
        }

        @Test func nothingInTheGalleryTakesADragAwayFromIt() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            Fixtures.tree(in: world)
            let gallery = GalleryViewController(services: world.services, makeSurface: { StandInSurface() })
            let rig = try ViewRigs.make(gallery, in: world, size: NSSize(width: 800, height: 520))
            await show(rig, "/fixtures/root")
            #expect(rig.content.strip.collection.visibleItems().count > 0)
            #expect(dragTakersInsideDragTakers(in: rig.sink) == [])
        }

        @Test func nothingInTheSidebarTakesADragAwayFromIt() throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let sidebar = SidebarViewController(content: FixtureSidebarContent(Fixture.snapshot()), volumes: RecordingVolumes(),
                                                disks: FixtureDisks(), services: world.services, home: Fixture.home)
            let window = try hostOffDisplay(sidebar)
            window.displayIfNeeded()
            let outline = sidebar.outlineView
            #expect(outline.numberOfRows > 3)
            #expect(!outline.registeredDraggedTypes.isEmpty)
            let root = try #require(window.contentView)
            #expect(dragTakersInsideDragTakers(in: root) == [])
        }

        /// The pages that take files anywhere on them.
        @Test func nothingOnThePagesThatTakeFilesTakesADragAwayFromThem() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let airDrop = AirDropViewController(services: world.services)
            let first = try ViewRigs.make(airDrop, in: world, size: NSSize(width: 700, height: 480))
            airDrop.show(.airDrop, selecting: [])
            first.display()
            #expect(!airDrop.page.registeredDraggedTypes.isEmpty)
            #expect(airDrop.pictureView.superview != nil)
            #expect(dragTakersInsideDragTakers(in: first.sink) == [])

            world.services.useFiling(FilingRecords.inMemory())
            let filing = FilingViewController(services: world.services)
            let second = try ViewRigs.make(filing, in: world, size: NSSize(width: 900, height: 600))
            filing.show(.filing, selecting: [])
            await filing.loading?.value
            second.display()
            #expect(dragTakersInsideDragTakers(in: second.sink) == [])
        }
    }
}
