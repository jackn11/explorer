import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// The AirDrop page: a place of its own in the window, Finder's wording, files dropped on it handed to
/// the system's AirDrop. Nothing is sent anywhere: the hand-off is a stand-in that records.
extension UITests {
    @Suite struct AirDropViewTests {
        private func place(_ path: String) -> Location { .folder(URL(fileURLWithPath: path, isDirectory: true)) }

        @Test func airDropIsAPlaceWithAPageOfItsOwn() {
            let world = TestWorld()
            let controller = BrowserWindowController(services: world.services, location: place("/fixtures/a"))
            #expect(!(controller.content is AirDropViewController))
            controller.goToAirDrop(nil)
            #expect(controller.location == .airDrop)
            #expect(controller.content is AirDropViewController)
            #expect(controller.content.location == .airDrop)
            // Named as Finder names it, everywhere a place is named.
            #expect(controller.addressBar.content == .place("AirDrop"))
            #expect(controller.window?.title == "AirDrop")
            #expect(controller.window?.representedURL == nil)
            #expect(world.components.sidebars[0].current.last == .airDrop)
            // Nothing was handed to another app: the page is Explorer's own.
            #expect(world.workspace.opened.isEmpty)
            // The view chosen for folders is kept for them: changing it here keeps the page, and Back
            // returns to the folder in a file view.
            controller.setViewStyle(.list)
            #expect(controller.content is AirDropViewController)
            controller.goBack(nil)
            #expect(controller.location == place("/fixtures/a"))
            #expect(!(controller.content is AirDropViewController))
            #expect(controller.content.location == place("/fixtures/a"))
            controller.goForward(nil)
            #expect(controller.content is AirDropViewController)
        }

        @Test func aWindowCanStartOnAirDropAndTheSessionRemembersIt() {
            let world = TestWorld()
            let controller = BrowserWindowController(services: world.services, location: .airDrop)
            #expect(controller.content is AirDropViewController)
            #expect(controller.addressBar.content == .place("AirDrop"))
            let record = SessionSnapshot.Place(.airDrop)
            #expect(record.kind == "airdrop")
            #expect(record.location == .airDrop)
            #expect(PlaceTitle.name(of: .airDrop) == "AirDrop")
            #expect(Location.airDrop == .airDrop && Location.airDrop != .recents)
        }

        @Test func thePageIsLaidOutAsFindersAndHandsDroppedFilesToAirDrop() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let page = AirDropViewController(services: world.services)
            let rig = try ViewRigs.make(page, in: world, size: NSSize(width: 700, height: 480))
            page.show(.airDrop, selecting: [])
            rig.display()
            #expect(page.summary == ContentSummary(state: .loaded, itemCount: 0, selectedCount: 0))
            #expect(page.selectedItems.isEmpty)
            // Finder's own words, and who AirDrop is used as.
            #expect(page.useAsLabel.stringValue == "Use AirDrop as")
            #expect(page.nameLabel.stringValue == "Test Person")
            #expect(page.aboutLabel.stringValue == "AirDrop lets you share instantly with people nearby.")
            #expect(page.discoveryLabel.stringValue == "Allow me to be discovered by:")
            #expect(page.discoveryButton.mode == .contactsOnly)
            // Finder's measures (a Finder window on macOS 27.0): the picture 48 points, 16 in from the left
            // and the top; a line 16 under it; a round thing of 64 points 12 further in; and 62 points
            // from the bottom a line over the two lines of words, which start 16 in.
            func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: page.view) }
            let bounds = page.view.bounds
            // (The page's y grows upwards: distances from the top are counted from `bounds.maxY`.)
            let picture = frame(page.pictureView)
            #expect(abs(picture.width - 48) <= 0.5 && abs(picture.height - 48) <= 0.5, "picture \(picture) in \(bounds), safe area \(page.view.safeAreaInsets)")
            print("airdrop page: bounds \(bounds) picture \(picture) topLine \(frame(page.topLine)) circle \(frame(page.circle)) bottomLine \(frame(page.bottomLine)) about \(frame(page.aboutLabel)) safe \(page.view.safeAreaInsets)")
            #expect(abs(picture.minX - 16) <= 0.5, "picture \(picture)")
            #expect(abs(bounds.maxY - picture.maxY - 16) <= 4)
            #expect(frame(page.nameLabel).minX > picture.maxX)
            #expect(abs(frame(page.nameLabel).union(frame(page.useAsLabel)).midY - picture.midY) <= 1.5)
            let topLine = frame(page.topLine)
            #expect(abs(bounds.maxY - topLine.maxY - 80) <= 6)
            #expect(topLine.minX == 16 && topLine.maxX == bounds.maxX - 16)
            let circle = frame(page.circle)
            #expect(abs(circle.width - 64) <= 0.5 && abs(circle.height - 64) <= 0.5, "circle \(circle)")
            #expect(abs(circle.minX - 28) <= 0.5, "circle \(circle)")
            #expect(circle.maxY < frame(page.headingLabel).minY)
            #expect(abs(frame(page.hintLabel).midX - circle.midX) <= 1)
            #expect(frame(page.hintLabel).maxY < circle.minY)
            let bottomLine = frame(page.bottomLine)
            #expect(abs(bottomLine.maxY - 62) <= 6)
            #expect(bottomLine.minX == 0 && bottomLine.maxX == bounds.maxX)
            #expect(frame(page.aboutLabel).maxY < bottomLine.minY)
            // Finder's second line: the words in the link colour, the choice 7 points after them in a box 20
            // high, 19 points under the first line.
            let about = frame(page.aboutLabel), label = frame(page.discoveryLabel), choice = frame(page.discoveryButton)
            #expect(label.maxY <= about.minY)
            #expect(abs((about.maxY - label.maxY) - 19) <= 0.5, "about \(about) label \(label)")
            #expect(label.minX == about.minX)
            #expect(page.discoveryLabel.textColor == .linkColor)
            #expect(abs(choice.height - 20) <= 0.5 && abs(choice.width - 114) <= 2, "choice \(choice)")
            #expect(abs(choice.minX - (label.maxX + 5)) <= 0.5)
            #expect(abs(choice.midY - label.midY) <= 1)
            #expect(choice.minY >= 8)
            #expect(page.view.registeredDraggedTypes.contains(.fileURL))

            // Files handed over go to AirDrop as they are.
            let files = [URL(fileURLWithPath: "/fixtures/a/x.txt"), URL(fileURLWithPath: "/fixtures/a/y.pdf")]
            #expect(page.send(files))
            #expect(world.workspace.airDropped == [files])
            #expect(world.feedback.errorSounds == 0)
            #expect(page.messageLabel.isHidden)
            // Nothing to send: nothing is handed over.
            #expect(!page.send([]))
            #expect(world.workspace.airDropped.count == 1)
            // AirDrop cannot take them (switched off): the page says so, with the error sound.
            world.workspace.airDropAccepts = false
            #expect(!page.send(files))
            #expect(!page.messageLabel.isHidden)
            #expect(page.messageLabel.stringValue.contains("Wi‑Fi and Bluetooth"))
            #expect(world.feedback.errorSounds == 1)
            world.workspace.airDropAccepts = true
            #expect(page.send(files))
            #expect(page.messageLabel.isHidden)
            #expect(page.hintLabel.stringValue == "Drop files here")
        }

        /// A click on the choice offers Finder's three, the one in force ticked; a choice is put in place
        /// through Explorer's shortcut, and the page shows it from then on. The first time, the shortcut is
        /// put in front of the user to be added, and the choice is made once it is there.
        @Test func whoMayDiscoverThisMacIsChosenAsInFinder() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let page = AirDropViewController(services: world.services)
            let rig = try ViewRigs.make(page, in: world, size: NSSize(width: 700, height: 480))
            rig.display()
            page.discoveryButton.performClick(nil)
            let menu = try #require(world.windows.poppedMenus.last)
            #expect(menu.items.map(\.title) == ["No One", "Contacts Only", "Everyone"])
            #expect(menu.items.map(\.state) == [.off, .on, .off])
            // Chosen with the shortcut there: set at once, and shown.
            page.chooseDiscoveryMode(.noOne)
            #expect(await HiddenWindows.waitUntil { page.discoveryButton.mode == .noOne })
            #expect(world.airDropReceiving.set == [.noOne] && world.airDropReceiving.installs == 0)
            #expect(world.store.string(forKey: AirDropViewController.discoveryKey) == "No One")
            // A new page shows the choice made last.
            #expect(AirDropViewController(services: world.services).discoveryMode == .noOne)

            // Without the shortcut: it is put in front of the user first, then the choice is made.
            world.airDropReceiving.installed = false
            page.chooseDiscoveryMode(.contactsOnly)
            #expect(await HiddenWindows.waitUntil(5) { page.discoveryButton.mode == .contactsOnly })
            #expect(world.airDropReceiving.installs == 1)
            #expect(world.airDropReceiving.set == [.noOne, .contactsOnly])
            #expect(page.messageLabel.isHidden)

            // The shortcut fails: said so, with the error sound; the choice shown stays.
            world.airDropReceiving.accepts = false
            page.chooseDiscoveryMode(.everyone)
            #expect(await HiddenWindows.waitUntil { !page.messageLabel.isHidden })
            #expect(page.messageLabel.stringValue.contains("Explorer AirDrop Receiving"))
            #expect(page.discoveryButton.mode == .contactsOnly)
            #expect(world.feedback.errorSounds == 1)
            page.close()
            try HiddenWindows.checkNothingVisible()
        }

        /// Nothing on the page hands over to Finder: files are sent from the page itself, and showing it
        /// starts no other app.
        @Test func nothingOnThePageStartsFinder() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let page = AirDropViewController(services: world.services)
            let rig = try ViewRigs.make(page, in: world, size: NSSize(width: 700, height: 480))
            rig.display()
            #expect(world.workspace.opened.isEmpty)
            page.close()
            try HiddenWindows.checkNothingVisible()
        }
    }
}
