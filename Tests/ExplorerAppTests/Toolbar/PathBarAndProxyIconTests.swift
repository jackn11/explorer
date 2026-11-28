import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

extension UITests {
    /// The path bar at the bottom of the window, and the folder icon at the left of the address bar.
    @Suite struct PathBarAndProxyIconTests {
        private final class Spy: AddressBarDelegate {
            var committed: [Paths.Destination] = []
            func addressBar(_ addressBar: AddressBarController, didCommit destination: Paths.Destination) { committed.append(destination) }
            func addressBarDidCancel(_ addressBar: AddressBarController) {}
        }

        private final class Silent: UserFeedback {
            func errorSound() {}
        }

        // MARK: Path bar

        @Test func thePathBarHasAStepForEveryFolderOnTheWay() {
            let steps = PathBarController.steps(to: URL(fileURLWithPath: "/Users/tester/Documents/Work", isDirectory: true))
            #expect(steps.map(\.title) == ["/", "Users", "tester", "Documents", "Work"])
            #expect(steps.map(\.url.path) == ["/", "/Users", "/Users/tester", "/Users/tester/Documents", "/Users/tester/Documents/Work"])
            // A folder on another volume starts at that volume, as in Finder.
            let other = PathBarController.steps(to: URL(fileURLWithPath: "/Volumes/Stick/Photos", isDirectory: true))
            #expect(other.map(\.title) == ["Stick", "Photos"])
            #expect(other.map(\.url.path) == ["/Volumes/Stick", "/Volumes/Stick/Photos"])
        }

        @Test func aClickOnAStepGoesThereExceptOnTheSelectedFileAtTheEnd() {
            let world = TestWorld()
            let bar = PathBarController(places: SystemPlaces(home: URL(fileURLWithPath: "/Users/tester", isDirectory: true)), icons: world.icons)
            var chosen: [URL] = []
            bar.onChoose = { chosen.append($0) }
            bar.show(URL(fileURLWithPath: "/Users/tester/Documents", isDirectory: true))
            #expect(bar.pathControl.pathItems.map(\.title).count == 4)
            bar.choose(componentAt: 1)
            #expect(chosen.map(\.path) == ["/Users"])
            bar.choose(componentAt: 3)
            #expect(chosen.map(\.path) == ["/Users", "/Users/tester/Documents"])

            // With a file selected the path ends at the file, which is shown already: a click does nothing.
            bar.show(URL(fileURLWithPath: "/Users/tester/Documents/a.txt"), lastIsFolder: false)
            #expect(bar.components.count == 5)
            bar.choose(componentAt: 4)
            #expect(chosen.count == 2)
            bar.choose(componentAt: 2)
            #expect(chosen.last?.path == "/Users/tester")

            // A place that is not a folder empties the bar.
            bar.show(nil)
            #expect(bar.pathControl.pathItems.isEmpty)
        }

        /// Files dropped on a folder of the path go into that folder, by Finder's rules for a drop; the
        /// folder they are in already, and the selected file at the end of the path, take nothing.
        /// A Control-click on a step asks for that step's menu: for a folder on the way, and for the selected
        /// file at the end, which is not a folder.
        @Test func aStepOfThePathHasAMenuOfItsOwn() {
            let world = TestWorld()
            let bar = PathBarController(places: SystemPlaces(home: URL(fileURLWithPath: "/Users/tester", isDirectory: true)), icons: world.icons)
            var asked: [String] = []
            bar.onMenu = { url, isFolder in
                asked.append(url.path + (isFolder ? " (folder)" : " (file)"))
                return NSMenu(title: url.lastPathComponent)
            }
            bar.show(URL(fileURLWithPath: "/Users/tester/Documents/Plan.txt"), lastIsFolder: false)
            #expect(bar.menu(forStep: 1)?.title == "Users")
            #expect(bar.menu(forStep: 4)?.title == "Plan.txt")
            #expect(bar.menu(forStep: 9) == nil)
            #expect(asked == ["/Users (folder)", "/Users/tester/Documents/Plan.txt (file)"])
        }

        @Test func filesDroppedOnAStepOfThePathGoIntoThatFolder() throws {
            let world = TestWorld()
            let made = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: made.appendingPathComponent("Inner"), withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: made) }
            let root = made.resolvingSymlinksInPath()
            let inner = root.appendingPathComponent("Inner", isDirectory: true)
            let file = inner.appendingPathComponent("a.txt")
            try Data("A".utf8).write(to: file)
            let bar = PathBarController(places: SystemPlaces(home: root), icons: world.icons)
            var dropped: [(urls: [URL], folder: URL, action: DropAction)] = []
            bar.onDrop = { dropped.append(($0, $1, $2)) }
            bar.drops.modifiers = { [] }
            bar.show(inner)
            let rootStep = try #require(bar.components.firstIndex { $0.url.path == root.path })
            // On the folder above: moved there (the same disk).
            bar.stepUnderDrag = { _ in rootStep }
            let drag = FakeDraggingInfo(files: [file], sequence: 1)
            #expect(bar.pathControl(bar.pathControl, validateDrop: drag) == .move)
            #expect(bar.pathControl(bar.pathControl, acceptDrop: drag))
            #expect(dropped.count == 1)
            #expect(dropped.first?.urls == [file])
            #expect(dropped.first?.folder.path == root.path)
            #expect(dropped.first?.action == .move)
            // On the folder it is in already: nothing. Beside every step: nothing.
            bar.stepUnderDrag = { _ in bar.components.count - 1 }
            #expect(bar.pathControl(bar.pathControl, validateDrop: FakeDraggingInfo(files: [file], sequence: 2)) == [])
            bar.stepUnderDrag = { _ in nil }
            #expect(bar.pathControl(bar.pathControl, validateDrop: FakeDraggingInfo(files: [file], sequence: 3)) == [])
            #expect(!bar.pathControl(bar.pathControl, acceptDrop: FakeDraggingInfo(files: [file], sequence: 4)))
            // The selected file at the end of the path is not a folder.
            bar.show(file, lastIsFolder: false)
            bar.stepUnderDrag = { _ in bar.components.count - 1 }
            let other = root.appendingPathComponent("b.txt")
            try Data("B".utf8).write(to: other)
            #expect(bar.pathControl(bar.pathControl, validateDrop: FakeDraggingInfo(files: [other], sequence: 5)) == [])
            #expect(dropped.count == 1)
            // Which step a point is on is the control's own layout: the middle of each step's box is that
            // step, and a point outside the bar is none.
            bar.stepUnderDrag = nil
            bar.pathControl.frame = NSRect(x: 0, y: 0, width: 900, height: 22)
            bar.pathControl.layoutSubtreeIfNeeded()
            let cell = try #require(bar.pathControl.cell as? NSPathCell)
            #expect(cell.pathComponentCells.count == bar.components.count)
            for (index, part) in cell.pathComponentCells.enumerated() {
                let box = cell.rect(of: part, withFrame: bar.pathControl.bounds, in: bar.pathControl)
                #expect(bar.step(at: NSPoint(x: box.midX, y: box.midY)) == index)
            }
            #expect(bar.step(at: NSPoint(x: 12, y: 500)) == nil)
        }

        // MARK: The icon in the address bar

        @Test func theIconListsTheEnclosingFoldersNearestFirstAndChoosingOneGoesThere() throws {
            let bar = AddressBarController(feedback: Silent())
            let spy = Spy()
            bar.delegate = spy
            bar.content = .path("/fixtures/projects/site")
            let menu = try #require(bar.view.proxyIcon.menuProvider?())
            #expect(menu.items.map(\.title) == ["site", "projects", "fixtures", "/"])
            let projects = menu.items[1]
            #expect(NSApp.sendAction(try #require(projects.action), to: projects.target, from: projects))
            #expect(spy.committed == [.folder("/fixtures/projects")])
            let top = menu.items[3]
            #expect(NSApp.sendAction(try #require(top.action), to: top.target, from: top))
            #expect(spy.committed.last == .folder("/"))

            // Nothing to list at the top of the disk, or for a place that is not a folder.
            bar.content = .path("/")
            #expect(bar.view.proxyIcon.menuProvider?() == nil)
            bar.content = .place("Recents")
            #expect(bar.view.proxyIcon.menuProvider?() == nil)
        }

        @Test func theIconStandsForTheFolderWhenDraggedAndForNothingInAPlaceThatIsNotAFolder() {
            let bar = AddressBarController(feedback: Silent())
            bar.content = .path("/fixtures/projects")
            #expect(bar.view.proxyIcon.url == URL(fileURLWithPath: "/fixtures/projects", isDirectory: true))
            #expect(bar.view.proxyIcon.draggingItem() != nil)
            bar.content = .place("Recents")
            #expect(bar.view.proxyIcon.url == nil)
            #expect(bar.view.proxyIcon.draggingItem() == nil)
        }

        @Test func aPathThatDoesNotFitIsCutAtItsStartAndShownInFullOnHover() {
            let bar = AddressBarController(feedback: Silent())
            #expect(bar.field.lineBreakMode == .byTruncatingHead)
            #expect(bar.field.allowsExpansionToolTips)
            #expect(bar.field.maximumNumberOfLines == 1)
        }
    }
}
