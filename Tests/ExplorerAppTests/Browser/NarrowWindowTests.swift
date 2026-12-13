import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// A window 814 points wide in column view with a preview once lost its sidebar (and Back and Forward became
/// one button whose menu was a small grey square), and then showed its first column scrolled under the
/// sidebar although there was room for it. A window of that width, made that narrow from a wide one or opened
/// at that size, keeps its sidebar, its Back and Forward buttons and its first column in view.
extension UITests {
    @Suite struct NarrowWindowTests {
        /// A semantic search that exists: the toolbar then has its button, as the real app's has.
        private nonisolated final class QuietSemanticSearch: SemanticSearching, @unchecked Sendable {
            let folders: [URL] = []
            func status() async -> SemanticIndexStatus { SemanticIndexStatus() }
            func build(fresh: Bool, onProgress: @escaping @Sendable (SemanticIndexStatus) -> Void) async -> SemanticIndexStatus {
                SemanticIndexStatus()
            }
            func search(_ query: String, limit: Int, within folders: [URL]?) async -> [SemanticMatch] { [] }
        }

        private func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }

        /// What the window looks like in numbers: the sidebar, the toolbar's start, the columns.
        private func facts(_ controller: BrowserWindowController, _ strip: ColumnStripViewController) -> String {
            let window = controller.window
            window?.contentView?.layoutSubtreeIfNeeded()
            let sidebar = frame(controller.sidebar.viewController.view)
            let first = strip.panes.first.map { frame($0.view) } ?? .zero
            let preview = strip.preview.map { frame($0.viewController.view) } ?? .zero
            let address = frame(controller.addressBar.view)
            let shown = window?.toolbar?.visibleItems?.map(\.itemIdentifier.rawValue.suffixAfterExplorer) ?? []
            let navigation = controller.toolbarController.navigationGroup
            let navigationView = navigation?.subitems.first?.view.map { frame($0) }
            return """
            window \(Int(window?.frame.width ?? 0)) x \(Int(window?.frame.height ?? 0)); sidebar collapsed \(controller.sidebarItem.isCollapsed), \
            frame \(Int(sidebar.minX))..\(Int(sidebar.maxX)); setting showsSidebar \(controller.services.settings.current.showsSidebar); \
            address bar \(Int(address.minX))..\(Int(address.maxX)); toolbar shows \(shown); navigation \(String(describing: navigation?.controlRepresentation.rawValue)) \
            first subitem view \(String(describing: navigationView)); strip safe left \(Int(strip.view.safeAreaInsets.left)), inset left \
            \(Int(strip.scrollView.contentInsets.left)), clip origin \(strip.scrollView.contentView.bounds.minX), first column \(Int(first.minX))..\(Int(first.maxX)), \
            preview \(Int(preview.minX))..\(Int(preview.maxX)), bar \(strip.scrollView.hasHorizontalScroller)
            """
        }

        @Test(.enabled(if: HiddenWindows.picturesPossible))
        func aWindowMadeNarrowKeepsItsSidebarItsButtonsAndItsFirstColumnInView() async throws {
            defer { HiddenWindows.closeAll() }
            var settings = BrowserSettings(finder: FinderPreferences.load())
            settings.viewStyle = .column
            settings.columnShowsPreview = true
            settings.showsPreviewPane = false
            settings.showsSidebar = true
            settings.sidebarWidth = 150
            settings.columnWidth = 245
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
            world.services.semanticSearch = QuietSemanticSearch()
            world.services.components = LiveComponents(sidebarContent: sidebar, volumes: volumes)

            // One column and its preview: a folder of the sidebar, and something in it that is no folder.
            let folder = URL(fileURLWithPath: "/System/Applications", isDirectory: true)
            let names = ["Calculator.app", "TextEdit.app", "Chess.app"]
            let found = names.map { folder.appendingPathComponent($0) }.first { FileManager.default.fileExists(atPath: $0.path) }
            let picture = try #require(found)
            var report: [String] = []

            // A wide window made narrow.
            let controller = BrowserWindowController(services: world.services, location: .folder(folder))
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .belowDesktop, size: NSSize(width: 1500, height: 700))
            let strip = try #require(controller.content as? ColumnStripViewController)
            #expect(await HiddenWindows.waitUntil(15) { strip.summary.state == .loaded })
            strip.select([picture])
            #expect(await HiddenWindows.waitUntil(10) { strip.previewedItem?.url == picture })
            report.append("columns: \(strip.panes.count)")
            await HiddenWindows.settle(1)
            report.append("wide: " + facts(controller, strip))
            try HiddenWindows.saveSnapshot(window, named: "narrow-1-wide")
            // Narrower step by step, as a hand drags the window's edge.
            for width in stride(from: 1400, through: 814, by: -40) + [814] {
                window.setFrame(NSRect(x: window.frame.minX, y: window.frame.minY, width: CGFloat(width), height: 471), display: true)
                await HiddenWindows.settle(0.05)
            }
            await HiddenWindows.settle(1)
            report.append("made narrow: " + facts(controller, strip))
            try HiddenWindows.saveSnapshot(window, named: "narrow-2-made-narrow")
            // The sidebar hidden and shown again, as View > Hide Sidebar does.
            controller.split.toggleSidebar(nil)
            await HiddenWindows.settle(1)
            report.append("sidebar hidden: " + facts(controller, strip))
            try HiddenWindows.saveSnapshot(window, named: "narrow-3-sidebar-hidden")
            controller.split.toggleSidebar(nil)
            await HiddenWindows.settle(1.5)
            report.append("sidebar shown again: " + facts(controller, strip))
            try HiddenWindows.saveSnapshot(window, named: "narrow-4-sidebar-shown-again")
            // Closed and opened as a drag of its edge closes it (the item itself, with its slide).
            controller.sidebarItem.animator().isCollapsed = true
            await HiddenWindows.settle(1.5)
            report.append("sidebar slid shut: " + facts(controller, strip))
            controller.sidebarItem.animator().isCollapsed = false
            for step in 1...12 {
                await HiddenWindows.settle(0.05)
                report.append("  sliding open \(step): safe left \(strip.view.safeAreaInsets.left), inset \(strip.scrollView.contentInsets.left), clip origin \(strip.scrollView.contentView.bounds.minX)")
            }
            await HiddenWindows.settle(1.5)
            report.append("sidebar slid open: " + facts(controller, strip))
            try HiddenWindows.saveSnapshot(window, named: "narrow-4b-sidebar-slid-open")

            // A window opened at that size.
            let other = BrowserWindowController(services: world.services, location: .folder(folder))
            let otherWindow = try #require(other.window as? ExplorerWindow)
            try HiddenWindows.show(otherWindow, .belowDesktop, size: NSSize(width: 814, height: 471))
            let otherStrip = try #require(other.content as? ColumnStripViewController)
            #expect(await HiddenWindows.waitUntil(15) { otherStrip.summary.state == .loaded })
            otherStrip.select([picture])
            #expect(await HiddenWindows.waitUntil(10) { otherStrip.previewedItem?.url == picture })
            await HiddenWindows.settle(1)
            report.append("opened narrow: " + facts(other, otherStrip))
            try HiddenWindows.saveSnapshot(otherWindow, named: "narrow-5-opened-narrow")

            if let dir = ProcessInfo.processInfo.environment["EXPLORER_SNAPSHOT_DIR"], !dir.isEmpty {
                try report.joined(separator: "\n\n").write(toFile: dir + "/narrow-window-report.txt", atomically: true, encoding: .utf8)
            }

            // What must hold, in the window made narrow and in the one opened narrow.
            for (name, each, columns) in [("made narrow", controller, strip), ("opened narrow", other, otherStrip)] {
                each.window?.contentView?.layoutSubtreeIfNeeded()
                #expect(!each.sidebarItem.isCollapsed, "\(name): the sidebar is hidden")
                let sidebarEnd = frame(each.sidebar.viewController.view).maxX
                let first = try #require(columns.panes.first)
                let widths = columns.panes.map(\.width).reduce(0, +)
                let windowWidth = each.window?.frame.width ?? 0
                if widths + PreviewMetrics.leastWidth <= windowWidth - sidebarEnd + 0.5 {
                    // Room for every column and the preview: none is under the sidebar.
                    #expect(abs(frame(first.view).minX - sidebarEnd) <= 1.5, "\(name): the first column starts at \(frame(first.view).minX), the sidebar ends at \(sidebarEnd)")
                } else if let preview = columns.preview {
                    // Too little: the strip shows its end, the preview whole at the window's edge.
                    #expect(abs(frame(preview.viewController.view).maxX - windowWidth) <= 1.5, "\(name): the preview ends at \(frame(preview.viewController.view).maxX)")
                }
                // Back and Forward are two buttons, and the path's strip runs along the window's foot from
                // the sidebar's edge to the window's.
                #expect(each.toolbarController.navigationGroup?.controlRepresentation == .expanded, "\(name): Back and Forward are one button")
                #expect(each.pathIsAtBottom)
                let strip = frame(each.addressBar.view)
                #expect(abs(strip.minX - sidebarEnd) <= 1.5 && abs(strip.maxX - windowWidth) <= 1.5 && abs(strip.minY) <= 0.5,
                        "\(name): the path's strip is at \(strip), the sidebar ends at \(sidebarEnd)")
                let shown = each.window?.toolbar?.visibleItems?.map(\.itemIdentifier) ?? []
                #expect(shown.contains(BrowserToolbarController.navigation) && shown.contains(BrowserToolbarController.search)
                        && shown.contains(BrowserToolbarController.semanticSearch), "\(name): the toolbar shows \(shown.map(\.rawValue))")
            }
            controller.window?.close()
            other.window?.close()
        }

        /// How many pixels of the top `points` of two pictures of the window differ (by more than a little).
        private func difference(_ a: Data, _ b: Data, top points: CGFloat, windowWidth: CGFloat) -> (differing: Int, of: Int, where: String) {
            guard let first = NSBitmapImageRep(data: a), let second = NSBitmapImageRep(data: b), first.pixelsWide == second.pixelsWide,
                  first.pixelsHigh == second.pixelsHigh, let one = first.bitmapData, let two = second.bitmapData else { return (-1, 0, "") }
            let scale = max(1, Int((CGFloat(first.pixelsWide) / windowWidth).rounded()))
            let rows = min(first.pixelsHigh, Int(points) * scale)
            let samples = first.samplesPerPixel
            var differing = 0
            var minX = Int.max, maxX = -1, minY = Int.max, maxY = -1, most = 0
            for row in 0..<rows {
                for column in 0..<first.pixelsWide {
                    let at = row * first.bytesPerRow + column * samples
                    var gap = 0
                    for channel in 0..<min(3, samples) { gap = max(gap, abs(Int(one[at + channel]) - Int(two[at + channel]))) }
                    if gap > 6 {
                        differing += 1
                        most = max(most, gap)
                        minX = min(minX, column); maxX = max(maxX, column); minY = min(minY, row); maxY = max(maxY, row)
                    }
                }
            }
            let place = differing == 0 ? "" : " (points x \(minX / scale)..\(maxX / scale), y \(minY / scale)..\(maxY / scale); largest step \(most) of 255)"
            return (differing, rows * first.pixelsWide, place)
        }

        /// A thin line right across a picture, within a few points of `y` points from its top and right of
        /// `fromX`: a row of pixels at least 60 points long that is lighter (or darker) than the rows 3
        /// pixels above and below it. Nil when there is none; else where it is.
        private func hairline(in picture: Data, near y: CGFloat, fromX: CGFloat, windowWidth: CGFloat) -> String? {
            guard let rep = NSBitmapImageRep(data: picture), let data = rep.bitmapData else { return "the picture cannot be read" }
            let scale = max(1, Int((CGFloat(rep.pixelsWide) / windowWidth).rounded()))
            let samples = rep.samplesPerPixel
            func light(_ row: Int, _ column: Int) -> Int {
                let at = row * rep.bytesPerRow + column * samples
                return (Int(data[at]) + Int(data[at + 1]) + Int(data[at + 2])) / 3
            }
            let middle = Int(y) * scale
            for row in max(3, middle - 5 * scale)...min(rep.pixelsHigh - 4, middle + 5 * scale) {
                var run = 0
                var runStart = 0
                for column in (Int(fromX) * scale)..<(rep.pixelsWide - 10 * scale) {
                    let here = light(row, column)
                    let above = here - light(row - 3, column), below = here - light(row + 3, column)
                    if (above >= 5 && below >= 5) || (above <= -5 && below <= -5) {
                        if run == 0 { runStart = column }
                        run += 1
                        if run >= 60 * scale { return "a line \(row / scale) points from the top, from x \(runStart / scale)" }
                    } else {
                        run = 0
                    }
                }
            }
            return nil
        }

        /// The check for a thin line finds one that is there, and none in a plain picture.
        @Test func aThinLineAcrossAPictureIsFound() throws {
            func picture(line: Bool) throws -> Data {
                let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 120, bitsPerSample: 8, samplesPerPixel: 4,
                                                        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                let data = try #require(rep.bitmapData)
                for row in 0..<120 {
                    for column in 0..<400 {
                        let at = row * rep.bytesPerRow + column * 4
                        // A dark ground that gets lighter step by step lower down (a step is no line).
                        let ground: UInt8 = row < 70 ? 40 : 48
                        let value: UInt8 = line && row == 52 && (60..<330).contains(column) ? 62 : ground
                        data[at] = value; data[at + 1] = value; data[at + 2] = value; data[at + 3] = 255
                    }
                }
                return try #require(rep.representation(using: .png, properties: [:]))
            }
            #expect(hairline(in: try picture(line: true), near: 52, fromX: 10, windowWidth: 400) != nil)
            #expect(hairline(in: try picture(line: false), near: 52, fromX: 10, windowWidth: 400) == nil)
            #expect(hairline(in: try picture(line: false), near: 70, fromX: 10, windowWidth: 400) == nil)
        }

        /// The toolbar once flashed while the columns scrolled sideways. The toolbar is photographed while
        /// the strip of columns is scrolled sideways: step by step, by a mouse's wheel, and in one slide (as
        /// when a column opens). Nothing in it has anything to do with where the columns stand, so its pixels
        /// must stay as they are. (While the strip reached up behind the toolbar, the toolbar faded its
        /// buttons out and in during a slide: 35,000 to 67,000 of the 143,000 pixels changed, by up to 180 of
        /// 255.) The strip now starts under the toolbar, so the same pictures also say where the first row of
        /// a column stands and that no line is drawn along the toolbar (the system draws one along a scroll
        /// view that touches it).
        @Test(.enabled(if: HiddenWindows.picturesPossible))
        func theToolbarStaysAsItIsWhileTheColumnsScrollSideways() async throws {
            defer { HiddenWindows.closeAll() }
            var settings = BrowserSettings(finder: FinderPreferences.load())
            settings.viewStyle = .column
            settings.columnShowsPreview = true
            settings.showsPreviewPane = false
            settings.showsSidebar = true
            settings.sidebarWidth = 150
            settings.columnWidth = 245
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
            world.services.semanticSearch = QuietSemanticSearch()
            world.services.components = LiveComponents(sidebarContent: sidebar, volumes: volumes)

            // Four columns in a window too narrow for them: the strip scrolls sideways.
            let folder = URL(fileURLWithPath: "/System/Library/CoreServices", isDirectory: true)
            let controller = BrowserWindowController(services: world.services, location: .folder(folder))
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .belowDesktop, size: NSSize(width: 814, height: 471))
            let strip = try #require(controller.content as? ColumnStripViewController)
            #expect(await HiddenWindows.waitUntil(15) { strip.summary.state == .loaded })
            strip.select([folder.appendingPathComponent("DefaultBackground.jpg")])
            #expect(await HiddenWindows.waitUntil(10) { strip.previewedItem != nil })
            await HiddenWindows.settle(1.5)
            let clip = strip.scrollView.contentView
            let end = clip.bounds.minX
            let start = -strip.scrollView.contentInsets.left
            #expect(end > start + 100)
            var report: [String] = ["strip scrolls from \(start) to \(end); toolbar band: the top 44 points (under them the toolbar fades into the content)"]
            let first = try HiddenWindows.capturePNG(window)
            try HiddenWindows.saveSnapshot(window, named: "toolbar-scroll-0-at-end")
            var worst = 0
            func compare(_ label: String) throws {
                let picture = try HiddenWindows.capturePNG(window)
                let found = difference(first, picture, top: 44, windowWidth: window.frame.width)
                worst = max(worst, found.differing)
                report.append("\(label), strip at \(Int(clip.bounds.minX)): \(found.differing) of \(found.of) pixels of the toolbar differ from the first picture\(found.where)")
            }
            func slide(to x: CGFloat, _ label: String) throws {
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = 1.2
                    clip.animator().setBoundsOrigin(NSPoint(x: x, y: clip.bounds.minY))
                }, completionHandler: nil)
                for frame in 0..<5 { try compare("\(label), picture \(frame)") }
                HiddenWindows.pump(0.5)
            }
            // Step by step towards the start and back.
            let steps = stride(from: end, through: start, by: -((end - start) / 6)).map { $0 } + [start, (start + end) / 2, end]
            for (index, x) in steps.enumerated() {
                clip.scroll(to: NSPoint(x: x, y: clip.bounds.minY))
                strip.scrollView.reflectScrolledClipView(clip)
                window.displayIfNeeded()
                try compare("step \(index)")
            }
            // A mouse's wheel turned sideways (its events count lines): the scroll view slides to each place.
            for index in 0..<8 {
                if let made = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 0, wheel2: 3, wheel3: 0),
                   let event = NSEvent(cgEvent: made) {
                    strip.scrollView.scrollWheel(with: event)
                }
                try compare("wheel \(index)")
            }
            HiddenWindows.pump(0.6)
            // In one slide, photographed while it moves: to the start, and back to the end.
            try slide(to: start, "sliding to the start")
            try HiddenWindows.saveSnapshot(window, named: "toolbar-scroll-1-at-start")
            let atStart = try HiddenWindows.capturePNG(window)
            // At the strip's start, the first column's first row is all in view, 6 points under the
            // toolbar as Finder's is (with the strip cut off at the toolbar instead of starting under it,
            // the first rows were behind the toolbar).
            let toolbarEdge = window.contentLayoutRect.maxY
            let firstPane = try #require(strip.panes.first)
            #expect(firstPane.table.numberOfRows > 0)
            let firstRow = firstPane.table.convert(firstPane.table.rect(ofRow: 0), to: nil)
            #expect(abs((toolbarEdge - firstRow.maxY) - 6) <= 0.5, "the first row starts \(toolbarEdge - firstRow.maxY) points under the toolbar")
            report.append("the first row of the first column starts \(toolbarEdge - firstRow.maxY) points under the toolbar")
            try slide(to: end, "sliding back to the end")
            if let dir = ProcessInfo.processInfo.environment["EXPLORER_SNAPSHOT_DIR"], !dir.isEmpty {
                try report.joined(separator: "\n").write(toFile: dir + "/toolbar-scroll-report.txt", atomically: true, encoding: .utf8)
            }
            #expect(worst <= 40, "the toolbar changed while the columns were scrolled sideways: up to \(worst) pixels")
            // No line is drawn along the toolbar over the columns: with the strip at its end (columns
            // scrolled down), at its start, and with the last column at its top.
            let underToolbar = window.frame.height - toolbarEdge
            let sidebarEnd = strip.view.safeAreaInsets.left
            #expect(hairline(in: first, near: underToolbar, fromX: sidebarEnd + 4, windowWidth: window.frame.width) == nil)
            #expect(hairline(in: atStart, near: underToolbar, fromX: sidebarEnd + 4, windowWidth: window.frame.width) == nil)
            if let last = strip.panes.last {
                last.scrollView.contentView.scroll(to: .zero)
                last.scrollView.reflectScrolledClipView(last.scrollView.contentView)
                HiddenWindows.pump(0.3)
                try HiddenWindows.saveSnapshot(window, named: "toolbar-scroll-2-column-at-top")
                let atTop = try HiddenWindows.capturePNG(window)
                #expect(hairline(in: atTop, near: underToolbar, fromX: sidebarEnd + 4, windowWidth: window.frame.width) == nil)
                // A long column at its top starts its rows where a short one does.
                let row = last.table.convert(last.table.rect(ofRow: 0), to: nil)
                #expect(abs((toolbarEdge - row.maxY) - 6) <= 0.5, "a long column's first row starts \(toolbarEdge - row.maxY) points under the toolbar")
            }
            controller.window?.close()
        }
    }
}

private extension String {
    /// "ExplorerSearch" as "Search": shorter lines in the report.
    var suffixAfterExplorer: String { hasPrefix("Explorer") ? String(dropFirst("Explorer".count)) : self }
}
