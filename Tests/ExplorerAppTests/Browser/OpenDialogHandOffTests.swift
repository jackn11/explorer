import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// File > Send to Open or Save Dialog (Command-Return): the selected item goes to the Open dialog another
/// app is waiting in, and a Save dialog is sent to a folder. The other app is a stand-in here; no test
/// looks at a real one.
extension UITests {
    @Suite struct OpenDialogHandOffTests {
        private func makeWindow(_ world: TestWorld) -> (BrowserWindowController, StubContentView) {
            let controller = BrowserWindowController(services: world.services,
                                                     location: .folder(URL(fileURLWithPath: "/fixtures/a", isDirectory: true)))
            return (controller, world.components.contentViews[world.components.contentViews.count - 1])
        }

        private func item(_ title: String) -> NSMenuItem? {
            MainMenu.make().items.compactMap { $0.submenu?.item(withTitle: title) }.first
        }

        @Test func theCommandIsInTheFileMenuOnCommandReturnAndNeedsOneSelectedItem() throws {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            let command = try #require(item("Send to Open or Save Dialog"))
            #expect(command.keyEquivalent == "\r")
            #expect(command.keyEquivalentModifierMask == [.command])
            #expect(command.action == #selector(BrowserWindowController.sendSelectionToOpenDialog(_:)))
            // Nothing selected (the folder shown can go to a Save dialog), one item, two items.
            #expect(controller.validateUserInterfaceItem(command))
            let report = FileItem.fixture("/fixtures/a/report.pdf")
            files.userSelects([report])
            #expect(controller.validateUserInterfaceItem(command))
            files.userSelects([report, FileItem.fixture("/fixtures/a/other.pdf")])
            #expect(!controller.validateUserInterfaceItem(command))
            controller.window?.close()
        }

        @Test func theSelectedItemGoesToTheWaitingDialog() async {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            let report = FileItem.fixture("/fixtures/a/report.pdf")
            files.userSelects([report])
            await controller.handSelectionToOpenDialog()
            #expect(world.openDialogs.given == [report.url])
            // It went through: nothing is asked or said, and Explorer stays behind the other app.
            #expect(world.windows.asked.isEmpty)
            #expect(world.windows.activations == 0)
            #expect(world.feedback.errorSounds == 0)
            controller.window?.close()
        }

        /// A Save dialog (Keynote's export, Save As) is sent to a folder and left there: the selected
        /// folder, the folder of the selected file, or with nothing selected the folder the window shows.
        @Test func aSaveDialogIsSentToAFolder() async {
            let world = TestWorld()
            world.openDialogs.dialog = WaitingOpenDialog(processIdentifier: 4242, applicationName: "Keynote", buttonTitle: "Export", isSaveDialog: true)
            let (controller, files) = makeWindow(world)
            await controller.handSelectionToOpenDialog()
            #expect(world.openDialogs.given == [URL(fileURLWithPath: "/fixtures/a", isDirectory: true)])
            files.userSelects([FileItem.fixture("/fixtures/a/Decks", isDirectory: true)])
            await controller.handSelectionToOpenDialog()
            #expect(world.openDialogs.given.last == URL(fileURLWithPath: "/fixtures/a/Decks", isDirectory: true))
            files.userSelects([FileItem.fixture("/fixtures/a/Decks/old.pdf")])
            await controller.handSelectionToOpenDialog()
            #expect(world.openDialogs.given.last?.path == "/fixtures/a/Decks")
            #expect(world.openDialogs.given.count == 3)
            // Nothing is asked or said, and no sound.
            #expect(world.windows.asked.isEmpty)
            #expect(world.feedback.errorSounds == 0)
            // Two items selected: neither kind of dialog gets anything.
            files.userSelects([FileItem.fixture("/fixtures/a/one.pdf"), FileItem.fixture("/fixtures/a/two.pdf")])
            await controller.handSelectionToOpenDialog()
            #expect(world.openDialogs.given.count == 3)
            #expect(world.feedback.errorSounds == 1)
            // A Save dialog that would not go there: said in its own words.
            world.openDialogs.outcome = .pathNotTaken
            files.userSelects([])
            await controller.handSelectionToOpenDialog()
            #expect(world.windows.asked.last?.messageText == "Keynote's dialog could not go to the item")
            controller.window?.close()
        }

        @Test func withoutExactlyOneItemNothingIsHandedOver() async {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            await controller.handSelectionToOpenDialog()
            files.userSelects([FileItem.fixture("/fixtures/a/one.pdf"), FileItem.fixture("/fixtures/a/two.pdf")])
            await controller.handSelectionToOpenDialog()
            #expect(world.openDialogs.given.isEmpty)
            #expect(world.windows.asked.isEmpty)
            #expect(world.feedback.errorSounds == 2)
            controller.window?.close()
        }

        @Test func withoutPermissionItExplainsAndAsksOnlyWhenToldTo() async {
            let world = TestWorld()
            world.openDialogs.allowed = false
            let (controller, files) = makeWindow(world)
            files.userSelects([FileItem.fixture("/fixtures/a/report.pdf")])
            // Cancel: nothing is asked of macOS.
            world.windows.answers = [.alertSecondButtonReturn]
            await controller.handSelectionToOpenDialog()
            #expect(world.windows.asked.count == 1)
            #expect(world.windows.asked[0].messageText.contains("permission"))
            #expect(world.windows.asked[0].informativeText.contains("Accessibility"))
            #expect(world.windows.asked[0].buttons.map(\.title) == ["Ask for Permission", "Cancel"])
            #expect(world.openDialogs.permissionRequests == 0)
            // The first button: macOS is asked to ask.
            world.windows.answers = [.alertFirstButtonReturn]
            await controller.handSelectionToOpenDialog()
            #expect(world.openDialogs.permissionRequests == 1)
            #expect(world.openDialogs.given.isEmpty)
            controller.window?.close()
        }

        @Test func withNoDialogWaitingItSaysWhatToDoFirst() async {
            let world = TestWorld()
            world.openDialogs.dialog = nil
            let (controller, files) = makeWindow(world)
            files.userSelects([FileItem.fixture("/fixtures/a/report.pdf")])
            await controller.handSelectionToOpenDialog()
            #expect(world.windows.asked.count == 1)
            #expect(world.windows.asked[0].messageText == "No app is waiting for a file")
            #expect(world.openDialogs.given.isEmpty)
            // Explorer was in front all along.
            #expect(world.windows.activations == 0)
            // The same with nothing selected (the folder shown was meant for a Save dialog).
            files.userSelects([])
            await controller.handSelectionToOpenDialog()
            #expect(world.windows.asked.count == 2)
            #expect(world.feedback.errorSounds == 0)
            controller.window?.close()
        }

        @Test func whenTheDialogDoesNotTakeTheItemExplorerComesBackAndSaysSo() async {
            let world = TestWorld()
            world.openDialogs.outcome = .notAccepted
            let (controller, files) = makeWindow(world)
            let report = FileItem.fixture("/fixtures/a/report.pdf")
            files.userSelects([report])
            await controller.handSelectionToOpenDialog()
            #expect(world.openDialogs.given == [report.url])
            #expect(world.windows.activations == 1)
            #expect(world.windows.asked.count == 1)
            #expect(world.windows.asked[0].messageText == "Browser's dialog does not take this item")
            #expect(world.windows.asked[0].informativeText.contains("Upload"))
            controller.window?.close()
        }

        @Test func everyWayItCanStopHasItsOwnWords() {
            let dialog = WaitingOpenDialog(processIdentifier: 1, applicationName: "Browser", buttonTitle: "")
            let problems: [OpenDialogHandOffError] = [.notAllowed, .noDialog, .appNotReached, .goToFolderDidNotOpen, .pathNotTaken, .notAccepted]
            let wordings = problems.map { BrowserWindowController.wording(for: $0, dialog: dialog) }
            #expect(Set(wordings.map(\.message)).count == problems.count)
            #expect(wordings.allSatisfy { !$0.message.isEmpty && !$0.details.isEmpty })
            // A dialog whose button has no title is spoken of as "Open".
            #expect(BrowserWindowController.wording(for: .notAccepted, dialog: dialog).details.contains("Open"))
        }
    }
}
