import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// Files dragged out of the app. Every view files are dragged from lets another app do with them what it may
/// do with files dragged out of Finder (copy, link, generic, move, delete), and carries out the one operation
/// that is left to the source: a drag that ends on the Trash in the Dock moves the dragged items to the Trash.
///
/// Two things were wrong before. A table lets nothing leave the app until it is told to, and the table of
/// Semantic Search's matches had never been told: its rows could be dragged about, and no other app ever heard
/// of the drag. And the file views allowed copying and linking alone, which a browser built on Chromium
/// refuses for a page that asks to move what is dropped on it.
extension UITests {
    @Suite struct DragSourceTests {
        /// What a view lets a drag of its rows or icons do outside the app (or inside it), asked the way the
        /// system asks when the drag begins.
        private func allowed(by view: NSView, outsideTheApp: Bool = true) throws -> NSDragOperation {
            let source = try #require(view as? any NSDraggingSource, "\(type(of: view)) is no dragging source")
            return source.draggingSession(NSDraggingSession(), sourceOperationMaskFor: outsideTheApp ? .outsideApplication : .withinApplication)
        }

        private func world() -> TestWorld {
            let world = TestWorld()
            Fixtures.tree(in: world)
            return world
        }

        private func show<Content: BrowserContentView>(_ rig: ViewRig<Content>) async {
            rig.content.show(Fixtures.place("/fixtures/root"), selecting: [])
            _ = await HiddenWindows.waitUntil { rig.content.summary.state != .loading }
            rig.display()
        }

        /// The gallery's large preview without the system's preview view.
        private final class StandInSurface: PreviewSurface {
            let view = NSView()
            var item: URL?
            func refresh() {}
            func close() {}
        }

        /// The address bar's sounds, kept silent.
        private final class Silent: UserFeedback {
            func errorSound() {}
        }

        /// The six operations there are.
        private static let named: [NSDragOperation] = [.copy, .link, .generic, .private, .move, .delete]
        /// What Finder's windows allow a drag of their files to do in another app.
        private static let asFinder: [NSDragOperation] = [.copy, .link, .generic, .move, .delete]
        /// The same without the Trash's operation.
        private static let asFinderButTrash: [NSDragOperation] = [.copy, .link, .generic, .move]

        /// The named operations a mask allows.
        private func operations(in mask: NSDragOperation) -> [NSDragOperation] {
            Self.named.filter { mask.contains($0) }
        }

        @Test func whatLeavesTheAppAllowsWhatFinderAllowsAndThePlaceShownAllButTheTrash() {
            #expect(operations(in: FileDrags.allowedOutsideTheApp) == Self.asFinder)
            #expect(operations(in: FileDrags.allowedOutsideTheAppForThePlaceShown) == Self.asFinderButTrash)
        }

        @Test func rowsOfAColumnAndOfTheListCanBeDraggedToOtherApps() async throws {
            defer { HiddenWindows.closeAll() }
            let columns = try ViewRigs.columns(world())
            await show(columns)
            let table = columns.content.panes[0].table
            try #require(table.numberOfRows > 0)
            #expect(operations(in: try allowed(by: table)) == Self.asFinder)

            let list = try ViewRigs.list(world())
            await show(list)
            #expect(operations(in: try allowed(by: list.content.outline)) == Self.asFinder)
        }

        @Test func iconsAndTheGallerysThumbnailsCanBeDraggedToOtherApps() async throws {
            defer { HiddenWindows.closeAll() }
            let world = world()
            let icons = try ViewRigs.make(IconViewController(services: world.services), in: world, size: NSSize(width: 700, height: 480))
            await show(icons)
            #expect(operations(in: try allowed(by: icons.content.collection)) == Self.asFinder)

            let strip = IconViewController(services: world.services, style: .strip)
            _ = strip.view
            #expect(operations(in: try allowed(by: strip.collection)) == Self.asFinder)
        }

        /// The matches of a Semantic Search are files like any others. (A table lets nothing leave the app
        /// until it is told to: this one had never been told, so a match could be dragged out of the window
        /// and no other app took it.)
        @Test func matchesOfASemanticSearchCanBeDraggedToOtherApps() throws {
            let world = TestWorld()
            let page = SemanticSearchViewController(services: world.services)
            _ = page.view
            #expect(operations(in: try allowed(by: page.table)) == Self.asFinder)
            // And a match still hands over its file.
            #expect(try allowed(by: page.table, outsideTheApp: false) != [])
        }

        /// The folder a window shows, as the icon in the address bar and as the steps of the path bar: what
        /// files allow, but for "delete", so that a drag that strays onto the Trash in the Dock does nothing.
        @Test func thePlaceShownCanBeDraggedToOtherAppsButNotToTheTrash() throws {
            let address = AddressBarController(feedback: Silent())
            address.content = .path("/fixtures/projects")
            let icon = address.view.proxyIcon
            for context in [NSDraggingContext.outsideApplication, .withinApplication] {
                #expect(operations(in: icon.draggingSession(NSDraggingSession(), sourceOperationMaskFor: context)) == Self.asFinderButTrash)
            }

            let world = TestWorld()
            let bar = PathBarController(places: SystemPlaces(home: URL(fileURLWithPath: "/Volumes/Made Up/tester", isDirectory: true)), icons: world.icons)
            _ = bar.view
            #expect(operations(in: bar.pathControl.allowedOutsideTheApp) == Self.asFinderButTrash)
        }

        /// Only a drag that ended on the Trash names files to move there, and it names every file it carried.
        @Test func onlyADragThatEndedOnTheTrashNamesItsFiles() {
            let files = [URL(fileURLWithPath: "/fixtures/root/notes.txt"), URL(fileURLWithPath: "/fixtures/root/Alpha", isDirectory: true)]
            let drag = FakeDraggingInfo(files: files, sequence: 1)
            #expect(FileDrags.filesDroppedOnTrash(operation: .delete, pasteboard: drag.draggingPasteboard).map(\.path) == ["/fixtures/root/notes.txt", "/fixtures/root/Alpha"])
            for other in [NSDragOperation.copy, .move, .link, .generic, .private, .every, []] {
                #expect(FileDrags.filesDroppedOnTrash(operation: other, pasteboard: drag.draggingPasteboard).isEmpty, "\(other.rawValue)")
            }
            // A drag that carried no file (text out of a name being edited, say) names none.
            let text = NSPasteboard.withUniqueName()
            defer { text.releaseGlobally() }
            text.clearContents()
            text.setString("notes", forType: .string)
            #expect(FileDrags.filesDroppedOnTrash(operation: .delete, pasteboard: text).isEmpty)
        }

        /// Every view files are dragged from hands what was dropped on the Trash to its window, and nothing
        /// after any other end of a drag.
        @Test func aDragThatEndsOnTheTrashIsHandedToTheWindowByEveryView() async throws {
            defer { HiddenWindows.closeAll() }
            let files = [URL(fileURLWithPath: "/fixtures/root/notes.txt"), URL(fileURLWithPath: "/fixtures/root/todo.txt")]
            let drag = FakeDraggingInfo(files: files, sequence: 1)
            let board = drag.draggingPasteboard

            let columns = try ViewRigs.columns(world())
            await show(columns)
            columns.content.panes[0].dragOutEnded(.copy, carrying: board)
            columns.content.panes[0].dragOutEnded([], carrying: board)
            #expect(columns.spy.trashed.isEmpty)
            columns.content.panes[0].dragOutEnded(.delete, carrying: board)
            #expect(columns.spy.trashed == [files])

            let list = try ViewRigs.list(world())
            await show(list)
            list.content.dragOutEnded(.move, carrying: board)
            #expect(list.spy.trashed.isEmpty)
            list.content.dragOutEnded(.delete, carrying: board)
            #expect(list.spy.trashed == [files])

            let world = world()
            let icons = try ViewRigs.make(IconViewController(services: world.services), in: world, size: NSSize(width: 700, height: 480))
            await show(icons)
            icons.content.dragOutEnded(.generic, carrying: board)
            #expect(icons.spy.trashed.isEmpty)
            icons.content.dragOutEnded(.delete, carrying: board)
            #expect(icons.spy.trashed == [files])

            // The gallery passes on what its strip of thumbnails says.
            let gallery = GalleryViewController(services: world.services, makeSurface: { StandInSurface() })
            let spy = ContentSpy()
            gallery.delegate = spy
            _ = gallery.view
            gallery.strip.dragOutEnded(.delete, carrying: board)
            #expect(spy.trashed == [files])

            let page = SemanticSearchViewController(services: world.services)
            let heard = ContentSpy()
            page.delegate = heard
            _ = page.view
            page.dragOutEnded(.link, carrying: board)
            #expect(heard.trashed.isEmpty)
            page.dragOutEnded(.delete, carrying: board)
            #expect(heard.trashed == [files])
        }
    }
}
