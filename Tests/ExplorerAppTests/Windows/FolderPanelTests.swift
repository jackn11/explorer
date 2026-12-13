import AppKit
import Testing
@testable import ExplorerApp

/// The Open panel for folders, as the app makes it. The panel is made and read here, never shown: what is
/// checked is what the app asks of it.
extension UITests {
    @Suite struct FolderPanelTests {
        @Test func thePanelIsForFoldersAndOnTheFolderItIsGiven() throws {
            let scratch = try BrowserScratch()
            let folder = try scratch.makeFolder("Papers/Bills")
            let panel = ScreenWindowPresenter.folderPanel(message: "Choose where these go", startingIn: folder)
            #expect(panel.directoryURL?.resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path)
            #expect(panel.message == "Choose where these go" && panel.prompt == "Choose")
            #expect(panel.canChooseDirectories && !panel.canChooseFiles && panel.allowsMultipleSelection)
            #expect(!panel.isVisible)
            try HiddenWindows.checkNothingVisible()
        }

        /// A place to file things may be a folder that is not there yet: the panel offers New Folder (its
        /// button).
        @Test func aNewFolderCanBeMadeInThePanel() throws {
            let panel = ScreenWindowPresenter.folderPanel(message: "Choose where these go", startingIn: nil)
            #expect(panel.canCreateDirectories)
            #expect(!panel.isVisible)
            try HiddenWindows.checkNothingVisible()
        }
    }
}
