import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

/// Finder's columns run on under the sidebar's glass: scrolled, they slide beneath it, and at their start
/// the first column stands at the sidebar's edge. Every other view starts at that edge (seen pixel by
/// pixel against Finder's window, 2026-11-26).
extension UITests {
    @Suite struct FileViewUnderSidebarTests {
        /// Real column views; stand-ins for everything else.
        final class ColumnsOnly: BrowserComponentFactory {
            let stubs = StubComponents()
            func makeContentView(_ style: ViewStyle, services: AppServices) -> any BrowserContentView {
                style == .column ? ColumnStripViewController(services: services) : stubs.makeContentView(style, services: services)
            }
            func makeSidebar(services: AppServices) -> any SidebarComponent { stubs.makeSidebar(services: services) }
            func makePreview(services: AppServices) -> any PreviewComponent { stubs.makePreview(services: services) }
            func makeQuickLook(for source: any QuickLookSource, services: AppServices) -> any QuickLookComponent {
                stubs.makeQuickLook(for: source, services: services)
            }
        }

        private func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }

        @Test func theColumnsRunOnUnderTheSidebarAndStartAtItsEdge() async throws {
            defer { HiddenWindows.closeAll() }
            var settings = BrowserSettings()
            settings.viewStyle = .column
            settings.showsSidebar = true
            settings.showsPreviewPane = false
            let world = TestWorld(settings: settings)
            Fixtures.tree(in: world)
            world.services.components = ColumnsOnly()
            let controller = BrowserWindowController(services: world.services, location: Fixtures.place("/fixtures/root"))
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 900, height: 500))
            let strip = try #require(controller.content as? ColumnStripViewController)
            #expect(await HiddenWindows.waitUntil { strip.summary.state == .loaded })
            window.contentView?.layoutSubtreeIfNeeded()

            let sidebarEdge = frame(controller.sidebar.viewController.view).maxX
            #expect(sidebarEdge > 100)
            // The strip reaches under the sidebar; its first column starts where the sidebar ends.
            #expect(frame(strip.view).minX < sidebarEdge - 100)
            let first = try #require(strip.panes.first)
            #expect(abs(frame(first.view).minX - sidebarEdge) <= 1, "first column at \(frame(first.view).minX), sidebar ends at \(sidebarEdge)")
            // Its rows are not pushed aside by the sidebar beside them.
            #expect(abs(first.scrollView.contentView.bounds.minX) < 0.5)

            // Columns wider than the room are scrolled to the last one, and the first slides under the sidebar.
            strip.show(Fixtures.place("/fixtures/root/Alpha/Inner"), selecting: [])
            #expect(await HiddenWindows.waitUntil { strip.summary.state == .loaded && strip.panes.count == 3 })
            window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 640, height: 500)), display: false)
            window.contentView?.layoutSubtreeIfNeeded()
            await HiddenWindows.settle(0.2)
            let last = try #require(strip.panes.last)
            #expect(abs(frame(last.view).maxX - frame(strip.scrollView).maxX) <= 1)
            #expect(frame(strip.panes[0].view).minX < sidebarEdge - 50)
            #expect(abs(strip.panes[0].scrollView.contentView.bounds.minX) < 0.5)
            // They have their bar, which starts where the sidebar ends (with a mouse it is always drawn).
            strip.scrollView.scrollerStyle = .legacy
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(strip.scrollView.hasHorizontalScroller)
            let bar = try #require(strip.scrollView.horizontalScroller)
            #expect(!bar.isHidden)
            #expect(abs(frame(bar).minX - sidebarEdge) <= 1, "the bar starts at \(frame(bar).minX), the sidebar ends at \(sidebarEdge)")
            // Wide enough for every column: no bar.
            window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 1300, height: 500)), display: false)
            window.contentView?.layoutSubtreeIfNeeded()
            await HiddenWindows.settle(0.2)
            #expect(!strip.scrollView.hasHorizontalScroller)
            controller.window?.close()
        }
    }
}
