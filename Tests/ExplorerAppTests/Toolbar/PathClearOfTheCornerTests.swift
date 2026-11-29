import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

extension UITests {
    /// The strip with the path runs into the window's lower right corner, where macOS resizes the window. A
    /// text field brings a pointer of its own, and where it reached into that corner the pointer did not
    /// change to the resize arrows. The field keeps out of the corner, idle and while the path is edited,
    /// and is as wide as before wherever the strip does not reach a corner.
    @Suite struct PathClearOfTheCornerTests {
        private func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }

        /// The points of `rect` (in the window) that the window takes for resizing: there a press goes to the
        /// window's frame itself, not to any of its views.
        private func takenForResizing(_ rect: NSRect, in window: NSWindow) throws -> [NSPoint] {
            let frameView = try #require(window.contentView?.superview)
            var taken: [NSPoint] = []
            var y = rect.minY + 0.25
            while y < rect.maxY {
                var x = rect.minX + 0.25
                while x < rect.maxX {
                    let point = NSPoint(x: x, y: y)
                    if frameView.hitTest(point) === frameView { taken.append(point) }
                    x += 0.5
                }
                y += 0.5
            }
            return taken
        }

        @Test func thePathKeepsOutOfTheCornerTheWindowIsResizedFrom() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try BrowserScratch()
            var settings = BrowserSettings()
            settings.viewStyle = .column
            let world = TestWorld(settings: settings)
            let (controller, _) = makeBrowser(world, at: scratch.url.path)
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 944, height: 553))
            window.contentView?.layoutSubtreeIfNeeded()
            let bar = controller.addressBar.view
            let field = controller.addressBar.field
            #expect(bar.isInBottomBar)
            // The strip reaches the window's right edge, and the window keeps a corner there for resizing.
            #expect(abs(frame(bar).maxX - window.frame.width) <= 0.5)
            let corner = try #require(window.contentView).edgeInsets(for: .safeArea(cornerAdaptation: .horizontal)).right
            #expect(corner > 0)
            #expect(try !takenForResizing(NSRect(x: window.frame.width - corner, y: 0, width: corner, height: corner), in: window).isEmpty)

            // Idle: no point of the field is one the window resizes from, and it ends where the corner begins.
            #expect(try takenForResizing(frame(field), in: window).isEmpty, "the field is at \(frame(field))")
            #expect(abs(frame(field).maxX - (window.frame.width - corner)) <= 0.5, "the field ends at \(frame(field).maxX)")

            // Being edited: the same for the field editor, which brings the I-beam then.
            controller.focusAddressBar(nil)
            #expect(controller.addressBar.isEditing)
            let editor = try #require(field.currentEditor() as? NSTextView)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(try takenForResizing(frame(editor), in: window).isEmpty, "the editor is at \(frame(editor))")
            HiddenWindows.key("\u{1b}", keyCode: 53, in: window)

            // Wider and narrower, the field follows the window's edge.
            for width: CGFloat in [1300, 700] {
                window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: width, height: 553)), display: true)
                window.contentView?.layoutSubtreeIfNeeded()
                #expect(try takenForResizing(frame(field), in: window).isEmpty, "at \(width): the field is at \(frame(field))")
                #expect(abs(frame(field).maxX - (width - corner)) <= 0.5, "at \(width): the field ends at \(frame(field).maxX)")
            }
        }

        /// With the preview pane beside it the strip ends short of the window's corner, and the field keeps
        /// its usual room before the strip's end.
        @Test func awayFromTheCornerTheFieldIsAsWideAsBefore() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try BrowserScratch()
            var settings = BrowserSettings()
            settings.viewStyle = .list
            let world = TestWorld(settings: settings)
            let (controller, _) = makeBrowser(world, at: scratch.url.path)
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1000, height: 553))
            if controller.previewItem.isCollapsed { controller.togglePreviewPane(nil) }
            await HiddenWindows.settle(0.5)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(!controller.previewItem.isCollapsed)
            let bar = controller.addressBar.view
            let field = controller.addressBar.field
            #expect(frame(bar).maxX < window.frame.width - 100, "the strip ends at \(frame(bar).maxX)")
            let textEnd = bar.convert(field.bounds, from: field).maxX - field.alignmentRectInsets.right
            #expect(abs(textEnd - (bar.bounds.maxX - AddressBarView.trailingInset)) <= 0.5, "the text ends at \(textEnd) of \(bar.bounds.maxX)")
        }
    }
}
