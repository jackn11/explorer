import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// Eject, with stand-ins for the volume monitor and the disk grouping: nothing is ever unmounted here, and
/// every question goes to the world's recorder instead of the screen.
extension UITests {
    @Suite struct VolumeEjectorTests {
        private struct Rig {
            let world: TestWorld
            let volumes: RecordingVolumes
            let ejector: VolumeEjector

            func eject(_ volume: Volume, modifiers: NSEvent.ModifierFlags = []) async {
                await ejector.eject(volumeAt: volume.url, named: volume.name, modifiers: modifiers, in: nil)
            }

            var ejectedNames: [String] { volumes.ejected.map(\.volume.name) }
            var ejectedOptions: [FileManager.UnmountOptions] { volumes.ejected.map(\.options) }
        }

        private func makeRig(volumes: [Volume] = [Fixture.startup, Fixture.stick, Fixture.second, Fixture.share],
                             sharing groups: [[URL]] = []) -> Rig {
            let world = TestWorld()
            let recording = RecordingVolumes(volumes)
            return Rig(world: world, volumes: recording,
                       ejector: VolumeEjector(volumes: recording, disks: FixtureDisks(groups: groups), services: world.services))
        }

        private func failure(busy: Bool = true, process: String? = nil, domain: String = NSCocoaErrorDomain,
                             code: Int = CocoaError.Code.fileManagerUnmountBusy.rawValue) -> EjectFailure {
            EjectFailure(volumeURL: Fixture.stickURL, volumeName: "Stick", isBusy: busy, dissentingProcessID: process == nil ? nil : 4242,
                         dissentingProcessName: process, domain: domain, code: code, systemDescription: "The system's own words.")
        }

        // MARK: One volume on the disk

        @Test func aVolumeAloneOnItsDiskTakesTheDiskWithIt() async {
            let rig = makeRig()
            await rig.eject(Fixture.stick)
            #expect(rig.ejectedNames == ["Stick"])
            #expect(rig.ejectedOptions == [.allPartitionsAndEjectDisk])
            #expect(rig.world.windows.asked.isEmpty)
            // The app never asks for "no UI": macOS may show its own "in use" dialog with Force Eject.
            #expect(rig.ejectedOptions.allSatisfy { !$0.contains(.withoutUI) })
        }

        @Test func aServersVolumeIsAloneToo() async {
            let rig = makeRig()
            await rig.eject(Fixture.share)
            #expect(rig.ejectedNames == ["Share"])
            #expect(rig.ejectedOptions == [.allPartitionsAndEjectDisk])
            #expect(rig.world.windows.asked.isEmpty)
        }

        // MARK: Several volumes on the disk

        @Test func severalVolumesAskWithFindersWordsAndEjectAllTakesTheDisk() async throws {
            let rig = makeRig(sharing: [[Fixture.stickURL, Fixture.secondURL]])
            rig.world.windows.answers = [.alertFirstButtonReturn]
            await rig.eject(Fixture.stick)
            let question = try #require(rig.world.windows.asked.first)
            #expect(question.messageText == "“Stick” is a volume on a disk that has 2 volumes. Do you want to eject “Stick” only, or both volumes?")
            #expect(question.informativeText == "To eject both, click Eject All, or hold down the Option key while ejecting.\n\nTo eject only “Stick”, click Eject, or hold down the Control key while ejecting.")
            #expect(question.buttons.map(\.title) == ["Eject All", "Cancel", "Eject"])
            #expect(rig.ejectedNames == ["Stick"])
            #expect(rig.ejectedOptions == [.allPartitionsAndEjectDisk])
            #expect(rig.world.windows.asked.count == 1)
        }

        @Test func theQuestionCountsTheVolumesWhenThereAreMoreThanTwo() async throws {
            let third = Volume(url: URL(fileURLWithPath: "/Volumes/Third", isDirectory: true), name: "Third", isEjectable: true)
            let rig = makeRig(volumes: [Fixture.startup, Fixture.stick, Fixture.second, third],
                              sharing: [[Fixture.stickURL, Fixture.secondURL, third.url]])
            await rig.eject(Fixture.second)
            let question = try #require(rig.world.windows.asked.first)
            #expect(question.messageText == "“Second” is a volume on a disk that has 3 volumes. Do you want to eject “Second” only, or all the volumes?")
            #expect(question.informativeText.hasPrefix("To eject all 3, click Eject All, or hold down the Option key while ejecting."))
            // No answer was scripted: that is "do nothing".
            #expect(rig.volumes.ejected.isEmpty)
        }

        @Test func ejectUnmountsOnlyThisVolume() async {
            let rig = makeRig(sharing: [[Fixture.stickURL, Fixture.secondURL]])
            rig.world.windows.answers = [.alertThirdButtonReturn]
            await rig.eject(Fixture.stick)
            #expect(rig.ejectedNames == ["Stick"])
            #expect(rig.ejectedOptions == [[]])
        }

        @Test func cancelEjectsNothing() async {
            let rig = makeRig(sharing: [[Fixture.stickURL, Fixture.secondURL]])
            rig.world.windows.answers = [.alertSecondButtonReturn]
            await rig.eject(Fixture.stick)
            #expect(rig.volumes.ejected.isEmpty)
            #expect(rig.world.windows.asked.count == 1)
        }

        @Test func optionMeansAllAndControlMeansThisOneWithoutTheQuestion() async {
            let rig = makeRig(sharing: [[Fixture.stickURL, Fixture.secondURL]])
            await rig.eject(Fixture.stick, modifiers: .option)
            #expect(rig.ejectedOptions == [.allPartitionsAndEjectDisk])
            await rig.eject(Fixture.second, modifiers: .control)
            #expect(rig.ejectedNames == ["Stick", "Second"])
            #expect(rig.ejectedOptions == [.allPartitionsAndEjectDisk, []])
            #expect(rig.world.windows.asked.isEmpty)
        }

        // MARK: The startup disk

        @Test func aVolumeOnTheStartupDiskIsUnmountedByItself() async {
            // A second volume on the Mac's own disk: the disk can never be ejected.
            let extra = Volume(url: URL(fileURLWithPath: "/Volumes/Extra", isDirectory: true), name: "Extra", isInternal: true)
            let rig = makeRig(volumes: [Fixture.startup, extra], sharing: [[Fixture.startup.url, extra.url]])
            await rig.eject(extra)
            #expect(rig.ejectedNames == ["Extra"])
            #expect(rig.ejectedOptions == [[]])
            #expect(rig.world.windows.asked.isEmpty)
            // And the startup disk itself is never ejected, whoever asks.
            await rig.eject(Fixture.startup)
            #expect(rig.ejectedNames == ["Extra"])
        }

        @Test func ejectAllOnTheStartupDiskUnmountsTheOthersOneByOne() async {
            let extra = Volume(url: URL(fileURLWithPath: "/Volumes/Extra", isDirectory: true), name: "Extra", isInternal: true)
            let more = Volume(url: URL(fileURLWithPath: "/Volumes/More", isDirectory: true), name: "More", isInternal: true)
            let rig = makeRig(volumes: [Fixture.startup, extra, more], sharing: [[Fixture.startup.url, extra.url, more.url]])
            rig.world.windows.answers = [.alertFirstButtonReturn]
            await rig.eject(extra)
            #expect(rig.world.windows.asked.count == 1)
            #expect(rig.ejectedNames == ["Extra", "More"])
            #expect(rig.ejectedOptions == [[], []])
        }

        // MARK: Failures

        @Test func aFailureNamesTheAppThatIsUsingTheDisk() async throws {
            let rig = makeRig()
            rig.volumes.failures = [failure(process: "Some Editor")]
            await rig.eject(Fixture.stick)
            let message = try #require(rig.world.windows.asked.first)
            #expect(message.messageText == "The disk “Stick” couldn’t be ejected because “Some Editor” is using it.")
            #expect(message.informativeText == "Quit that application and try to eject the disk again.")
            #expect(message.buttons.map(\.title) == ["OK"])
            #expect(rig.world.windows.asked.count == 1)
        }

        @Test func aFailureWithoutANameSaysWhatIsKnown() async throws {
            let rig = makeRig()
            rig.volumes.failures = [failure(), failure(busy: false, code: CocoaError.Code.fileManagerUnmountUnknown.rawValue)]
            await rig.eject(Fixture.stick)
            await rig.eject(Fixture.stick)
            #expect(rig.world.windows.asked.map(\.messageText) == [
                "The disk “Stick” wasn’t ejected because one or more programs may be using it.",
                "The disk “Stick” couldn’t be ejected.",
            ])
            #expect(rig.world.windows.asked.first?.informativeText == "")
            #expect(rig.world.windows.asked.last?.informativeText == "The system's own words.")
        }

        @Test func aCancellationShowsNothing() async {
            let rig = makeRig()
            rig.volumes.failures = [failure(busy: false, code: NSUserCancelledError),
                                    failure(busy: false, domain: NSPOSIXErrorDomain, code: Int(ECANCELED))]
            await rig.eject(Fixture.stick)
            await rig.eject(Fixture.stick)
            #expect(rig.volumes.ejected.count == 2)
            #expect(rig.world.windows.asked.isEmpty)
        }

        @Test func ejectAllStopsAtTheFirstVolumeThatStays() async {
            let extra = Volume(url: URL(fileURLWithPath: "/Volumes/Extra", isDirectory: true), name: "Extra", isInternal: true)
            let more = Volume(url: URL(fileURLWithPath: "/Volumes/More", isDirectory: true), name: "More", isInternal: true)
            let rig = makeRig(volumes: [Fixture.startup, extra, more], sharing: [[Fixture.startup.url, extra.url, more.url]])
            rig.world.windows.answers = [.alertFirstButtonReturn, .alertFirstButtonReturn]
            rig.volumes.failures = [failure(process: "Some Editor")]
            await rig.eject(extra)
            #expect(rig.ejectedNames == ["Extra"])
            #expect(rig.world.windows.asked.count == 2)
        }

        // MARK: The sidebar's button

        @Test func theSidebarsEjectButtonEjectsItsVolumeWithTheKeysHeld() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let volumes = RecordingVolumes([Fixture.startup, Fixture.stick, Fixture.second])
            let content = FixtureSidebarContent(Fixture.snapshot(locations: [Fixture.startupRow, Fixture.stickRow, Fixture.secondRow]))
            let sidebar = SidebarViewController(content: content, volumes: volumes,
                                                disks: FixtureDisks(groups: [[Fixture.stickURL, Fixture.secondURL]]),
                                                services: world.services, home: Fixture.home)
            let spy = SidebarSpy()
            sidebar.delegate = spy
            let window = try hostOffDisplay(sidebar)
            let outline = sidebar.outlineView
            func button(_ title: String) throws -> NSButton {
                let row = try #require((0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? SidebarNode)?.item?.title == title })
                let cell = try #require(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCellView)
                cell.layoutSubtreeIfNeeded()
                return cell.ejectButton
            }
            func press(_ title: String, modifiers: NSEvent.ModifierFlags = []) async throws {
                let button = try button(title)
                HiddenWindows.click(button, at: NSPoint(x: button.bounds.midX, y: button.bounds.midY), modifiers: modifiers)
                await sidebar.ejectTask?.value
            }

            // A plain click asks (as a sheet on the sidebar's window), and the answer decides.
            world.windows.answers = [.alertThirdButtonReturn]
            try await press("Stick")
            #expect(world.windows.asked.count == 1)
            #expect(volumes.ejected.map(\.volume.name) == ["Stick"])
            #expect(volumes.ejected.map(\.options) == [[]])
            // Option: all, without the question. Control: this one.
            try await press("Second", modifiers: .option)
            try await press("Stick", modifiers: .control)
            #expect(world.windows.asked.count == 1)
            #expect(volumes.ejected.map(\.volume.name) == ["Stick", "Second", "Stick"])
            #expect(volumes.ejected.map(\.options) == [[], .allPartitionsAndEjectDisk, []])
            // The button is not the row: no place was chosen and nothing is highlighted.
            #expect(spy.chosen.isEmpty)
            #expect(outline.selectedRow == -1)
            _ = window
            try HiddenWindows.checkNothingVisible()
        }

        /// File > Eject asks the sidebar which volume a place is on and has it ejected the same way: the
        /// volume whose mount point is the longest start of the path, never the startup disk.
        @Test func fileEjectFindsTheVolumeAPlaceIsOnAndEjectsIt() async throws {
            let world = TestWorld()
            let volumes = RecordingVolumes([Fixture.startup, Fixture.stick, Fixture.second])
            let content = FixtureSidebarContent(Fixture.snapshot(locations: [Fixture.startupRow, Fixture.stickRow, Fixture.secondRow]))
            let sidebar = SidebarViewController(content: content, volumes: volumes, disks: FixtureDisks(groups: []),
                                                services: world.services, home: Fixture.home)
            #expect(sidebar.ejectableVolume(containing: Fixture.stickURL)?.name == "Stick")
            #expect(sidebar.ejectableVolume(containing: Fixture.stickURL.appendingPathComponent("Photos/a.jpg"))?.url.path == Fixture.stickURL.path)
            // The startup disk is not ejected; a folder on it is on no other volume.
            #expect(sidebar.ejectableVolume(containing: Fixture.home) == nil)
            #expect(sidebar.ejectableVolume(containing: URL(fileURLWithPath: "/Volumes/Stick 2/a.txt")) == nil)
            sidebar.ejectVolume(at: Fixture.secondURL, named: "Second")
            await sidebar.ejectTask?.value
            #expect(volumes.ejected.map(\.volume.name) == ["Second"])
            #expect(world.windows.asked.isEmpty)
        }

        /// The File menu's item: titled with the volume the selection (or the folder shown) is on, as
        /// Finder's; off when that is the startup disk.
        @Test func theFileMenusEjectNamesTheVolumeAndIsOffForTheStartupDisk() throws {
            let world = TestWorld()
            let (controller, files) = makeBrowser(world, at: "/Volumes/Stick/Photos")
            let sidebar = world.components.sidebars[0]
            let item = NSMenuItem(title: "Eject", action: #selector(BrowserWindowController.ejectVolume(_:)), keyEquivalent: "e")
            // Nothing can be ejected: off, and the command does nothing.
            #expect(!controller.validateUserInterfaceItem(item))
            #expect(item.title == "Eject")
            controller.ejectVolume(nil)
            #expect(sidebar.ejected.isEmpty)
            // The folder shown is on a volume that can be.
            sidebar.ejectableVolumes = [(Fixture.stickURL, "Stick"), (Fixture.secondURL, "Second")]
            #expect(controller.validateUserInterfaceItem(item))
            #expect(item.title == "Eject “Stick”")
            // A selected item on another volume (a row of Computer, say) wins.
            files.userSelects([FileItem.fixture("/Volumes/Second", isDirectory: true)])
            #expect(controller.validateUserInterfaceItem(item))
            #expect(item.title == "Eject “Second”")
            controller.ejectVolume(nil)
            #expect(sidebar.ejected == ["Second"])
            controller.window?.close()
        }

        /// File > Add to Sidebar hands the selected items (or the folder shown) to the sidebar, where
        /// Finder's list can be changed.
        @Test func addToSidebarAddsTheSelectionOrTheFolderShown() throws {
            let world = TestWorld()
            let (controller, files) = makeBrowser(world, at: "/fixtures/a")
            let sidebar = world.components.sidebars[0]
            let item = NSMenuItem(title: "Add to Sidebar", action: #selector(BrowserWindowController.addToSidebar(_:)), keyEquivalent: "t")
            // The list cannot be changed: off.
            #expect(!controller.validateUserInterfaceItem(item))
            controller.addToSidebar(nil)
            #expect(sidebar.addedFavorites.isEmpty)
            sidebar.canAddFavorites = true
            #expect(controller.validateUserInterfaceItem(item))
            // Nothing selected: the folder shown.
            controller.addToSidebar(nil)
            #expect(sidebar.addedFavorites.map { $0.map(\.path) } == [["/fixtures/a"]])
            files.userSelects([FileItem.fixture("/fixtures/a/Photos", isDirectory: true), FileItem.fixture("/fixtures/a/report.pdf")])
            controller.addToSidebar(nil)
            #expect(sidebar.addedFavorites.last?.map(\.path) == ["/fixtures/a/Photos", "/fixtures/a/report.pdf"])
            controller.window?.close()
        }
    }
}
