import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// A network that says what the test tells it to: nothing here looks at a real one. What is sent before
/// the page starts listening is kept for it, as a real network is there before anyone looks.
final class ScriptedNetwork: NetworkBrowsing, @unchecked Sendable {
    private var continuation: AsyncStream<NetworkUpdate>.Continuation?
    private var waiting: [NetworkUpdate] = []
    private(set) var started = 0
    private(set) var stopped = 0

    func updates() -> AsyncStream<NetworkUpdate> {
        AsyncStream { continuation in
            self.started += 1
            self.continuation = continuation
            continuation.onTermination = { [weak self] _ in self?.stopped += 1 }
            for update in self.waiting { continuation.yield(update) }
            self.waiting = []
        }
    }

    func send(_ update: NetworkUpdate) {
        if let continuation { continuation.yield(update) } else { waiting.append(update) }
    }
}

extension UITests {
    /// Network: Explorer's own page of the computers sharing files.
    @Suite struct NetworkViewTests {
        private func makePage(_ network: ScriptedNetwork, world: TestWorld = TestWorld()) throws -> (NetworkViewController, ViewRig<NetworkViewController>) {
            world.services.network = network
            let page = NetworkViewController(services: world.services)
            let rig = try ViewRigs.make(page, in: world, size: NSSize(width: 700, height: 480))
            page.show(.network, selecting: [])
            rig.display()
            return (page, rig)
        }

        @Test func theComputersFoundAreListedByNameAndFollowTheNetwork() async throws {
            defer { HiddenWindows.closeAll() }
            let network = ScriptedNetwork()
            let (page, rig) = try makePage(network)
            #expect(await HiddenWindows.waitUntil { network.started == 1 })
            #expect(page.location == .network)
            #expect(page.selectedItems.isEmpty)
            // Nothing found yet: the page says so.
            network.send(.computers([]))
            #expect(await HiddenWindows.waitUntil { !page.messageLabel.isHidden })
            #expect(page.messageLabel.stringValue == NetworkViewController.Wording.none)
            #expect(page.settingsButton.isHidden)

            network.send(.computers([NetworkComputer(name: "Office iMac", model: "iMac21,1"), NetworkComputer(name: "Studio NAS")]))
            #expect(await HiddenWindows.waitUntil { page.computers.count == 2 })
            rig.display()
            #expect(page.messageLabel.isHidden)
            #expect(page.collection.numberOfItems(inSection: 0) == 2)
            #expect(page.summary == ContentSummary(state: .loaded, itemCount: 2, selectedCount: 0))
            let first = try #require(page.collection.item(at: IndexPath(item: 0, section: 0)) as? NetworkComputerItem)
            #expect(first.nameLabel.stringValue == "Office iMac")
            #expect(first.pictureView.image != nil)

            // One goes away while it is selected; the other stays selected.
            page.collection.selectionIndexPaths = [IndexPath(item: 1, section: 0)]
            network.send(.computers([NetworkComputer(name: "Studio NAS")]))
            #expect(await HiddenWindows.waitUntil { page.computers.count == 1 })
            #expect(page.selectedComputer?.name == "Studio NAS")

            // The page gone, the network is no longer looked at.
            page.close()
            #expect(await HiddenWindows.waitUntil { network.stopped == 1 })
            try HiddenWindows.checkNothingVisible()
        }

        @Test func openingAComputerConnectsToItsAddress() async throws {
            defer { HiddenWindows.closeAll() }
            let network = ScriptedNetwork()
            let (page, rig) = try makePage(network)
            var asked: [URL] = []
            page.onConnect = { asked.append($0) }
            network.send(.computers([NetworkComputer(name: "Alex’s iMac"), NetworkComputer(name: "nas")]))
            #expect(await HiddenWindows.waitUntil { page.computers.count == 2 })
            rig.display()
            // Nothing selected: nothing to open.
            #expect(!page.connectToSelection())
            page.collection.selectionIndexPaths = [IndexPath(item: 0, section: 0)]
            #expect(page.connectToSelection())
            #expect(asked.count == 1)
            #expect(asked.first?.scheme == "smb")
            #expect(asked.first?.host(percentEncoded: false) == "Alex’s iMac._smb._tcp.local")
            // Return opens it too, as a double-click does.
            page.collection.selectionIndexPaths = [IndexPath(item: 1, section: 0)]
            rig.window.makeFirstResponder(page.collection)
            HiddenWindows.key("\r", keyCode: 36, in: rig.window)
            #expect(asked.last?.host(percentEncoded: false) == "nas._smb._tcp.local")
            page.close()
        }

        /// Finder's "Connect As…" and "Share Screen…": a right-click on a computer selects it and offers
        /// them; Share Screen only for a computer that announces screen sharing, whose address is handed
        /// to the system (Screen Sharing asks who to sign in as itself).
        @Test func aComputerOffersConnectAsAndShareScreen() async throws {
            defer { HiddenWindows.closeAll() }
            let network = ScriptedNetwork()
            let (page, rig) = try makePage(network)
            var asked: [URL] = []
            page.onConnect = { asked.append($0) }
            network.send(.computers([NetworkComputer(name: "Alex’s iMac", sharesScreen: true), NetworkComputer(name: "nas")]))
            #expect(await HiddenWindows.waitUntil { page.computers.count == 2 })
            rig.display()
            let iMac = try #require(page.menu(forComputerAt: 0))
            #expect(iMac.items.map(\.title) == ["Open", "Connect As…", "Share Screen…"])
            #expect(page.selectedComputer?.name == "Alex’s iMac")
            #expect(page.menu(forComputerAt: 1)?.items.map(\.title) == ["Open", "Connect As…"])
            #expect(page.menu(forComputerAt: 7) == nil)
            // Connect As: the same sign-in of macOS's own, which offers another name.
            _ = page.menu(forComputerAt: 0)
            page.connectFromMenu(nil)
            #expect(asked.last?.host(percentEncoded: false) == "Alex’s iMac._smb._tcp.local")
            // Share Screen: the screen's address goes to the system.
            page.shareScreen(nil)
            let opened = try #require(rig.world.workspace.opened.last)
            #expect(opened.urls.first?.scheme == "vnc")
            #expect(opened.urls.first?.host(percentEncoded: false) == "Alex’s iMac._rfb._tcp.local")
            #expect(opened.application == nil)
            // A computer that shares no screen has nothing to share.
            _ = page.menu(forComputerAt: 1)
            page.shareScreen(nil)
            #expect(rig.world.workspace.opened.count == 1)
            #expect(NetworkComputer(name: "nas").screenAddress?.absoluteString == "vnc://nas._rfb._tcp.local")
            page.close()
        }

        @Test func aNetworkThatMayNotBeLookedAtSaysSoAndOffersTheSetting() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let network = ScriptedNetwork()
            let (page, _) = try makePage(network, world: world)
            network.send(.notAllowed)
            #expect(await HiddenWindows.waitUntil { !page.settingsButton.isHidden })
            #expect(page.messageLabel.stringValue == NetworkViewController.Wording.notAllowed)
            #expect(page.computers.isEmpty)
            page.settingsButton.performClick(nil)
            #expect(world.workspace.opened.last?.urls.map(\.absoluteString) == [NetworkViewController.settingsAddress])
            // Allowed later: the computers appear and the line goes.
            network.send(.computers([NetworkComputer(name: "nas")]))
            #expect(await HiddenWindows.waitUntil { page.computers.count == 1 })
            #expect(page.messageLabel.isHidden && page.settingsButton.isHidden)
            page.close()
        }

        /// The page ends where the path strip along the window's foot begins: it takes the place of a
        /// folder's view, and gets none of the system's fade under the strip, so nothing of its list may
        /// pass under it.
        @Test func thePageEndsWhereThePathStripBegins() throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let controller = makeBrowser(world, at: "/fixtures/a").0
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 814, height: 471))
            controller.open(.network)
            let page = try #require(controller.content as? NetworkViewController)
            window.contentView?.layoutSubtreeIfNeeded()
            let strip = controller.addressAccessory.view
            let stripTop = strip.convert(strip.bounds, to: nil).maxY
            let list = page.scrollView.convert(page.scrollView.bounds, to: nil)
            #expect(stripTop >= 27.5 && list.minY >= stripTop - 0.5, "the list starts at \(list.minY), the strip's top is at \(stripTop)")
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }
    }
}
