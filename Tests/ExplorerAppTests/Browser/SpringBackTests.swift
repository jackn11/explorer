import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

/// A place a drag sprang open in a window: left again when the drag ends without a drop in the window, kept
/// when the drag is dropped there, as Finder does (`SpringBack`). The parts are stubs; nothing is dragged.
extension UITests {
    @Suite struct SpringBackTests {
        private func place(_ path: String) -> Location { folderPlace(path) }

        /// The place by itself, with a pointer, a button and a clock of the test's own.
        private final class Rig {
            let spring = SpringBack()
            var pointer = NSPoint(x: 50, y: 50)
            var buttonDown = true
            var time: TimeInterval = 100
            var wentBack: [Location] = []

            init() {
                spring.pointer = { [unowned self] in self.pointer }
                spring.buttonIsDown = { [unowned self] in self.buttonDown }
                spring.now = { [unowned self] in self.time }
                spring.windowFrame = { NSRect(x: 0, y: 0, width: 100, height: 100) }
                spring.goBack = { [unowned self] in self.wentBack.append($0) }
            }
        }

        /// Cancelled, or dropped somewhere else: back to where the window was, once, and not from inside the
        /// call that says so (a view makes it from inside the system's end of the drag): at the next look.
        @Test func aDragThatEndsWithoutADropHereTakesTheWindowBack() {
            let rig = Rig()
            rig.spring.willSpring(from: place("/fixtures/a"))
            #expect(rig.spring.origin == place("/fixtures/a"))
            rig.spring.look()
            #expect(rig.wentBack.isEmpty)
            rig.spring.ended()
            #expect(rig.wentBack.isEmpty)
            #expect(rig.spring.origin == place("/fixtures/a"))
            rig.spring.look()
            #expect(rig.wentBack == [place("/fixtures/a")])
            #expect(rig.spring.origin == nil)
            // Told again (a drop is concluded and a drag ends): nothing more.
            rig.spring.ended()
            rig.spring.look()
            #expect(rig.wentBack.count == 1)
        }

        /// A view says the drag is over before the one that took the drop says so: the window stays.
        @Test func aDropSaidRightAfterTheEndKeepsTheSprungPlace() {
            let rig = Rig()
            rig.spring.willSpring(from: place("/fixtures/a"))
            rig.spring.ended()
            rig.spring.dropped()
            rig.spring.look()
            #expect(rig.wentBack.isEmpty)
            #expect(rig.spring.origin == nil)
        }

        /// Dropped in the window: it stays where the drag took it, whatever is said afterwards.
        @Test func aDropInTheWindowKeepsTheSprungPlace() {
            let rig = Rig()
            rig.spring.willSpring(from: place("/fixtures/a"))
            rig.spring.dropped()
            rig.spring.ended()
            rig.buttonDown = false
            rig.time += 5
            rig.spring.look()
            #expect(rig.wentBack.isEmpty)
            #expect(rig.spring.origin == nil)
        }

        /// Carried out of the window: back at once, while the drag is still held.
        @Test func aDragCarriedOutOfTheWindowTakesItBackAtOnce() {
            let rig = Rig()
            rig.spring.willSpring(from: place("/fixtures/a"))
            rig.pointer = NSPoint(x: 99, y: 50)
            rig.spring.look()
            #expect(rig.wentBack.isEmpty)
            rig.pointer = NSPoint(x: 140, y: 50)
            rig.spring.look()
            #expect(rig.wentBack == [place("/fixtures/a")])
            // The drag ends later, wherever it is: nothing more.
            rig.spring.ended()
            #expect(rig.wentBack.count == 1)
        }

        /// A second place sprung open by the same drag: the window goes back to where it was before the first.
        @Test func aSecondSpringOfTheSameDragKeepsTheFirstPlaceToGoBackTo() {
            let rig = Rig()
            rig.spring.willSpring(from: place("/fixtures/a"))
            rig.spring.willSpring(from: place("/fixtures/b"))
            rig.spring.ended()
            rig.spring.look()
            #expect(rig.wentBack == [place("/fixtures/a")])
        }

        /// The button let go and no view said the drag was over: after a moment it is taken to be over. A
        /// button that is down again in between (another drag has begun) starts the moment anew.
        @Test func aDragNobodyReportedIsOverOnceTheButtonHasBeenUpForAMoment() {
            let rig = Rig()
            rig.spring.willSpring(from: place("/fixtures/a"))
            rig.buttonDown = false
            rig.spring.look()
            rig.time += SpringBack.patience - 0.1
            rig.spring.look()
            #expect(rig.wentBack.isEmpty)
            rig.buttonDown = true
            rig.spring.look()
            rig.buttonDown = false
            rig.time += 0.2
            rig.spring.look()
            #expect(rig.wentBack.isEmpty)
            rig.time += SpringBack.patience
            rig.spring.look()
            #expect(rig.wentBack == [place("/fixtures/a")])
        }

        /// A folder a list opened in place under the drag is closed again by the same rule: when the drag ends
        /// without a drop in the window or is carried out of it, the last one opened first, before the window
        /// goes back; not when the drag is dropped in the window.
        @Test func whatAViewOpenedInPlaceIsClosedAgainWhenTheDragEndsWithoutADropHere() {
            let rig = Rig()
            var closed: [String] = []
            rig.spring.sprang(undo: { closed.append("first") })
            rig.spring.sprang(undo: { closed.append("second") })
            #expect(rig.spring.isWaiting && rig.spring.origin == nil)
            rig.spring.look()
            #expect(closed.isEmpty)
            rig.spring.ended()
            #expect(closed.isEmpty)
            rig.spring.look()
            #expect(closed == ["second", "first"])
            #expect(rig.wentBack.isEmpty && !rig.spring.isWaiting)
            rig.spring.look()
            #expect(closed.count == 2)

            // Dropped in the window: it stays open.
            closed = []
            rig.spring.sprang(undo: { closed.append("kept") })
            rig.spring.dropped()
            rig.spring.ended()
            rig.spring.look()
            #expect(closed.isEmpty)

            // Carried out of the window, with a place sprung open too: closed, then the window goes back.
            rig.spring.sprang(undo: { closed.append("list") })
            rig.spring.willSpring(from: place("/fixtures/a"))
            rig.pointer = NSPoint(x: 500, y: 50)
            rig.spring.look()
            #expect(closed == ["list"])
            #expect(rig.wentBack == [place("/fixtures/a")])
        }

        /// In a window: what a list opened in place is closed when the drag is cancelled, kept when it is
        /// dropped in the window.
        @Test func aWindowClosesWhatAListOpenedInPlaceWhenTheDragIsCancelled() {
            let world = TestWorld()
            let (controller, files) = makeBrowser(world)
            var closed = 0
            controller.content(files, dragSprangOpenInPlace: { closed += 1 })
            controller.content(files, dragEndedWithDrop: false)
            #expect(closed == 0)
            controller.springBack.look()
            #expect(closed == 1)
            #expect(controller.location == place("/fixtures/a"))
            #expect(controller.history.backList.isEmpty)

            controller.content(files, dragSprangOpenInPlace: { closed += 1 })
            controller.content(files, drop: [], into: URL(fileURLWithPath: "/fixtures/a/inner", isDirectory: true), action: .move)
            controller.content(files, dragEndedWithDrop: false)
            controller.springBack.look()
            #expect(closed == 1)
        }

        /// In a window: a place sprung open from the sidebar is shown; cancelled, the window is back where it
        /// was in a step of its own, so that Back leads to the place that had sprung open, as in Finder.
        @Test func aWindowGoesBackWhenADragThatSprangAPlaceOpenFromTheSidebarIsCancelled() {
            let world = TestWorld()
            let (controller, files) = makeBrowser(world)
            let sidebar = world.components.sidebars[0]
            controller.sidebar(sidebar, dragSprangOpen: place("/fixtures/b"))
            #expect(controller.location == place("/fixtures/b"))
            #expect(files.shown.last?.location == place("/fixtures/b"))
            controller.sidebar(sidebar, dragEndedWithDrop: false)
            #expect(controller.location == place("/fixtures/b"))
            controller.springBack.look()
            #expect(controller.location == place("/fixtures/a"))
            #expect(files.shown.last?.location == place("/fixtures/a"))
            #expect(controller.history.backList.map(\.location) == [place("/fixtures/b"), place("/fixtures/a")])
            #expect(!controller.history.canGoForward)
            // Nothing is sprung any more: the end of another drag changes nothing.
            controller.sidebar(sidebar, dragEndedWithDrop: false)
            controller.springBack.look()
            #expect(controller.location == place("/fixtures/a"))
            #expect(controller.history.backList.count == 2)
        }

        /// Dropped in the window (on the sidebar, in the file view, on a step of the path): the window stays.
        @Test func aWindowStaysWhenTheDragIsDroppedInIt() {
            let world = TestWorld()
            // On the sidebar.
            let (first, _) = makeBrowser(world)
            first.sidebar(world.components.sidebars[0], dragSprangOpen: place("/fixtures/b"))
            first.sidebar(world.components.sidebars[0], dragEndedWithDrop: true)
            first.sidebar(world.components.sidebars[0], dragEndedWithDrop: false)
            first.springBack.look()
            #expect(first.location == place("/fixtures/b"))
            // In the file view: the drop is carried out (here of no files), then every view says the drag is over.
            let (second, files) = makeBrowser(world)
            second.sidebar(world.components.sidebars[1], dragSprangOpen: place("/fixtures/b"))
            second.content(files, drop: [], into: URL(fileURLWithPath: "/fixtures/b", isDirectory: true), action: .move)
            second.sidebar(world.components.sidebars[1], dragEndedWithDrop: false)
            second.content(files, dragEndedWithDrop: false)
            second.springBack.look()
            #expect(second.location == place("/fixtures/b"))
            // Files another app has promised: taken at once, written later.
            let (third, promised) = makeBrowser(world)
            third.sidebar(world.components.sidebars[2], dragSprangOpen: place("/fixtures/b"))
            third.content(promised, dragEndedWithDrop: true)
            third.sidebar(world.components.sidebars[2], dragEndedWithDrop: false)
            third.springBack.look()
            #expect(third.location == place("/fixtures/b"))
        }

        /// The place already shown springs nothing: there is nowhere to go back to.
        @Test func aDragRestingOnThePlaceShownSpringsNothing() {
            let world = TestWorld()
            let (controller, files) = makeBrowser(world)
            let shown = files.shown.count
            controller.sidebar(world.components.sidebars[0], dragSprangOpen: place("/fixtures/a"))
            #expect(controller.springBack.origin == nil)
            #expect(files.shown.count == shown)
        }

        /// Carried out of the window while a place is sprung open: the window is back at once.
        @Test func aWindowGoesBackWhenTheDragLeavesIt() {
            let world = TestWorld()
            let (controller, _) = makeBrowser(world)
            controller.springBack.windowFrame = { NSRect(x: 0, y: 0, width: 100, height: 100) }
            controller.springBack.buttonIsDown = { true }
            var pointer = NSPoint(x: 10, y: 10)
            controller.springBack.pointer = { pointer }
            controller.sidebar(world.components.sidebars[0], dragSprangOpen: place("/fixtures/b"))
            controller.springBack.look()
            #expect(controller.location == place("/fixtures/b"))
            pointer = NSPoint(x: 300, y: 10)
            controller.springBack.look()
            #expect(controller.location == place("/fixtures/a"))
        }

        /// A folder a drag sprang open in the file view: the same, back when the drag is cancelled.
        @Test func aWindowGoesBackWhenADragThatSprangAFolderOpenInTheFileViewIsCancelled() {
            let world = TestWorld()
            let (controller, files) = makeBrowser(world)
            let folder = FileItem.fixture("/fixtures/a/inner", isDirectory: true)
            controller.content(files, dragSprangOpen: folder)
            #expect(controller.location == place("/fixtures/a/inner"))
            controller.content(files, dragEndedWithDrop: false)
            controller.springBack.look()
            #expect(controller.location == place("/fixtures/a"))
        }
    }
}
