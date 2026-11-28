import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// The last column's divider is dragged left in a real window, step by step as a hand would, and the preview
/// column must stay whole: from the columns' edge to the window's, its contents laid out for its width
/// (nothing cut off at its right edge, every value shown).
extension UITests {
    @Suite struct PreviewDividerDragTests {
        @Test(.enabled(if: HiddenWindows.picturesPossible))
        func draggingTheLastColumnsDividerKeepsThePreviewWhole() async throws {
            defer { HiddenWindows.closeAll() }
            var settings = BrowserSettings(finder: FinderPreferences.load())
            settings.viewStyle = .column
            settings.columnShowsPreview = true
            settings.showsPreviewPane = false
            let world = TestWorld(settings: settings)
            let volumes = VolumeMonitor()
            volumes.start()
            defer { volumes.stop() }
            let sidebar = SidebarModel(store: SidebarStore(lists: FinderSidebarLists(), volumes: volumes))
            sidebar.start()
            let tagColors = FinderTagColors(content: sidebar)
            world.services.sources = LiveSources(volumes: volumes, tagColors: tagColors)
            world.services.icons = SystemIcons()
            world.services.places = SidebarPlaces(content: sidebar)
            world.services.tagColors = tagColors
            world.services.components = LiveComponents(sidebarContent: sidebar, volumes: volumes)

            let folder = URL(fileURLWithPath: "/System/Library/CoreServices", isDirectory: true)
            let picture = folder.appendingPathComponent("DefaultBackground.jpg")
            let controller = BrowserWindowController(services: world.services, location: .folder(folder))
            let window = try #require(controller.window as? ExplorerWindow)
            // As a window seen in use: four columns wider than the room beside the sidebar, the preview at
            // its least width, the strip scrolled to its end.
            try HiddenWindows.show(window, .belowDesktop, size: NSSize(width: 1100, height: 700))
            let strip = try #require(controller.content as? ColumnStripViewController)
            #expect(await HiddenWindows.waitUntil(15) { strip.summary.state == .loaded })
            strip.select([picture])
            #expect(await HiddenWindows.waitUntil(10) { strip.previewedItem?.url.lastPathComponent == "DefaultBackground.jpg" })
            await HiddenWindows.settle(2)
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()

            func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }
            var report: [String] = []
            func check(_ step: String) throws {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                let preview = try #require(strip.preview?.viewController as? PreviewViewController)
                let pane = frame(preview.view)
                let last = try #require(strip.panes.last)
                let columnsEnd = frame(last.view).maxX
                let content = preview.content
                let box = frame(content.box)
                let values = content.rows.map { frame($0.valueLabel) }
                report.append("\(step): columns end \(columnsEnd), preview \(pane.minX)..\(pane.maxX), content width \(content.frame.width), box \(box.minX)..\(box.maxX), name \(frame(content.nameLabel).maxX), values end \(values.map(\.maxX).max() ?? 0)")
                // The preview is the strip's last column: from the columns' edge to the window's while they
                // leave it 240 points or more, and 240 points wide past the window's edge when they do not.
                if columnsEnd + PreviewMetrics.leastWidth <= window.frame.width + 0.5 {
                    #expect(abs(pane.maxX - window.frame.width) <= 1, "\(step): the preview ends at \(pane.maxX)")
                } else {
                    #expect(abs(pane.width - PreviewMetrics.leastWidth) <= 1, "\(step): the preview is \(pane.width) wide")
                }
                #expect(abs(pane.minX - columnsEnd) <= 1.5, "\(step): the preview starts at \(pane.minX), the columns end at \(columnsEnd)")
                // Its contents are laid out for its width: nothing runs past its right edge.
                #expect(box.maxX <= pane.maxX + 0.5, "\(step): the picture ends at \(box.maxX), the preview at \(pane.maxX)")
                for value in values where value.width > 0 {
                    #expect(value.maxX <= pane.maxX + 0.5, "\(step): a value ends at \(value.maxX), the preview at \(pane.maxX)")
                }
                #expect(abs(content.frame.width - preview.scrollView.contentView.bounds.width) <= 0.5, "\(step): content \(content.frame.width) wide in a room of \(preview.scrollView.contentView.bounds.width)")
            }
            try check("before")
            try HiddenWindows.saveSnapshot(window, named: "divider-before")

            // The last column's divider, dragged left as a hand does, a few points at a time: it follows the
            // pointer, the columns before it stay where they are, and the preview takes the room.
            let last = try #require(strip.panes.last)
            let first = try #require(strip.panes.first)
            let edgeAtStart = frame(last.view).maxX
            let firstAtStart = frame(first.view).minX
            last.resizeHandle.begin?()
            for step in stride(from: -10, through: -120, by: -10) {
                last.resizeHandle.drag?(CGFloat(step), false, false)
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                let edge = frame(last.view).maxX
                #expect(abs(edge - (edgeAtStart + CGFloat(step))) <= 0.5, "dragged \(step): the divider is at \(edge), the pointer at \(edgeAtStart + CGFloat(step))")
                #expect(abs(frame(first.view).minX - firstAtStart) <= 0.5, "dragged \(step): the first column moved to \(frame(first.view).minX) from \(firstAtStart)")
                let preview = try #require(strip.preview?.viewController.view)
                #expect(abs(frame(preview).minX - edge) <= 1, "dragged \(step): the preview starts at \(frame(preview).minX), the divider is at \(edge)")
            }
            last.resizeHandle.drag?(-120, false, true)
            await HiddenWindows.settle(1)
            try check("dragged left")
            #expect(abs(frame(last.view).maxX - (edgeAtStart - 120)) <= 0.5, "after the drag the divider is at \(frame(last.view).maxX)")
            try HiddenWindows.saveSnapshot(window, named: "divider-left")

            // Then all the way to the right: the divider follows the pointer as far as it is dragged, as
            // Finder's does, pushing the preview past the window's edge; nothing before it moves.
            let edgeBeforeRight = frame(last.view).maxX
            last.resizeHandle.begin?()
            for step in stride(from: 10, through: 600, by: 10) {
                last.resizeHandle.drag?(CGFloat(step), false, false)
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                let edge = frame(last.view).maxX
                #expect(abs(edge - (edgeBeforeRight + CGFloat(step))) <= 0.5, "dragged \(step) right: the divider is at \(edge)")
                #expect(abs(frame(first.view).minX - firstAtStart) <= 0.5, "dragged \(step) right: the first column moved to \(frame(first.view).minX) from \(firstAtStart)")
            }
            last.resizeHandle.drag?(600, false, true)
            await HiddenWindows.settle(1)
            try check("dragged right")
            try HiddenWindows.saveSnapshot(window, named: "divider-right")

            // Where the columns start beside the sidebar, after what can change the sidebar's room: the
            // sidebar made narrower and wider, hidden and shown, another view and back, the window narrower.
            func columnsStart(_ step: String) async throws {
                await HiddenWindows.settle(0.6)
                window.contentView?.layoutSubtreeIfNeeded()
                let strip = try #require(controller.content as? ColumnStripViewController)
                let sidebarView = controller.sidebar.viewController.view
                let sidebarEdge = controller.sidebarItem.isCollapsed ? 0 : frame(sidebarView).maxX
                let stripFrame = frame(strip.view)
                let first = frame(try #require(strip.panes.first).view)
                let clip = strip.scrollView.contentView.bounds
                report.append("\(step): sidebar ends \(sidebarEdge), strip \(stripFrame.minX)..\(stripFrame.maxX), safe area left \(strip.view.safeAreaInsets.left), inset \(strip.scrollView.contentInsets.left), clip from \(clip.minX), first column at \(first.minX)")
                let widths = strip.panes.map(\.width).reduce(0, +)
                if widths <= window.frame.width - sidebarEdge - PreviewMetrics.leastWidth {
                    #expect(abs(first.minX - sidebarEdge) <= 1, "\(step): the first column starts at \(first.minX), the sidebar ends at \(sidebarEdge)")
                }
            }
            try await columnsStart("after the drags")
            let splitView = try #require(controller.window?.contentViewController as? NSSplitViewController).splitView
            splitView.setPosition(220, ofDividerAt: 0)
            try await columnsStart("sidebar 220")
            splitView.setPosition(130, ofDividerAt: 0)
            try await columnsStart("sidebar 130")
            controller.sidebarItem.isCollapsed = true
            try await columnsStart("sidebar hidden")
            controller.sidebarItem.isCollapsed = false
            try await columnsStart("sidebar shown")
            controller.setViewStyle(.list)
            _ = await HiddenWindows.waitUntil(10) { controller.content.summary.state == .loaded }
            controller.setViewStyle(.column)
            _ = await HiddenWindows.waitUntil(10) { controller.content.summary.state == .loaded }
            try await columnsStart("list and back")
            window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 1500, height: 700)), display: true)
            try await columnsStart("window 1500")
            try HiddenWindows.saveSnapshot(window, named: "divider-sidebar")

            if let dir = ProcessInfo.processInfo.environment["EXPLORER_SNAPSHOT_DIR"], !dir.isEmpty {
                try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                try report.joined(separator: "\n").write(toFile: dir + "/divider-report.txt", atomically: true, encoding: .utf8)
            }
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }
    }
}
