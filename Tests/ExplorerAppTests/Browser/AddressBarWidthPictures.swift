import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// The address bar as the window gets wider and narrower.
///
/// A real Explorer window on a sealed system folder with a long path, behind the wallpaper, taken through
/// a row of widths from the widest a display allows down to the window's minimum. For each width the top of
/// the window is photographed and the toolbar measured. The strips are stacked into one picture, widest at
/// the top, for looking at; the measurements are checked here.
extension UITests {
    @Suite struct AddressBarWidthPictures {
        static let folder = "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources"
        static let widths: [CGFloat] = [1600, 1400, 1250, 1100, 980, 900, 840, 780, 720, 660, 620, BrowserWindowController.minimumWidth]
        /// How much of the top of the window each strip shows, in points.
        static let stripHeight: CGFloat = 64

        private func rounded(_ value: CGFloat) -> Double { (Double(value) * 10).rounded() / 10 }

        /// The frames of the address bar's toolbar item and of the other items beside it, in the window.
        private func itemFrames(around bar: NSView) -> (own: NSRect, others: [NSRect], chain: [String]) {
            var view: NSView = bar
            var chain: [String] = []
            let barWidth = bar.bounds.width
            while let parent = view.superview {
                chain.append("\(type(of: parent)):\(parent.subviews.count)")
                let siblings = parent.subviews.filter { !$0.isHidden && $0.frame.width > 1 && $0.alphaValue > 0 }
                if siblings.count >= 3, parent.bounds.width >= barWidth + 150 {
                    return (view.convert(view.bounds, to: nil), siblings.filter { $0 !== view }.map { $0.convert($0.bounds, to: nil) }, chain)
                }
                view = parent
            }
            return (bar.convert(bar.bounds, to: nil), [], chain)
        }

        /// The toolbar as the window slides from wide to its least width and back, every 20 points: Back and
        /// Forward and the address bar never leave, the bar is never narrower than its minimum, and where it
        /// is the last thing before the » button the empty stretch after it stays small.
        ///
        /// What was measured for other ways of sizing the bar: a wish for more width at a priority of 250 or
        /// more makes the toolbar put every other item behind »; once anything is behind », the toolbar gives
        /// each item its least width and leaves what is over as an empty stretch before », whatever the bar
        /// asks for.
        @Test(.enabled(if: HiddenWindows.picturesPossible))
        func theToolbarAsTheWindowSlides() async throws {
            defer { HiddenWindows.closeAll() }
            let finder = FinderPreferences.load()
            let world = TestWorld(settings: BrowserSettings(finder: finder).withTheBarInTheToolbar)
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
            let controller = BrowserWindowController(services: world.services, location: .folder(URL(fileURLWithPath: Self.folder, isDirectory: true)))
            let window = try #require(controller.window as? ExplorerWindow)
            let bar = controller.addressBar.view
            let toolbar = try #require(window.toolbar)
            try HiddenWindows.show(window, .belowDesktop, size: NSSize(width: 1300, height: 420))
            #expect(await HiddenWindows.waitUntil(10) { !sidebar.snapshot.sections.isEmpty })
            #expect(await HiddenWindows.waitUntil(15) { controller.content.summary.state == .loaded })
            let top = window.frame.maxY, left = window.frame.minX
            var rows: [[Double]] = []
            let down = Array(stride(from: CGFloat(1300), through: BrowserWindowController.minimumWidth, by: -20))
            for width in down + down.reversed() {
                window.setFrame(NSRect(x: left, y: top - 420, width: width, height: 420), display: true)
                window.contentView?.layoutSubtreeIfNeeded()
                await HiddenWindows.settle(0.04)
                let frames = itemFrames(around: bar)
                let inWindow = bar.window === window
                let right = frames.others.filter { $0.minX >= frames.own.maxX - 1 }.map(\.minX).min() ?? window.frame.width
                let shown = toolbar.visibleItems?.map(\.itemIdentifier) ?? []
                rows.append([Double(width), inWindow ? rounded(frames.own.minX) : -1, inWindow ? rounded(frames.own.width) : -1,
                             inWindow ? rounded(right - frames.own.maxX) : -1, Double(shown.count),
                             shown.contains(BrowserToolbarController.navigation) ? 1 : 0])
                #expect(inWindow, "at \(Int(width)) the address bar is not in the window")
                #expect(shown.contains(BrowserToolbarController.navigation), "at \(Int(width)) Back and Forward are gone")
                #expect(frames.own.width >= BrowserToolbarController.addressMinimumWidth - 0.5, "at \(Int(width)) the address bar is \(frames.own.width) wide")
                #expect(right - frames.own.maxX <= 70, "at \(Int(width)) there are \(right - frames.own.maxX) empty points after the address bar")
            }
            try HiddenWindows.checkNothingVisible()
            guard let dir = ProcessInfo.processInfo.environment["EXPLORER_SNAPSHOT_DIR"], !dir.isEmpty else { return }
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let all: [String: Any] = ["now": ["columns": ["window", "addressX", "addressWidth", "gapAfter", "visibleItems", "navigation"], "rows": rows]]
            let json = try JSONSerialization.data(withJSONObject: all, options: [.sortedKeys])
            try json.write(to: URL(fileURLWithPath: dir).appendingPathComponent("address-sweep.json"))
        }

        /// How far apart two pictures of the top of a window are: the mean difference of their colour values
        /// (0 to 255) over the strip. Two pictures of a toolbar at rest differ by next to nothing.
        private func difference(_ a: Data, _ b: Data, stripPoints: CGFloat, windowWidth: CGFloat) -> Double {
            guard let first = NSBitmapImageRep(data: a), let second = NSBitmapImageRep(data: b),
                  first.pixelsWide == second.pixelsWide, first.pixelsHigh == second.pixelsHigh,
                  let one = first.bitmapData, let two = second.bitmapData, first.bytesPerRow == second.bytesPerRow else { return -1 }
            let rows = min(first.pixelsHigh, Int(stripPoints * CGFloat(first.pixelsWide) / windowWidth))
            let count = rows * first.bytesPerRow
            var total = 0
            for index in 0..<count { total += abs(Int(one[index]) - Int(two[index])) }
            return count > 0 ? Double(total) / Double(count) : -1
        }

        @Test(.enabled(if: HiddenWindows.picturesPossible))
        func theAddressBarAtEveryWindowWidth() async throws {
            defer { HiddenWindows.closeAll() }
            let finder = FinderPreferences.load()
            let world = TestWorld(settings: BrowserSettings(finder: finder).withTheBarInTheToolbar)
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

            let controller = BrowserWindowController(services: world.services, location: .folder(URL(fileURLWithPath: Self.folder, isDirectory: true)))
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .belowDesktop, size: NSSize(width: Self.widths[0], height: 420))
            #expect(await HiddenWindows.waitUntil(10) { !sidebar.snapshot.sections.isEmpty })
            #expect(await HiddenWindows.waitUntil(15) { controller.content.summary.state == .loaded })
            let top = window.frame.maxY, left = window.frame.minX
            let bar = controller.addressBar.view
            let toolbar = try #require(window.toolbar)

            var strips: [(width: CGFloat, image: CGImage)] = []
            var facts: [[String: Any]] = []
            var widthsSeen: [CGFloat] = []
            for wanted in Self.widths {
                let width = min(wanted, (NSScreen.screens.first?.frame.width ?? wanted) - 80)
                window.setFrame(NSRect(x: left, y: top - 420, width: width, height: 420), display: true)
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                await HiddenWindows.settle(0.6)
                window.displayIfNeeded()
                try HiddenWindows.checkNothingVisible()

                let inWindow = bar.window == nil ? NSRect.zero : bar.convert(bar.bounds, to: nil)
                let shown = toolbar.visibleItems?.map(\.itemIdentifier.rawValue) ?? []
                let field = controller.addressBar.field
                let text = field.stringValue
                let textWidth = (text as NSString).size(withAttributes: [.font: field.font ?? .systemFont(ofSize: 13)]).width
                facts.append([
                    "window": rounded(window.frame.width), "address": [rounded(inWindow.minX), rounded(inWindow.width)],
                    "addressInWindow": bar.window === window, "field": rounded(field.frame.width), "textWidth": rounded(textWidth),
                    "visibleItems": shown,
                ])
                widthsSeen.append(window.frame.width)

                // Back and Forward and the address bar are there at every width the window can have; the bar
                // is never narrower than its minimum, and inside the window.
                #expect(shown.contains(BrowserToolbarController.navigation.rawValue), "at \(Int(window.frame.width)) Back and Forward are gone")
                #expect(bar.window === window, "at \(Int(window.frame.width)) the address bar is not in the window")
                #expect(inWindow.width >= BrowserToolbarController.addressMinimumWidth - 0.5, "at \(Int(window.frame.width)) the address bar is \(inWindow.width) wide")
                #expect(inWindow.minX >= 0 && inWindow.maxX <= window.frame.width + 0.5, "at \(Int(window.frame.width)) the address bar is at \(inWindow)")

                let data = try HiddenWindows.capturePNG(window)
                // The toolbar is at rest by now: a second later it looks the same. (With Back and Forward
                // ranked high its buttons were still fading out and in, which is why they are not.)
                if [1250, 1100, 900, 780].contains(Int(width)) {
                    await HiddenWindows.settle(1.0)
                    let later = try HiddenWindows.capturePNG(window)
                    let changed = difference(data, later, stripPoints: 52, windowWidth: width)
                    #expect(changed >= 0 && changed < 1, "at \(Int(width)) the toolbar was still changing 0.6 seconds after the window changed width (\(changed))")
                }
                if let rep = NSBitmapImageRep(data: data), let whole = rep.cgImage {
                    let scale = CGFloat(whole.width) / window.frame.width
                    if let strip = whole.cropping(to: CGRect(x: 0, y: 0, width: CGFloat(whole.width), height: Self.stripHeight * scale)) {
                        strips.append((window.frame.width, strip))
                    }
                }
            }

            // One picture of all the strips, each at one pixel per point, widest at the top.
            guard let dir = ProcessInfo.processInfo.environment["EXPLORER_SNAPSHOT_DIR"], !dir.isEmpty, !strips.isEmpty else { return }
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let gap: CGFloat = 8
            let sheetWidth = Int((strips.map(\.width).max() ?? 0).rounded(.up))
            let sheetHeight = Int(CGFloat(strips.count) * (Self.stripHeight + gap))
            for (name, factor) in [("address-widths", CGFloat(1)), ("address-widths-2x", CGFloat(2))] {
                guard let context = CGContext(data: nil, width: Int(CGFloat(sheetWidth) * factor), height: Int(CGFloat(sheetHeight) * factor), bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
                context.setFillColor(CGColor(gray: 0.5, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
                context.interpolationQuality = .high
                for (index, strip) in strips.enumerated() {
                    let y = CGFloat(sheetHeight) - CGFloat(index + 1) * (Self.stripHeight + gap) + gap
                    context.draw(strip.image, in: CGRect(x: 0, y: y * factor, width: strip.width * factor, height: Self.stripHeight * factor))
                }
                if let image = context.makeImage(), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                    try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
                }
            }
            let json = try JSONSerialization.data(withJSONObject: facts, options: [.prettyPrinted, .sortedKeys])
            try json.write(to: URL(fileURLWithPath: dir).appendingPathComponent("address-widths.json"))
        }
    }
}
