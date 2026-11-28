import AppKit
import ExplorerCore
import Quartz
import Testing
@testable import ExplorerApp

/// Quick Look for one window, on the world's recording panel: the system's panel is never created, so
/// nothing can appear. The panel's questions are asked the way the panel asks them, with no panel object.
extension UITests {
    @Suite struct QuickLookTests {
        /// The window the panel previews for: a selection, where its items are on screen, their icons,
        /// and the keys it was handed.
        private final class Source: QuickLookSource {
            var quickLookItems: [FileItem] = []
            var frames: [URL: NSRect] = [:]
            var icons: [URL: NSImage] = [:]
            var keys: [NSEvent] = []
            var usesKeys = true

            func quickLookFrame(for url: URL) -> NSRect? { frames[url] }
            func quickLookIcon(for url: URL) -> NSImage? { icons[url] }

            func quickLookHandleKey(_ event: NSEvent) -> Bool {
                keys.append(event)
                return usesKeys
            }
        }

        private struct Rig {
            let world: TestWorld
            let source: Source
            let quickLook: QuickLookCoordinator
            var panel: RecordingQuickLookPanel { world.quickLookPanel }
        }

        private let a = FileItem.fixture("/tmp/explorer-fixture/a.txt")
        private let b = FileItem.fixture("/tmp/explorer-fixture/b.png")
        private let c = FileItem.fixture("/tmp/explorer-fixture/c.pdf")
        private let d = FileItem.fixture("/tmp/explorer-fixture/d.mov")

        private func makeRig(selecting items: [FileItem]) -> Rig {
            let world = TestWorld()
            let source = Source()
            source.quickLookItems = items
            return Rig(world: world, source: source, quickLook: QuickLookCoordinator(source: source, services: world.services))
        }

        private func key(_ type: NSEvent.EventType, _ character: Int, keyCode: UInt16) throws -> NSEvent {
            let characters = String(try #require(UnicodeScalar(character)).description)
            return try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                 context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                                 isARepeat: false, keyCode: keyCode))
        }

        // MARK: Showing and hiding

        @Test func toggleShowsThePanelAndHidesItAgain() async throws {
            let rig = makeRig(selecting: [a])
            #expect(!rig.quickLook.isShowing)
            rig.quickLook.toggle()
            #expect(rig.panel.showCount == 1)
            #expect(rig.quickLook.isShowing)
            rig.quickLook.toggle()
            #expect(rig.panel.hideCount == 1)
            #expect(!rig.quickLook.isShowing)
            #expect(rig.panel.showCount == 1)
            try HiddenWindows.checkNothingVisible()
        }

        @Test func withNothingSelectedThereIsNothingToOpen() async throws {
            let rig = makeRig(selecting: [])
            #expect(!rig.quickLook.acceptsControl())
            rig.quickLook.toggle()
            #expect(rig.panel.showCount == 0)
            #expect(!rig.quickLook.isShowing)
            // Something is selected: now the window takes the panel.
            rig.source.quickLookItems = [b]
            #expect(rig.quickLook.acceptsControl())
            rig.quickLook.toggle()
            #expect(rig.panel.showCount == 1)
        }

        // MARK: Control of the panel

        @Test func beginningControlSetsTheControllerAndEndingClearsIt() async throws {
            let rig = makeRig(selecting: [a, b])
            #expect(rig.panel.controller == nil)
            rig.quickLook.beginControl()
            #expect(rig.panel.controller === rig.quickLook)
            #expect(rig.panel.controllerWasSet == 1)
            #expect(rig.quickLook.isControlling)
            rig.quickLook.endControl()
            #expect(rig.panel.controller == nil)
            #expect(rig.panel.controllerWasCleared == 1)
            #expect(!rig.quickLook.isControlling)
            // Ending twice does not clear a panel that may be another window's by then.
            rig.quickLook.endControl()
            #expect(rig.panel.controllerWasCleared == 1)
        }

        @Test func closingTheWindowLetsGoOfThePanelOnlyIfItIsThisWindows() async throws {
            let rig = makeRig(selecting: [a])
            // Not driving the panel: closing must not take it from whoever is.
            rig.quickLook.close()
            #expect(rig.panel.controllerWasCleared == 0)
            rig.quickLook.beginControl()
            rig.quickLook.close()
            #expect(rig.panel.controller == nil)
            #expect(rig.panel.controllerWasCleared == 1)
            #expect(rig.quickLook.numberOfPreviewItems(in: nil) == 0)
        }

        @Test func thePanelDoesNotKeepTheWindowsPartsAlive() async throws {
            let world = TestWorld()
            var source: Source? = Source()
            source?.quickLookItems = [a]
            weak let weakSource = source
            var quickLook: QuickLookCoordinator? = QuickLookCoordinator(source: try #require(source), services: world.services)
            weak let weakQuickLook = quickLook
            quickLook?.beginControl()
            // The coordinator holds its window weakly, and the panel holds the coordinator not at all.
            source = nil
            #expect(weakSource == nil)
            #expect(quickLook?.acceptsControl() == false)
            quickLook?.close()
            quickLook = nil
            #expect(weakQuickLook == nil)
            #expect(world.quickLookPanel.controller == nil)
        }

        // MARK: The items

        @Test func thePanelIsGivenTheSelectedItemsInOrder() async throws {
            let rig = makeRig(selecting: [c, a, b])
            rig.quickLook.beginControl()
            #expect(rig.quickLook.numberOfPreviewItems(in: nil) == 3)
            let urls = (0..<3).map { rig.quickLook.previewPanel(nil, previewItemAt: $0)?.previewItemURL }
            #expect(urls == [c.url, a.url, b.url])
            // An index the panel should never ask for gives nothing, not a crash.
            #expect(rig.quickLook.previewPanel(nil, previewItemAt: 3) == nil)
            #expect(rig.quickLook.previewPanel(nil, previewItemAt: -1) == nil)
        }

        @Test func aSelectionChangeReloadsAnOpenPanelAndKeepsItOnTheItemStillSelected() async throws {
            let rig = makeRig(selecting: [a, b, c])
            rig.quickLook.toggle()
            rig.quickLook.beginControl()
            // The panel is on the second item.
            rig.panel.currentIndex = 1
            rig.source.quickLookItems = [b, c, d]
            rig.quickLook.selectionDidChange()
            #expect(rig.panel.reloadCount == 1)
            #expect(rig.quickLook.numberOfPreviewItems(in: nil) == 3)
            #expect(rig.quickLook.previewPanel(nil, previewItemAt: 0)?.previewItemURL == b.url)
            // Still on the same file, which is now the first.
            #expect(rig.panel.currentIndex == 0)

            // The file it showed is no longer selected: the first one.
            rig.panel.currentIndex = 2
            rig.source.quickLookItems = [a, c]
            rig.quickLook.selectionDidChange()
            #expect(rig.panel.reloadCount == 2)
            #expect(rig.panel.currentIndex == 0)
            // The arrow keys moved the selection to one other file: that one.
            rig.source.quickLookItems = [d]
            rig.quickLook.selectionDidChange()
            #expect(rig.panel.reloadCount == 3)
            #expect(rig.panel.currentIndex == 0)
            #expect(rig.quickLook.previewPanel(nil, previewItemAt: 0)?.previewItemURL == d.url)
        }

        @Test func aSelectionChangeDoesNotTouchAPanelThatIsClosedOrAnotherWindows() async throws {
            let rig = makeRig(selecting: [a, b])
            // Another window drives the panel.
            rig.panel.show()
            rig.source.quickLookItems = [b]
            rig.quickLook.selectionDidChange()
            #expect(rig.panel.reloadCount == 0)
            // This window drives it, but it is closed: the next opening reads the selection afresh.
            rig.panel.hide()
            rig.quickLook.beginControl()
            rig.source.quickLookItems = [a]
            rig.quickLook.selectionDidChange()
            #expect(rig.panel.reloadCount == 0)
            #expect(rig.quickLook.numberOfPreviewItems(in: nil) == 1)
            #expect(rig.quickLook.previewPanel(nil, previewItemAt: 0)?.previewItemURL == a.url)
        }

        // MARK: Zoom

        @Test func thePanelZoomsOutOfTheItemsPlaceOnScreenWithItsIcon() async throws {
            let rig = makeRig(selecting: [a, b])
            rig.quickLook.beginControl()
            let frame = NSRect(x: 120, y: 340, width: 32, height: 32)
            let icon = NSImage(size: NSSize(width: 32, height: 32))
            rig.source.frames[a.url] = frame
            rig.source.icons[a.url] = icon

            #expect(rig.quickLook.previewPanel(nil, sourceFrameOnScreenFor: a.url as NSURL) == frame)
            var content = NSRect(x: 1, y: 2, width: 3, height: 4)
            let image = rig.quickLook.previewPanel(nil, transitionImageFor: a.url as NSURL, contentRect: &content)
            #expect(image as? NSImage === icon)
            #expect(content == NSRect(x: 0, y: 0, width: 32, height: 32))

            // An item that is not visible: no frame (the panel fades instead) and no picture.
            #expect(rig.quickLook.previewPanel(nil, sourceFrameOnScreenFor: b.url as NSURL) == .zero)
            var untouched = NSRect(x: 1, y: 2, width: 3, height: 4)
            #expect(rig.quickLook.previewPanel(nil, transitionImageFor: b.url as NSURL, contentRect: &untouched) == nil)
            #expect(untouched == NSRect(x: 1, y: 2, width: 3, height: 4))
            #expect(rig.quickLook.previewPanel(nil, sourceFrameOnScreenFor: nil) == .zero)
        }

        // MARK: Keys

        @Test func arrowKeysGoToTheFileViewAndNothingElseIsTaken() async throws {
            let rig = makeRig(selecting: [a, b])
            rig.quickLook.beginControl()
            let arrows: [(Int, UInt16)] = [(NSUpArrowFunctionKey, 126), (NSDownArrowFunctionKey, 125),
                                           (NSLeftArrowFunctionKey, 123), (NSRightArrowFunctionKey, 124)]
            for (index, arrow) in arrows.enumerated() {
                let event = try key(.keyDown, arrow.0, keyCode: arrow.1)
                #expect(rig.quickLook.previewPanel(nil, handle: event))
                #expect(rig.source.keys.count == index + 1)
                #expect(rig.source.keys.last === event)
            }
            // What the file view does not use is not claimed either.
            rig.source.usesKeys = false
            #expect(!rig.quickLook.previewPanel(nil, handle: try key(.keyDown, NSDownArrowFunctionKey, keyCode: 125)))
            #expect(rig.source.keys.count == 5)
            rig.source.usesKeys = true

            // Only key-down, and only the arrows: everything else stays the panel's.
            #expect(!rig.quickLook.previewPanel(nil, handle: try key(.keyUp, NSDownArrowFunctionKey, keyCode: 125)))
            #expect(!rig.quickLook.previewPanel(nil, handle: try key(.keyDown, 0x61, keyCode: 0)))
            #expect(!rig.quickLook.previewPanel(nil, handle: try key(.keyDown, 0x20, keyCode: 49)))
            #expect(!rig.quickLook.previewPanel(nil, handle: try key(.keyDown, 0x0D, keyCode: 36)))
            let mouse = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            #expect(!rig.quickLook.previewPanel(nil, handle: mouse))
            #expect(!rig.quickLook.previewPanel(nil, handle: nil))
            #expect(rig.source.keys.count == 5)
        }
    }
}
