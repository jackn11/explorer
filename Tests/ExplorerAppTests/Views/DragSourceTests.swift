import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// Files dragged out of the app, to another app.
extension UITests {
    @Suite struct DragSourceTests {
        /// What a view lets a drag of its rows or icons do outside the app (or inside it), asked the way the
        /// system asks when the drag begins.
        private func allowed(by view: NSView, outsideTheApp: Bool = true) throws -> NSDragOperation {
            let source = try #require(view as? any NSDraggingSource, "\(type(of: view)) is no dragging source")
            return source.draggingSession(NSDraggingSession(), sourceOperationMaskFor: outsideTheApp ? .outsideApplication : .withinApplication)
        }

        /// The matches of a Semantic Search are files like any others. (A table lets nothing leave the app
        /// until it is told to: this one had never been told, so a match could be dragged out of the window
        /// and no other app took it.)
        @Test func matchesOfASemanticSearchCanBeDraggedToOtherApps() throws {
            let world = TestWorld()
            let page = SemanticSearchViewController(services: world.services)
            _ = page.view
            let mask = try allowed(by: page.table)
            #expect(mask.contains(.copy) && mask.contains(.link) && mask.contains(.generic))
            // And a match still hands over its file inside the app.
            #expect(try allowed(by: page.table, outsideTheApp: false) != [])
        }
    }
}
