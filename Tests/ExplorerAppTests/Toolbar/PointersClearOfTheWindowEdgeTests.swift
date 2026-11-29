import AppKit
import ExplorerCore
import ExplorerSystem
import ObjectiveC
import Testing
@testable import ExplorerApp

extension UITests {
    /// macOS resizes a window from a thin strip along its edges, and shows the resize arrows there. A view
    /// with a pointer of its own that reached into the strip hid them: in column view the divider of the
    /// last pane lies on the window's right edge, so the arrows never showed along that edge. Explorer's
    /// own views set their pointers short of the strip.
    @Suite struct PointersClearOfTheWindowEdgeTests {
        /// A pointer one of the window's views set over a part of it: the view, where in the window, which.
        private struct Pointer {
            let view: NSView
            let rect: NSRect
            let cursor: NSCursor
        }

        /// Every pointer the window's views set up, read as they are set (they cannot be read back afterwards).
        private func pointers(of window: NSWindow) throws -> [Pointer] {
            let selector = #selector(NSView.addCursorRect(_:cursor:))
            let method = try #require(class_getInstanceMethod(NSView.self, selector))
            let original = method_getImplementation(method)
            typealias Add = @convention(c) (NSView, Selector, NSRect, NSCursor) -> Void
            var found: [Pointer] = []
            let block: @convention(block) (NSView, NSRect, NSCursor) -> Void = { view, rect, cursor in
                if view.window === window { found.append(Pointer(view: view, rect: view.convert(rect, to: nil), cursor: cursor)) }
                unsafeBitCast(original, to: Add.self)(view, selector, rect, cursor)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
            defer { method_setImplementation(method, original) }
            window.resetCursorRects()
            return found
        }

        /// The points of `rect` (in the window) that the window takes for resizing: there a press goes to the
        /// window's frame itself, not to any of its views.
        private func takenForResizing(_ rect: NSRect, in window: NSWindow) throws -> [NSPoint] {
            let frameView = try #require(window.contentView?.superview)
            let inside = rect.intersection(frameView.bounds)
            guard !inside.isEmpty else { return [] }
            var taken: [NSPoint] = []
            var y = inside.minY + 0.25
            while y < inside.maxY {
                var x = inside.minX + 0.25
                while x < inside.maxX {
                    if frameView.hitTest(NSPoint(x: x, y: y)) === frameView { taken.append(NSPoint(x: x, y: y)) }
                    x += 0.5
                }
                // A pointer's rect can be as tall as the window: every row of points near its ends, a few between.
                y += (y < inside.minY + 20 || y > inside.maxY - 20) ? 0.5 : 8
            }
            return taken
        }

        /// A real window on a folder deep enough that its columns fill the window and run past it.
        private func browser(_ style: ViewStyle, in scratch: BrowserScratch) async throws -> (BrowserWindowController, ExplorerWindow) {
            var settings = BrowserSettings()
            settings.viewStyle = style
            let world = TestWorld(settings: settings)
            let volumes = VolumeMonitor()
            volumes.start()
            let sidebar = SidebarModel(store: SidebarStore(lists: FinderSidebarLists(), volumes: volumes))
            sidebar.start()
            let tagColors = FinderTagColors(content: sidebar)
            world.services.sources = LiveSources(volumes: volumes, tagColors: tagColors)
            world.services.icons = SystemIcons()
            world.services.places = SidebarPlaces(content: sidebar)
            world.services.tagColors = tagColors
            world.services.components = LiveComponents(sidebarContent: sidebar, volumes: volumes)
            let controller = BrowserWindowController(services: world.services, location: .folder(scratch.url))
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 944, height: 553))
            #expect(await HiddenWindows.waitUntil(15) { controller.content.summary.state == .loaded })
            await HiddenWindows.settle(0.5)
            window.contentView?.layoutSubtreeIfNeeded()
            return (controller, window)
        }

        private func isExplorers(_ view: NSView) -> Bool { Bundle(for: type(of: view)) == Bundle(for: ColumnResizeHandle.self) }

        @Test func noPointerOfExplorersOwnReachesIntoTheStripTheWindowIsResizedFrom() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try BrowserScratch()
            for number in 1...40 { scratch.makeFile("File \(number).txt") }
            for style in [ViewStyle.column, .list, .icon, .gallery] {
                let (_, window) = try await browser(style, in: scratch)
                let size = window.frame.size
                // The window does keep a strip along its right edge (or this would test nothing).
                #expect(try !takenForResizing(NSRect(x: size.width - 3, y: 100, width: 3, height: 100), in: window).isEmpty)
                let own = try pointers(of: window).filter { isExplorers($0.view) }
                for pointer in own {
                    let taken = try takenForResizing(pointer.rect, in: window)
                    #expect(taken.isEmpty, "\(style): \(type(of: pointer.view)) sets a pointer over \(pointer.rect), \(taken.count) points of which the window resizes from, the first \(String(describing: taken.first))")
                }
                if style == .column {
                    // The last pane's divider lies on the window's right edge, and can still be dragged: its pointer
                    // is there, just short of the strip.
                    let dividers = own.filter { $0.view is ColumnResizeHandle && $0.rect.maxX > size.width - 8 && $0.rect.minX < size.width }
                    let last = try #require(dividers.first, "no divider at the window's edge: \(own.filter { $0.view is ColumnResizeHandle }.map(\.rect))")
                    #expect(last.rect.width >= 2 && last.rect.maxX < size.width, "the divider's pointer is over \(last.rect)")
                    #expect(abs(last.view.convert(last.view.bounds, to: nil).maxX - size.width) <= 0.5)
                }
                HiddenWindows.closeAll()
                await HiddenWindows.settle(0.2)
            }
        }

        /// The cut is made only where the window's strip is: a rect away from every edge is left whole, and one
        /// that runs to the right edge loses just the strip.
        @Test func onlyTheStripIsGivenUp() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try BrowserScratch()
            let (_, window) = try await browser(.list, in: scratch)
            let content = try #require(window.contentView)
            let size = window.frame.size
            let inside = NSRect(x: 300, y: 200, width: 100, height: 50)
            #expect(content.convert(content.clearOfTheWindowsEdges(content.convert(inside, from: nil)), to: nil) == inside)
            let atTheEdge = NSRect(x: size.width - 6, y: 200, width: 6, height: 100)
            let cut = content.convert(content.clearOfTheWindowsEdges(content.convert(atTheEdge, from: nil)), to: nil)
            #expect(cut.minX == atTheEdge.minX && cut.minY == atTheEdge.minY && cut.height == atTheEdge.height)
            #expect(cut.maxX < size.width && cut.width >= 2, "left of the edge rect: \(cut)")
            #expect(try takenForResizing(cut, in: window).isEmpty)
            // One that runs past the edge (a divider sticking out of the window by a point or two) loses the strip
            // all the same.
            for out in [0.25, 1, 2, 3, 5] as [CGFloat] {
                let across = NSRect(x: size.width - 6 + out, y: 200, width: 6, height: 100)
                let answer = content.clearOfTheWindowsEdges(content.convert(across, from: nil))
                // (Where all of it that is in the window is strip, nothing is left.)
                guard !answer.isEmpty else {
                    #expect(size.width - across.minX <= 4, "sticking out by \(out): nothing kept of \(across)")
                    continue
                }
                let kept = content.convert(answer, to: nil)
                #expect(try takenForResizing(kept, in: window).isEmpty, "sticking out by \(out): \(kept)")
                #expect(kept.minX == across.minX && kept.maxX < size.width, "sticking out by \(out): \(kept)")
            }
            // Out of the window altogether (scrolled out of sight): as it was.
            let outside = NSRect(x: -400, y: 200, width: 6, height: 100)
            #expect(content.convert(content.clearOfTheWindowsEdges(content.convert(outside, from: nil)), to: nil) == outside)
        }
    }
}
