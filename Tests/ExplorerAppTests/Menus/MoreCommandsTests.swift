import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

extension UITests {
    /// The smaller commands of Finder's menus: Print, Slideshow, the "Exactly" copies, and Enclosing Folder
    /// with Option.
    @Suite struct MoreCommandsTests {
        private func item(_ action: Selector) -> NSMenuItem {
            NSMenuItem(title: "", action: action, keyEquivalent: "")
        }

        /// File > Print: each selected file goes to its own app to be printed; folders are left out, and
        /// with only folders selected the command is off.
        @Test func printSendsTheSelectedFilesToTheirAppsToBePrinted() {
            let world = TestWorld()
            let (controller, files) = makeBrowser(world)
            let print = item(#selector(BrowserWindowController.printSelection(_:)))
            #expect(!controller.validateUserInterfaceItem(print))
            files.userSelects([FileItem.fixture("/fixtures/a/Photos", isDirectory: true)])
            #expect(!controller.validateUserInterfaceItem(print))
            controller.printSelection(nil)
            #expect(world.workspace.printed.isEmpty)
            files.userSelects([FileItem.fixture("/fixtures/a/Photos", isDirectory: true), FileItem.fixture("/fixtures/a/report.pdf")])
            #expect(controller.validateUserInterfaceItem(print))
            controller.printSelection(nil)
            #expect(world.workspace.printed.map { $0.map(\.path) } == [["/fixtures/a/report.pdf"]])
            // Printed, not just opened.
            #expect(world.workspace.opened.isEmpty)
            controller.window?.close()
        }

        /// The View menu ticks the view the window shows, each of the four (as Gallery never was).
        @Test func theViewMenuTicksTheViewShown() {
            let world = TestWorld()
            let (controller, _) = makeBrowser(world)
            let items: [(ViewStyle, NSMenuItem)] = [
                (.icon, item(#selector(BrowserWindowController.viewAsIcons(_:)))), (.list, item(#selector(BrowserWindowController.viewAsList(_:)))),
                (.column, item(#selector(BrowserWindowController.viewAsColumns(_:)))), (.gallery, item(#selector(BrowserWindowController.viewAsGallery(_:)))),
            ]
            for (style, _) in items {
                controller.setViewStyle(style)
                for (other, entry) in items {
                    #expect(controller.validateUserInterfaceItem(entry))
                    #expect(entry.state == (other == style ? .on : .off), "\(other) while \(style) is shown")
                }
            }
            controller.window?.close()
        }

        /// File > Slideshow (Option-Command-Y): Quick Look over the whole screen, on the selection; with
        /// nothing selected, nothing.
        @Test func slideshowIsQuickLookOverTheWholeScreen() {
            final class Source: QuickLookSource {
                var quickLookItems: [FileItem] = []
                func quickLookFrame(for url: URL) -> NSRect? { nil }
                func quickLookIcon(for url: URL) -> NSImage? { nil }
                func quickLookHandleKey(_ event: NSEvent) -> Bool { false }
            }
            let world = TestWorld()
            let source = Source()
            let quickLook = QuickLookCoordinator(source: source, services: world.services)
            quickLook.slideshow()
            #expect(world.quickLookPanel.fullScreenCount == 0)
            source.quickLookItems = [FileItem.fixture("/fixtures/a/a.png"), FileItem.fixture("/fixtures/a/b.png")]
            quickLook.slideshow()
            #expect(world.quickLookPanel.fullScreenCount == 1)
            #expect(world.quickLookPanel.showCount == 0)
            #expect(quickLook.isShowing)
        }

        /// The menus have them where Finder has them: Slideshow as Quick Look's Option alternate, Duplicate
        /// Exactly as Duplicate's, Paste Exactly after Move Item Here, Print with Command-P, and
        /// Option-Command-Up for the enclosing folder.
        @Test func theMenusHaveThemWithFindersKeys() throws {
            let bar = MainMenu.make()
            func entry(_ menu: String, _ title: String) throws -> NSMenuItem {
                try #require(bar.item(withTitle: menu)?.submenu?.items.first { $0.title == title })
            }
            let slideshow = try entry("File", "Slideshow")
            #expect(slideshow.isAlternate && slideshow.keyEquivalent == "y" && slideshow.keyEquivalentModifierMask == [.command, .option])
            let duplicate = try entry("File", "Duplicate Exactly")
            #expect(duplicate.isAlternate && duplicate.keyEquivalent == "d" && duplicate.keyEquivalentModifierMask == [.command, .option, .shift])
            let paste = try entry("Edit", "Paste Exactly")
            #expect(paste.isAlternate && paste.keyEquivalent == "v" && paste.keyEquivalentModifierMask == [.command, .option, .shift])
            let print = try entry("File", "Print")
            #expect(print.keyEquivalent == "p" && print.keyEquivalentModifierMask == [.command])
            let up = try entry("Go", "Enclosing Folder and Close Window")
            #expect(up.isHidden && up.allowsKeyEquivalentWhenHidden && up.keyEquivalentModifierMask == [.command, .option])
            let eject = try entry("File", "Eject")
            #expect(eject.keyEquivalent == "e")
            let sidebar = try entry("File", "Add to Sidebar")
            #expect(sidebar.keyEquivalent == "t" && sidebar.keyEquivalentModifierMask == [.command, .control])
        }

        /// The "Exactly" commands are on and off with the plain ones (what a copy can keep without an
        /// administrator, Explorer's copies keep already).
        @Test func theExactlyCommandsFollowThePlainOnes() {
            let world = TestWorld()
            let (controller, files) = makeBrowser(world)
            #expect(!controller.validateUserInterfaceItem(item(#selector(BrowserWindowController.duplicateExactly(_:)))))
            #expect(!controller.validateUserInterfaceItem(item(#selector(BrowserWindowController.pasteExactly(_:)))))
            files.userSelects([FileItem.fixture("/fixtures/a/report.pdf")])
            #expect(controller.validateUserInterfaceItem(item(#selector(BrowserWindowController.duplicateExactly(_:)))))
            world.pasteboard.clearContents()
            world.pasteboard.writeObjects([URL(fileURLWithPath: "/fixtures/b/notes.txt") as NSURL])
            #expect(controller.validateUserInterfaceItem(item(#selector(BrowserWindowController.pasteExactly(_:)))))
            controller.window?.close()
        }

        /// Option-Command-Up: where there is a folder above, and never at the top of the disk.
        @Test func enclosingFolderWithOptionNeedsAFolderAbove() {
            let world = TestWorld()
            let (controller, _) = makeBrowser(world, at: "/fixtures/a")
            #expect(controller.validateUserInterfaceItem(item(#selector(BrowserWindowController.goToEnclosingFolderClosingWindow(_:)))))
            // Without a window manager (a window on its own) it goes there in place.
            controller.goToEnclosingFolderClosingWindow(nil)
            #expect(controller.location == folderPlace("/fixtures"))
            controller.window?.close()
        }
    }
}
