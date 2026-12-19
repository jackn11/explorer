import AppKit
import ExplorerCore
import ExplorerSystem
import ExplorerSearch
import Testing
@testable import ExplorerApp

/// The browser window with stub parts (and, for the last tests, the real first-version parts on a scratch
/// folder). Windows that have to be on screen to work are parked outside every display.
extension UITests {
    @Suite struct BrowserWindowTests {
        private func place(_ path: String) -> Location { .folder(URL(fileURLWithPath: path, isDirectory: true)) }

        private func makeWindow(_ world: TestWorld, at path: String = "/fixtures/a") -> (BrowserWindowController, StubContentView) {
            let controller = BrowserWindowController(services: world.services, location: place(path))
            return (controller, world.components.contentViews[world.components.contentViews.count - 1])
        }

        @Test func aNewWindowShowsItsPlaceInTheFileViewTheAddressBarAndTheTitle() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            #expect(files.shown.map(\.location) == [place("/fixtures/a")])
            #expect(controller.addressBar.content == .path("/fixtures/a"))
            #expect(controller.window?.title == "a")
            #expect(controller.window?.representedURL?.path == "/fixtures/a")
            #expect(!controller.history.canGoBack)
        }

        /// A folder that is a row of the sidebar is titled with the row's name the moment it is gone to: iCloud
        /// Drive's folder is "com~apple~CloudDocs" on disk, and that stood in the title for a moment before the
        /// name was read. A folder whose name was read before is titled with it at once the next time.
        @Test func aPlaceIsTitledWithItsNameAtOnceWhereTheNameIsKnown() async throws {
            let world = TestWorld()
            world.places.rowNames = ["/fixtures/Library/Mobile Documents/com~apple~CloudDocs": "iCloud Drive"]
            var places = SystemPlaces.fixture()
            places.displayName = { url in url.lastPathComponent == "Programme.localized" ? "Programme" : nil }
            let controller = BrowserWindowController(services: world.services, location: place("/fixtures/a"), places: places)
            #expect(controller.window?.title == "a")
            controller.open(place("/fixtures/Library/Mobile Documents/com~apple~CloudDocs"))
            #expect(controller.window?.title == "iCloud Drive")
            // A folder that is no row: the last part of its path until its name has been read, then the name.
            controller.open(place("/fixtures/Programme.localized"))
            #expect(controller.window?.title == "Programme.localized")
            #expect(await HiddenWindows.waitUntil(5) { controller.window?.title == "Programme" })
            // Gone to again, in this window or another, it has its name at once.
            controller.open(place("/fixtures/a"))
            controller.open(place("/fixtures/Programme.localized"))
            #expect(controller.window?.title == "Programme")
            let other = BrowserWindowController(services: world.services, location: place("/fixtures/Programme.localized"), places: places)
            #expect(other.window?.title == "Programme")
        }

        @Test func openingAPlaceAddsAStepAndBackAndForwardMoveAlongIt() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            controller.open(place("/fixtures/a/b"))
            controller.open(place("/fixtures/c"))
            #expect(controller.addressBar.content == .path("/fixtures/c"))
            controller.goBack(nil)
            #expect(controller.location == place("/fixtures/a/b"))
            #expect(controller.addressBar.content == .path("/fixtures/a/b"))
            controller.goBack(nil)
            controller.goBack(nil)   // nothing further back
            #expect(controller.location == place("/fixtures/a"))
            controller.goForward(nil)
            #expect(controller.location == place("/fixtures/a/b"))
            #expect(files.shown.map(\.location) == [place("/fixtures/a"), place("/fixtures/a/b"), place("/fixtures/c"),
                                                    place("/fixtures/a/b"), place("/fixtures/a"), place("/fixtures/a/b")])
        }

        @Test func goingBackSelectsWhatWasSelectedThere() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            let picked = FileItem.fixture("/fixtures/a/b", isDirectory: true)
            files.userSelects([picked])
            controller.open(place("/fixtures/a/b"))
            controller.goBack(nil)
            #expect(files.shown.last?.selecting == [picked.url])
        }

        @Test func aDoubleClickShowsAFolderHereAndSendsAFileToItsApp() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            files.userOpens([.fixture("/fixtures/a/sub", isDirectory: true)])
            #expect(controller.location == place("/fixtures/a/sub"))
            #expect(world.workspace.opened.isEmpty)
            let file = FileItem.fixture("/fixtures/a/sub/notes.txt")
            files.userOpens([file])
            #expect(controller.location == place("/fixtures/a/sub"))
            #expect(world.workspace.opened.map(\.urls) == [[file.url]])
        }

        /// Option-C: the selected file's full path goes to the clipboard as text (several files: a line each).
        /// With nothing selected it is the path of the folder shown, as Finder's Copy "folder" as Pathname.
        @Test func optionCCopiesTheSelectedFilesFullPath() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            let key = NSMenuItem(title: "Copy Path", action: #selector(BrowserWindowController.copyFullPath(_:)), keyEquivalent: "c")
            world.pasteboard.clearContents()
            world.pasteboard.setString("kept", forType: .string)
            #expect(controller.validateUserInterfaceItem(key))
            controller.copyFullPath(nil)
            #expect(world.pasteboard.string(forType: .string) == Paths.display(controller.location.folderURL?.path ?? ""))
            let report = FileItem.fixture("/fixtures/a/Quarterly report.pdf")
            files.userSelects([report])
            #expect(controller.validateUserInterfaceItem(key))
            controller.copyFullPath(nil)
            #expect(world.pasteboard.string(forType: .string) == "/fixtures/a/Quarterly report.pdf")
            files.userSelects([report, .fixture("/fixtures/a/sub", isDirectory: true)])
            controller.copyFullPath(nil)
            #expect(world.pasteboard.string(forType: .string) == "/fixtures/a/Quarterly report.pdf\n/fixtures/a/sub")
            controller.window?.close()
        }

        /// Copy as Link: a link to the selected item goes to the clipboard, as text and as a URL; several
        /// items give a line each; with nothing selected it is the folder shown.
        @Test func copyAsLinkCopiesALinkToTheSelectedItem() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            let item = NSMenuItem(title: "Copy as Link", action: #selector(BrowserWindowController.copyLink(_:)), keyEquivalent: "c")
            #expect(controller.validateUserInterfaceItem(item))
            controller.copyLink(nil)
            #expect(world.pasteboard.string(forType: .string) == "file:///fixtures/a/")
            let report = FileItem.fixture("/fixtures/a/Quarterly report.pdf")
            files.userSelects([report])
            controller.copyLink(nil)
            #expect(world.pasteboard.string(forType: .string) == "file:///fixtures/a/Quarterly%20report.pdf")
            #expect(world.pasteboard.string(forType: .URL) == "file:///fixtures/a/Quarterly%20report.pdf")
            files.userSelects([report, .fixture("/fixtures/a/sub", isDirectory: true)])
            controller.copyLink(nil)
            #expect(world.pasteboard.string(forType: .string) == "file:///fixtures/a/Quarterly%20report.pdf\nfile:///fixtures/a/sub/")
            #expect(world.pasteboard.string(forType: .URL) == nil)
            // In the Edit menu beside Copy and Copy as Pathname, on Finder's key.
            let edit = MainMenu.make().item(withTitle: "Edit")?.submenu
            let link = edit?.item(withTitle: "Copy as Link")
            #expect(link?.isAlternate == true && link?.keyEquivalent == "c")
            #expect(link?.keyEquivalentModifierMask == [.command, .option, .control])
            controller.window?.close()
        }

        /// The path bar's menu, as Finder's: a folder can be opened here or in a new tab, shown in its
        /// enclosing folder, looked at in Get Info, copied as a path and opened in Terminal; the selected
        /// file at the path's end opens in its app and has no tab or Terminal items; the top of the disk
        /// has no enclosing folder.
        @Test func thePathBarsMenuDoesWhatFindersDoes() throws {
            let world = TestWorld()
            let (controller, _) = makeWindow(world)
            let folder = URL(fileURLWithPath: "/fixtures/a/sub", isDirectory: true)
            let menu = controller.pathBarMenu(for: folder, isFolder: true)
            #expect(menu.items.map(\.title) == ["Open", "Open in New Tab", "Show in Enclosing Folder", "", "Get Info", "",
                                                 "Copy “sub” as Pathname", "", "Open in Terminal"])
            func choose(_ title: String, in menu: NSMenu) throws {
                let item = try #require(menu.item(withTitle: title))
                #expect(item.target === controller)
                let action = try #require(item.action)
                _ = controller.perform(action, with: item)
            }
            try choose("Open", in: menu)
            #expect(controller.location == .folder(folder))
            try choose("Show in Enclosing Folder", in: menu)
            #expect(controller.location == .folder(URL(fileURLWithPath: "/fixtures/a", isDirectory: true)))
            #expect(stubContent(of: controller)?.shown.last?.selecting == [folder])
            try choose("Get Info", in: menu)
            #expect(world.info.requests == [[folder]])
            try choose("Copy “sub” as Pathname", in: menu)
            #expect(world.pasteboard.string(forType: .string) == "/fixtures/a/sub")
            try choose("Open in Terminal", in: menu)
            #expect(world.workspace.opened.last?.urls == [folder])
            #expect(world.workspace.opened.last?.application?.lastPathComponent == "Terminal.app")

            // The selected file at the end of the path.
            let file = URL(fileURLWithPath: "/fixtures/a/Quarterly report.pdf")
            let fileMenu = controller.pathBarMenu(for: file, isFolder: false)
            #expect(fileMenu.items.map(\.title) == ["Open", "Show in Enclosing Folder", "", "Get Info", "", "Copy “Quarterly report.pdf” as Pathname"])
            try choose("Open", in: fileMenu)
            #expect(world.workspace.opened.last?.urls == [file])
            #expect(world.workspace.opened.last?.application == nil)
            // The top of the disk is in no folder.
            let top = controller.pathBarMenu(for: URL(fileURLWithPath: "/", isDirectory: true), isFolder: true)
            #expect(top.items.map(\.title) == ["Open", "Open in New Tab", "", "Get Info", "", "Copy “/” as Pathname", "", "Open in Terminal"])
            // The bar asks the window for its menus.
            #expect(controller.pathBar.onMenu?(folder, true)?.items.first?.title == "Open")
            controller.window?.close()
        }

        /// Finder's icon-size slider at the right end of the status bar: there while the window shows icons,
        /// at the size the icons of the folder shown have; moving it sizes them, and the folder has that
        /// size for itself from then on.
        @Test func theStatusBarHasFindersIconSizeSliderInIconView() {
            let world = TestWorld()
            world.services.settings.update { $0.iconViewIconSize = 96 }
            let (controller, _) = makeWindow(world)
            let slider = controller.statusBar.sizeSlider
            let settings = world.services.settings
            controller.setViewStyle(.list)
            #expect(slider.isHidden)
            controller.setViewStyle(.icon)
            #expect(!slider.isHidden)
            #expect(slider.doubleValue == 96)
            #expect(slider.minValue == 16 && slider.maxValue == 512)
            // Moved: the icons of this folder have that size, the folder's own; the general one stays.
            let place = controller.location
            slider.doubleValue = 128.4
            _ = slider.target?.perform(slider.action, with: slider)
            #expect(settings.inForce(at: place, in: .icon).iconViewIconSize == 128)
            #expect(settings.current.iconViewIconSize == 96 && settings.current.ownSettings.isEmpty)
            // Changed elsewhere for the folder (View Options): the slider follows.
            settings.update(at: place, in: .icon) { $0.iconViewIconSize = 48 }
            #expect(slider.doubleValue == 48)
            // Another folder is at the general size, as the slider says, and follows a change of it
            // (View Options' "Use as Defaults", Finder); back, the first folder has its own.
            controller.open(folderPlace("/fixtures/elsewhere"))
            #expect(slider.doubleValue == 96)
            settings.update { $0.iconViewIconSize = 80 }
            #expect(slider.doubleValue == 80)
            controller.goBack(nil)
            #expect(slider.doubleValue == 48)
            controller.setViewStyle(.column)
            #expect(slider.isHidden)
            controller.window?.close()
        }

        /// A window that keeps its path bar hidden shows it for as long as Option is held alone, as Finder
        /// does; with the bar switched on, Option changes nothing. (Where the address bar is in the
        /// toolbar. With the path along the window's foot the key shows the folders in the strip there:
        /// `holdingTheFoldersKeyShowsFindersPathBarInTheStrip`.)
        @Test func thePathBarShowsWhileOptionIsHeld() {
            let world = worldWithTheBarInTheToolbar { $0.showsPathBar = false }
            let (controller, _) = makeWindow(world)
            #expect(controller.pathBar.isHidden)
            controller.modifiersChanged([.option])
            #expect(!controller.pathBar.isHidden)
            // With another key it is a shortcut being pressed.
            controller.modifiersChanged([.option, .command])
            #expect(controller.pathBar.isHidden)
            controller.modifiersChanged([.option])
            #expect(!controller.pathBar.isHidden)
            controller.modifiersChanged([])
            #expect(controller.pathBar.isHidden)
            // The keyboard goes elsewhere while Option is down: the bar goes too.
            controller.modifiersChanged([.option])
            controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
            #expect(controller.pathBar.isHidden)
            // Switched on, it stays whatever the keys do.
            world.services.settings.update { $0.showsPathBar = true }
            #expect(!controller.pathBar.isHidden)
            controller.modifiersChanged([.option])
            controller.modifiersChanged([])
            #expect(!controller.pathBar.isHidden)
            controller.window?.close()
        }

        /// The Trim window on a real (silent, made-up) movie, in a window nobody can see: the system's player
        /// reads the movie and puts up its trimming handles; a file that is no movie is said and the window
        /// closes. Nothing is played. The part chosen is then written as a new clip beside the movie.
        @Test func theTrimWindowPutsUpThePlayersTrimmingHandles() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let movie = scratch.url.appendingPathComponent("clip.mov")
            try await TestMovies.make(at: movie)
            let world = TestWorld()
            world.windows.parksWindows = true
            let controller = TrimWindowController.begin(movie, services: world.services)
            #expect(TrimWindowController.open.contains { $0 === controller })
            #expect(await HiddenWindows.waitUntil(10) { controller.isTrimming || controller.couldNotTrim })
            #expect(controller.isTrimming && !controller.couldNotTrim)
            #expect(controller.playerView.player?.rate == 0)
            // The part between the handles, kept as a new clip.
            world.windows.answers = [.alertFirstButtonReturn]
            controller.keep(from: 0.5, to: 1.5)
            await controller.task?.value
            await world.operations.idle()
            #expect(FileManager.default.fileExists(atPath: scratch.url.appendingPathComponent("clip Trimmed.mov").path))
            #expect(world.feedback.errorSounds == 0)
            #expect(world.operations.undoManager.undoActionName == "Trim")
            #expect(!TrimWindowController.open.contains { $0 === controller })

            // A file that is no movie: said, and the window closes by itself.
            let fake = try scratch.file("fake.mov", Data("not a movie".utf8))
            let other = TrimWindowController.begin(fake, services: world.services)
            #expect(await HiddenWindows.waitUntil(10) { other.couldNotTrim })
            #expect(world.feedback.errorSounds == 1)
            #expect(!TrimWindowController.open.contains { $0 === other })
        }

        /// Add Password's sheet, in the words of the system's own "Encrypt PDF Documents": the password is
        /// typed twice, and the button can be pressed once both fields hold the same one.
        @Test func thePasswordSheetWantsThePasswordTwice() async throws {
            let form = PasswordSheet.Form()
            #expect(form.chosen == nil)
            form.password.stringValue = "open sesame"
            form.refresh()
            #expect(form.chosen == nil && form.note.stringValue.isEmpty)
            form.verify.stringValue = "open"
            form.refresh()
            #expect(form.chosen == nil && form.note.stringValue == "Passwords do not match.")
            form.verify.stringValue = "open sesame"
            form.refresh()
            #expect(form.chosen == "open sesame" && form.note.stringValue.isEmpty)

            let world = TestWorld()
            // Typed the same twice, then Add Password; and Cancel.
            world.windows.beforeAnswering = { alert in
                guard let form = alert.accessoryView as? PasswordSheet.Form else { return }
                #expect(alert.buttons.first?.isEnabled == false)
                form.password.stringValue = "s3cret"
                form.verify.stringValue = "s3cret"
                form.refresh()
                #expect(alert.buttons.first?.isEnabled == true)
            }
            world.windows.answers = [.alertFirstButtonReturn, .alertSecondButtonReturn]
            #expect(await PasswordSheet.ask(services: world.services, in: nil) == "s3cret")
            let asked = try #require(world.windows.asked.first)
            #expect(asked.messageText == "Add Password")
            #expect(asked.informativeText.hasPrefix("Enter a password to encrypt the PDF file(s)."))
            #expect(asked.buttons.map(\.title) == ["Add Password", "Cancel"])
            #expect(await PasswordSheet.ask(services: world.services, in: nil) == nil)
        }

        /// Trim's window asks how the part is to be kept: a new clip, or in the file's place. Cancel leaves
        /// the window open and writes nothing; a part that cannot be written is said with the alert sound.
        @Test func theTrimWindowAsksHowThePartIsKept() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            let url = URL(fileURLWithPath: "/fixtures/a/clip.mov")
            let question = TrimWindowController.question(for: url)
            #expect(question.messageText == "Keep the trimmed part as a new clip, or replace “clip.mov”?")
            #expect(question.buttons.map(\.title) == ["New Clip", "Cancel", "Replace"])

            let controller = TrimWindowController(url: url, services: world.services)
            #expect(controller.window.title == "clip.mov")
            world.windows.answers = [.alertSecondButtonReturn]
            controller.keep(from: 0, to: 1)
            await controller.task?.value
            #expect(world.windows.asked.count == 1)
            #expect(world.feedback.errorSounds == 0)
            // New Clip, for a movie that is not there: nothing can be written, which is said.
            world.windows.answers = [.alertFirstButtonReturn]
            controller.keep(from: 0, to: 1)
            await controller.task?.value
            #expect(world.feedback.errorSounds == 1)
            #expect(controller.playerView.player == nil)
        }

        /// Finder's Convert Image sheet: Format, Image Size and Preserve Metadata, the button named after the
        /// format. What it says is what the pictures are converted with; Cancel converts nothing.
        @Test func theConvertImageSheetSaysWhatToConvertTo() async throws {
            let form = ConvertImageSheet.Form()
            #expect(form.formats.itemTitles == ["JPEG", "PNG", "HEIF"])
            #expect(form.sizes.itemTitles == ["Small", "Medium", "Large", "Actual Size"])
            #expect(form.choice == ConvertImageSheet.Choice(format: .jpeg, size: .actual, keepsDetails: true))
            #expect(form.buttonTitle == "Convert to JPEG")
            form.formats.selectItem(withTitle: "HEIF")
            form.sizes.selectItem(withTitle: "Medium")
            form.keepsDetails.state = .off
            #expect(form.choice == ConvertImageSheet.Choice(format: .heif, size: .medium, keepsDetails: false))
            #expect(form.buttonTitle == "Convert to HEIF")

            let world = TestWorld()
            world.windows.beforeAnswering = { alert in
                (alert.accessoryView as? ConvertImageSheet.Form)?.formats.selectItem(withTitle: "PNG")
            }
            world.windows.answers = [.alertFirstButtonReturn, .alertSecondButtonReturn]
            let chosen = await ConvertImageSheet.ask(services: world.services, in: nil)
            #expect(chosen == ConvertImageSheet.Choice(format: .png, size: .actual, keepsDetails: true))
            #expect(world.windows.asked.first?.messageText == "Convert Image")
            #expect(world.windows.asked.first?.buttons.map(\.title) == ["Convert to JPEG", "Cancel"])
            #expect(await ConvertImageSheet.ask(services: world.services, in: nil) == nil)
        }

        /// View > Show Preview Options: Finder's small window, with a box for each line the preview can show
        /// for the kind of file previewed; a box switched off is remembered for that kind. It is offered
        /// while the preview is shown, and follows what is previewed.
        @Test func thePreviewOptionsWindowHasABoxForEachLineOfTheKindPreviewed() throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            let (controller, _) = makeWindow(world)
            let preview = try #require(controller.preview as? StubPreview)
            let item = NSMenuItem(title: "", action: #selector(BrowserWindowController.togglePreviewOptions(_:)), keyEquivalent: "")
            // Without the preview there is nothing to choose for.
            #expect(!controller.validateUserInterfaceItem(item))
            #expect(item.title == "Show Preview Options")
            controller.togglePreviewPane(nil)
            #expect(controller.validateUserInterfaceItem(item))
            controller.togglePreviewOptions(nil)
            let options = try #require(PreviewOptionsController.shared)
            #expect(options.isShown)
            #expect(options.panel?.title == "Preview Options")
            // Nothing previewed yet: it says what to do.
            #expect(options.boxes.isEmpty)
            #expect(!options.note.stringValue.isEmpty)
            // A file is previewed and its lines have been read.
            preview.previewOptions = (kind: "PDF document", captions: ["Title", "Authors", "Pages"])
            NotificationCenter.default.post(name: .previewOptionsDidChange, object: preview.viewController)
            #expect(options.kind == "PDF document")
            #expect(Set(options.boxes.keys) == ["Title", "Authors", "Pages"])
            #expect(options.boxes.values.allSatisfy { $0.state == .on })
            let authors = try #require(options.boxes["Authors"])
            authors.state = .off
            authors.sendAction(authors.action, to: authors.target)
            #expect(world.settings.current.previewHiddenLines == ["PDF document": ["Authors"]])
            // Shown again, the window says what is switched off.
            options.fill()
            #expect(options.boxes["Authors"]?.state == .off)
            let again = try #require(options.boxes["Authors"])
            again.state = .on
            again.sendAction(again.action, to: again.target)
            #expect(world.settings.current.previewHiddenLines.isEmpty)
            // The same item hides the window.
            #expect(controller.validateUserInterfaceItem(item) && item.title == "Hide Preview Options")
            controller.togglePreviewOptions(nil)
            #expect(!options.isShown)
            controller.window?.close()
        }

        /// Finder's Group By > Volume is offered where items of several disks are shown together: Computer,
        /// and the places that are searches. A disk is placed by its kind, anything else by its disk's name.
        @Test func volumeIsOfferedForGroupingWhereSeveralDisksItemsAreShown() throws {
            let world = TestWorld()
            let (controller, _) = makeWindow(world, at: "/fixtures/a")
            #expect(!controller.showsSeveralDisks && !controller.groupKeys.contains(.volume))
            controller.open(.computer)
            #expect(controller.showsSeveralDisks && controller.groupKeys.last == .volume)
            controller.open(.recents)
            #expect(controller.showsSeveralDisks && controller.groupKeys.contains(.volume))
            let item = NSMenuItem(title: "Volume", action: #selector(BrowserWindowController.groupBy(_:)), keyEquivalent: "")
            item.representedObject = GroupKey.volume.rawValue
            #expect(controller.validateUserInterfaceItem(item) && !item.isHidden)
            controller.open(.folder(URL(fileURLWithPath: "/fixtures/a", isDirectory: true)))
            #expect(!controller.validateUserInterfaceItem(item) && item.isHidden)
            controller.window?.close()

            // The kinds of disk, and the real startup disk and a folder of the system on it.
            #expect(VolumePlaces.kind(isStartup: true, isLocal: true, canBeTakenOut: false) == .startup)
            #expect(VolumePlaces.kind(isStartup: false, isLocal: true, canBeTakenOut: false) == .local)
            #expect(VolumePlaces.kind(isStartup: false, isLocal: true, canBeTakenOut: true) == .removable)
            #expect(VolumePlaces.kind(isStartup: false, isLocal: false, canBeTakenOut: true) == .remote)
            let places = VolumePlaces()
            #expect(places.place(for: .fixture("/", isDirectory: true)) == .startup)
            guard case .on(let name)? = places.place(for: .fixture("/System/Library", isDirectory: true)) else {
                Issue.record("a folder of the system is on a disk with a name")
                return
            }
            #expect(!name.isEmpty)
            #expect(places.place(for: .fixture("/fixtures/a/missing.txt")) == nil)
        }

        /// Finder's Group By > Shared By is offered where items are kept in iCloud (the folders of iCloud
        /// Drive, and Shared), in the menus and in View Options, and nowhere else; chosen, it groups.
        @Test func sharedByIsOfferedForGroupingWhereItemsAreKeptInICloud() throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            let (controller, files) = makeWindow(world, at: "/fixtures/a")
            let item = NSMenuItem(title: "Shared By", action: #selector(BrowserWindowController.groupBy(_:)), keyEquivalent: "")
            item.representedObject = GroupKey.sharedBy.rawValue
            #expect(!controller.showsCloudPlace)
            #expect(!controller.groupKeys.contains(.sharedBy))
            #expect(!controller.validateUserInterfaceItem(item) && item.isHidden)
            let bar = controller.toolbarController
            bar.optionIsHeld = { false }
            bar.menuNeedsUpdate(bar.sortMenu)
            #expect(!bar.sortMenu.items.map(\.title).contains("Shared By"))

            // A folder of iCloud Drive, and Shared.
            let cloud = controller.places.home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Work", isDirectory: true)
            controller.open(.folder(cloud))
            #expect(controller.showsCloudPlace)
            #expect(controller.groupKeys.last == .sharedBy)
            #expect(controller.validateUserInterfaceItem(item) && !item.isHidden)
            bar.menuNeedsUpdate(bar.sortMenu)
            #expect(bar.sortMenu.items.last?.title == "Shared By")
            controller.groupBy(item)
            #expect(controller.state.group == .sharedBy && files.group == .sharedBy)
            controller.toggleViewOptions(nil)
            let options = try #require(ViewOptionsController.shared)
            #expect((options.controls["Group By:"] as? NSPopUpButton)?.titleOfSelectedItem == "Shared By")
            options.hide()
            controller.open(.shared)
            #expect(controller.showsCloudPlace)
            // Elsewhere (a folder has its own grouping) it is in the menu only while it is the key in use, so
            // that it can be changed.
            controller.open(.folder(URL(fileURLWithPath: "/fixtures/a", isDirectory: true)))
            #expect(!controller.showsCloudPlace && !controller.groupKeys.contains(.sharedBy))
            controller.state.setGroup(.sharedBy)
            #expect(controller.groupKeys.contains(.sharedBy))
            controller.window?.close()
        }

        /// Sort By > None and Snap to Grid, Clean Up and Clean Up By are icon view's: offered only where
        /// the view has icons to put by hand, and passed on to it. Choosing a sort key again keeps the
        /// icons sorted.
        @Test func iconsArePutByHandFromTheSortByMenuAndCleanedUp() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            func item(_ title: String, _ action: Selector, _ object: String? = nil) -> NSMenuItem {
                let made = NSMenuItem(title: title, action: action, keyEquivalent: "")
                made.representedObject = object
                return made
            }
            let none = item("None", #selector(BrowserWindowController.arrangeIcons(_:)), "free")
            let snap = item("Snap to Grid", #selector(BrowserWindowController.arrangeIcons(_:)), "grid")
            let cleanUp = item("Clean Up", #selector(BrowserWindowController.cleanUp(_:)))
            let byKind = item("Kind", #selector(BrowserWindowController.cleanUpBy(_:)), "kind")
            // A view without icons to arrange: nothing is offered.
            #expect(!controller.validateUserInterfaceItem(none))
            #expect(!controller.validateUserInterfaceItem(cleanUp))
            // Icon view, kept sorted.
            files.iconPlacement = .sorted
            #expect(controller.validateUserInterfaceItem(none) && none.state == .off)
            #expect(!controller.validateUserInterfaceItem(cleanUp))
            #expect(!controller.validateUserInterfaceItem(byKind))
            controller.arrangeIcons(none)
            #expect(files.iconPlacement == .free)
            #expect(controller.validateUserInterfaceItem(none) && none.state == .on)
            #expect(controller.validateUserInterfaceItem(snap) && snap.state == .off)
            // No sort key is ticked while the icons are put by hand.
            let byName = item("Name", #selector(BrowserWindowController.sortBy(_:)), "name")
            #expect(controller.validateUserInterfaceItem(byName) && byName.state == .off)
            // Clean Up, which is Clean Up Selection while something is selected.
            #expect(controller.validateUserInterfaceItem(cleanUp) && cleanUp.title == "Clean Up")
            controller.cleanUp(cleanUp)
            files.userSelects([.fixture("/fixtures/a/a.txt")])
            #expect(controller.validateUserInterfaceItem(cleanUp) && cleanUp.title == "Clean Up Selection")
            controller.cleanUp(cleanUp)
            #expect(controller.validateUserInterfaceItem(byKind))
            controller.cleanUpBy(byKind)
            #expect(files.cleanUps == ["all", "selection", "by kind"])
            // The background's menu has Clean Up and Clean Up By now.
            #expect(ContextMenus.menu(for: [], in: controller).items.map(\.title).suffix(4) == ["Use Groups", "Clean Up", "Clean Up By", "Sort By"])
            // A sort key: sorted again, by that key, without flipping the direction it has.
            let ascending = controller.state.sort.ascending
            controller.sortBy(byName)
            #expect(files.iconPlacement == .sorted)
            #expect(controller.state.sort.key == .name && controller.state.sort.ascending == ascending)
            #expect(controller.validateUserInterfaceItem(byName) && byName.state == .on)
            controller.window?.close()
        }

        /// Use Groups and Group By reach the file view, which groups; the menu items show what is in force;
        /// a view put in the window later (another view style) starts with the grouping too. The toolbar's
        /// Group button lists what to group by, and with Option held what to sort by.
        @Test func useGroupsAndGroupByGroupTheFileView() throws {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            let use = NSMenuItem(title: "Use Groups", action: #selector(BrowserWindowController.toggleGroups(_:)), keyEquivalent: "")
            #expect(controller.validateUserInterfaceItem(use))
            #expect(use.state == .off)
            controller.toggleGroups(nil)
            #expect(files.group == .kind)
            #expect(controller.validateUserInterfaceItem(use))
            #expect(use.state == .on)
            let size = NSMenuItem(title: "Size", action: #selector(BrowserWindowController.groupBy(_:)), keyEquivalent: "")
            size.representedObject = GroupKey.size.rawValue
            #expect(controller.validateUserInterfaceItem(size))
            #expect(size.state == .off)
            controller.groupBy(size)
            #expect(files.group == .size)
            #expect(controller.validateUserInterfaceItem(size))
            #expect(size.state == .on)
            // The background's menu has Group By while there are groups.
            #expect(ContextMenus.menu(for: [], in: controller).items.map(\.title).suffix(3) == ["Use Groups", "Group By", "Sort By"])
            // The toolbar's Group button.
            let bar = controller.toolbarController
            bar.optionIsHeld = { false }
            bar.menuNeedsUpdate(bar.sortMenu)
            // (The first item is the button's title, which the system never shows.)
            #expect(bar.sortMenu.items.map(\.title) == ["", "None", "", "Name", "Kind", "Application", "Date Last Opened", "Date Added",
                                                         "Date Modified", "Date Created", "Size", "Tags"])
            #expect(bar.sortMenu.items.filter { $0.state == .on }.map(\.title) == ["Size"])
            #expect(bar.sortMenu.item(withTitle: "Tags")?.action == #selector(BrowserWindowController.groupBy(_:)))
            bar.optionIsHeld = { true }
            bar.menuNeedsUpdate(bar.sortMenu)
            #expect(bar.sortMenu.items.map(\.title) == ["", "Name", "Kind", "Date Last Opened", "Date Added", "Date Modified", "Date Created", "Size", "Tags"])
            #expect(bar.sortMenu.item(withTitle: "Size")?.action == #selector(BrowserWindowController.sortBy(_:)))
            // Another view style: the new view is grouped from the start.
            controller.viewAsList(nil)
            #expect(stubContent(of: controller)?.group == .size)
            let none = NSMenuItem(title: "None", action: #selector(BrowserWindowController.groupBy(_:)), keyEquivalent: "")
            none.representedObject = GroupKey.none.rawValue
            controller.groupBy(none)
            #expect(stubContent(of: controller)?.group == GroupKey.none)
            controller.window?.close()
        }

        /// The key itself, as it reaches the window: the key in C's place with Option alone (the Mac's own
        /// Option key; under most layouts it types a letter, which a file view would take for a name being
        /// typed) or with Control alone. The window takes it before any view does, as Finder's Option-Command-C. While text is being edited
        /// the key is the text's.
        @Test func theCopyPathKeyCopiesThePathWhateverHasTheKeyboard() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let (controller, files) = makeBrowser(world, at: "/fixtures/a")
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1000, height: 600))
            await HiddenWindows.settle(0.2)
            let report = FileItem.fixture("/fixtures/a/Quarterly report.pdf")
            files.userSelects([report])
            func clear() {
                world.pasteboard.clearContents()
                world.pasteboard.setString("kept", forType: .string)
            }
            // Option-C: "ç" under the layouts that have it, a dead key (no character at all) under others.
            for typed in ["ç", ""] {
                clear()
                HiddenWindows.key(typed, keyCode: 8, modifiers: [.option], in: window)
                #expect(world.pasteboard.string(forType: .string) == "/fixtures/a/Quarterly report.pdf", "Option-C typing “\(typed)”")
            }
            // Control-C.
            clear()
            HiddenWindows.key("\u{3}", keyCode: 8, modifiers: [.control], in: window)
            #expect(world.pasteboard.string(forType: .string) == "/fixtures/a/Quarterly report.pdf")
            // Nothing selected: the folder shown.
            files.userSelects([])
            HiddenWindows.key("ç", keyCode: 8, modifiers: [.option], in: window)
            #expect(world.pasteboard.string(forType: .string) == "/fixtures/a")
            // Other keys are not it: C alone, with Command, with Option and Shift, another key with Option.
            // (Asked of the rule itself: a key nothing takes would end as the window's alert sound.)
            files.userSelects([report])
            #expect(!BrowserWindowController.isCopyPathKey(keyCode: 2, modifiers: [.option]))
            #expect(!BrowserWindowController.isCopyPathKey(keyCode: 8, modifiers: [.option, .shift]))
            #expect(BrowserWindowController.isCopyPathKey(keyCode: 8, modifiers: [.option, .capsLock]))
            #expect(BrowserWindowController.isCopyPathKey(keyCode: 8, modifiers: [.control]))
            #expect(!BrowserWindowController.isCopyPathKey(keyCode: 8, modifiers: []))
            #expect(!BrowserWindowController.isCopyPathKey(keyCode: 8, modifiers: [.command]))
            #expect(!BrowserWindowController.isCopyPathKey(keyCode: 8, modifiers: [.command, .option]))
            #expect(!BrowserWindowController.isCopyPathKey(keyCode: 8, modifiers: [.control, .option]))
            // While the path is being edited, Option-C is a letter of the text.
            controller.addressBar.beginEditing()
            #expect(controller.addressBar.isEditing)
            clear()
            HiddenWindows.key("ç", keyCode: 8, modifiers: [.option], in: window)
            #expect(world.pasteboard.string(forType: .string) == "kept")
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }

        /// A smart folder (a `.savedSearch` file) opens here as a place titled with its name, not in Finder.
        @Test func aSmartFolderOpensHereAsAPlace() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            let smart = FileItem.fixture("/fixtures/a/PDF reports.savedSearch")
            files.userOpens([smart])
            #expect(controller.location == .savedSearch(smart.url))
            #expect(world.workspace.opened.isEmpty)
            #expect(controller.window?.title == "PDF reports")
            #expect(controller.location.isSearch)
        }

        @Test func aTypedFolderIsShownAndTheFileViewGetsTheKeyboard() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            controller.addressBar(controller.addressBar, didCommit: .folder("/fixtures/typed"))
            #expect(controller.location == place("/fixtures/typed"))
            #expect(files.focusCount == 1)
            controller.addressBarDidCancel(controller.addressBar)
            #expect(files.focusCount == 2)
        }

        @Test func aTypedFileShowsItsFolderWithTheFileSelected() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            controller.addressBar(controller.addressBar, didCommit: .item(folder: "/fixtures/docs", item: "report.pdf"))
            #expect(controller.location == place("/fixtures/docs"))
            #expect(files.shown.last?.selecting.map(\.path) == ["/fixtures/docs/report.pdf"])
        }

        @Test func enclosingFolderGoesUpAndSelectsTheFolderJustLeft() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world, at: "/fixtures/a/b")
            controller.goToEnclosingFolder(nil)
            #expect(controller.location == place("/fixtures/a"))
            #expect(files.shown.last?.selecting.map(\.path) == ["/fixtures/a/b"])
        }

        @Test func movingInsideTheFileViewAddsAStepButAFolderThatMovedDoesNot() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            files.userBrowses(to: place("/fixtures/a/deeper"))
            #expect(controller.addressBar.content == .path("/fixtures/a/deeper"))
            #expect(controller.history.backList.map(\.location) == [place("/fixtures/a")])
            files.folderMoved(to: place("/fixtures/a/renamed"))
            #expect(controller.addressBar.content == .path("/fixtures/a/renamed"))
            #expect(controller.window?.title == "renamed")
            #expect(controller.history.backList.map(\.location) == [place("/fixtures/a")])
        }

        @Test func aSidebarRowShowsItsPlaceAndTheSidebarIsToldWhereTheWindowIs() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            let sidebar = world.components.sidebars[0]
            #expect(sidebar.current == [place("/fixtures/a")])
            sidebar.userChooses(place("/fixtures/favourite"))
            #expect(controller.location == place("/fixtures/favourite"))
            #expect(controller.history.backList.map(\.location) == [place("/fixtures/a")])
            #expect(sidebar.current.last == place("/fixtures/favourite"))
            #expect(files.focusCount == 1)
            sidebar.userChooses(.recents)
            #expect(controller.addressBar.content == .place("Recents"))
        }

        @Test func inColumnViewTheSidebarShowsWhereTheColumnsStart() {
            let world = TestWorld()
            world.places.roots = [URL(fileURLWithPath: "/fixtures", isDirectory: true)]
            let (controller, _) = makeWindow(world)
            let sidebar = world.components.sidebars[0]
            // In icon and list view the row is the place's own.
            #expect(sidebar.current.last == place("/fixtures/a"))
            // In column view it is the favourite or disk the columns start from, as in Finder.
            controller.setViewStyle(.column)
            #expect(sidebar.current.last == place("/fixtures"))
            controller.open(place("/fixtures/a/deeper"))
            #expect(sidebar.current.last == place("/fixtures"))
            controller.setViewStyle(.list)
            #expect(sidebar.current.last == place("/fixtures/a/deeper"))
            // A place that is not a folder is itself in every view.
            controller.open(.recents)
            controller.setViewStyle(.column)
            #expect(sidebar.current.last == .recents)
        }

        @Test func aPlaceThatIsNotAFolderShowsItsNameInTheAddressBar() {
            let world = TestWorld()
            let (controller, _) = makeWindow(world)
            controller.open(.recents)
            #expect(controller.addressBar.content == .place("Recents"))
            #expect(controller.window?.title == "Recents")
            #expect(controller.window?.representedURL == nil)
        }

        @Test func recentsIsShownNewestOpenedFirstAndFoldersKeepTheirOwnOrder() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            let folder = controller.location
            controller.state.chooseSort(by: .size)
            let folderSort = controller.state.sort
            #expect(files.sort == folderSort)
            controller.open(.recents)
            // The order is set before the place is shown, so Recents is never listed in the folder's order.
            #expect(files.sort == SortRule(key: .dateLastOpened, ascending: false, foldersFirst: false))
            // Another folder has its own order (nothing was chosen for it: by name), and the first folder
            // is by size again.
            controller.open(place("/fixtures/favourite"))
            #expect(files.sort.key == .name)
            controller.open(folder)
            #expect(files.sort == folderSort)
            // Back to Recents through the history: its order again.
            controller.goBack(nil)
            controller.goBack(nil)
            #expect(controller.location == .recents)
            #expect(files.sort.key == .dateLastOpened)
        }

        @Test func closingTheWindowClosesTheFileViewAndTheManagerForgetsIt() {
            let world = TestWorld()
            let manager = WindowManager(services: world.services)
            let controller = manager.newWindow(at: place("/fixtures/a"))
            #expect(world.windows.shown.count == 1)
            #expect(manager.controllers.count == 1)
            controller.window?.close()
            #expect(world.components.contentViews[0].closeCount == 1)
            #expect(manager.controllers.isEmpty)
        }

        @Test func menuItemsAreOffWhenTheyCannotDoAnything() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world, at: "/")
            func isOn(_ action: Selector) -> Bool {
                controller.validateUserInterfaceItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
            }
            #expect(!isOn(#selector(BrowserWindowController.goBack(_:))))
            #expect(!isOn(#selector(BrowserWindowController.goToEnclosingFolder(_:))))   // "/" has no enclosing folder
            #expect(!isOn(#selector(BrowserWindowController.openSelection(_:))))
            controller.open(place("/fixtures/a"))
            files.userSelects([.fixture("/fixtures/a/x.txt")])
            #expect(isOn(#selector(BrowserWindowController.goBack(_:))))
            #expect(isOn(#selector(BrowserWindowController.goToEnclosingFolder(_:))))
            #expect(isOn(#selector(BrowserWindowController.openSelection(_:))))
        }

        // MARK: In a real (parked) window

        /// Network is a page of the window, as AirDrop is: going there swaps the file view for it, and
        /// opening a computer connects with macOS's own sign-in and shows what it shares. Nothing is handed
        /// to Finder.
        @Test func networkIsAPageOfItsOwnAndOpeningAComputerConnects() async throws {
            let world = TestWorld()
            let network = ScriptedNetwork()
            world.services.network = network
            let share = URL(fileURLWithPath: "/Volumes/Share", isDirectory: true)
            world.servers.answer = .success([share])
            let (controller, _) = makeWindow(world)
            controller.goToNetwork(nil)
            #expect(controller.location == .network)
            let page = try #require(controller.content as? NetworkViewController)
            #expect(controller.window?.title == "Network")
            #expect(world.workspace.opened.isEmpty)
            network.send(.computers([NetworkComputer(name: "nas")]))
            #expect(await HiddenWindows.waitUntil { page.computers.count == 1 })
            page.collection.selectionIndexPaths = [IndexPath(item: 0, section: 0)]
            controller.openSelection(nil)
            #expect(await HiddenWindows.waitUntil { controller.location == .folder(share) })
            #expect(world.servers.mounted.map(\.absoluteString) == ["smb://nas._smb._tcp.local"])
            // Gone from the page, the window shows files again.
            #expect(!(controller.content is NetworkViewController))
            // Typed as a place's name, it is the page too.
            controller.addressBar(controller.addressBar, didCommitPlace: .network)
            #expect(controller.location == .network)
            #expect(world.workspace.opened.isEmpty)
            controller.window?.close()
        }

        @Test func galleryViewHasAPreviewPaneOfItsOwn() async throws {
            // Finder's gallery shows its preview column at the right from the start, 250 points wide, apart
            // from the preview pane of the other views (seen 2026-11-26).
            var hidden = BrowserSettings()
            hidden.showsPreviewPane = false
            let world = TestWorld(settings: hidden)
            let (controller, _) = makeWindow(world)
            controller.setViewStyle(.column)
            #expect(controller.previewItem.isCollapsed)
            controller.setViewStyle(.gallery)
            #expect(!controller.previewItem.isCollapsed)
            controller.setViewStyle(.column)
            #expect(controller.previewItem.isCollapsed)
            controller.window?.close()

            // Its switch is its own: hidden in the gallery, the other views' pane stays as it was, shown.
            var shown = BrowserSettings()
            shown.showsPreviewPane = true
            let other = TestWorld(settings: shown)
            let (second, _) = makeWindow(other)
            second.setViewStyle(.gallery)
            #expect(!second.previewItem.isCollapsed)
            second.togglePreviewPane(nil)
            #expect(second.previewItem.isCollapsed)
            #expect(other.settings.current.galleryShowsPreview == false)
            #expect(other.settings.current.showsPreviewPane == true)
            second.setViewStyle(.list)
            #expect(!second.previewItem.isCollapsed)
            second.setViewStyle(.gallery)
            #expect(second.previewItem.isCollapsed)
            #expect(BrowserWindowController.showsPreviewPane(in: .gallery, settings: other.settings.current) == false)
            second.window?.close()
        }

        @Test func theAddressBarSitsInTheToolbarAndTakesTheFreeWidth() async throws {
            defer { HiddenWindows.closeAll() }
            let world = worldWithTheBarInTheToolbar()
            let (controller, _) = makeWindow(world)
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay)
            #expect(window.toolbar?.items.map(\.itemIdentifier) == BrowserToolbarController.defaultItems)
            #expect(controller.toolbarController.toolbarImmovableItemIdentifiers(try #require(window.toolbar)) == [BrowserToolbarController.address])
            var widths: [CGFloat] = []
            for width in [700, 1000, 1400, 2000] as [CGFloat] {
                window.setContentSize(NSSize(width: width, height: 500))
                await HiddenWindows.settle(0.2)
                widths.append(controller.addressBar.view.frame.width)
            }
            print("address bar widths at window widths 700/1000/1400/2000: \(widths)")
            #expect(widths.allSatisfy { $0 >= BrowserToolbarController.addressMinimumWidth })
            #expect(widths == widths.sorted() && (widths.last ?? 0) > (widths.first ?? 0) + 800)
            try HiddenWindows.checkNothingVisible()
        }

        @Test func aSlashTypedInTheFileViewStartsAPathInTheAddressBar() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay)
            files.userTypes(pathStart: "/")
            #expect(await HiddenWindows.waitUntil { controller.addressBar.isEditing })
            #expect(controller.addressBar.field.currentEditor()?.string == "/")
        }

        @Test func focusingTheAddressBarPutsTheInsertionPointAfterTheFullPath() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let (controller, _) = makeWindow(world, at: "/fixtures/some/folder")
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay)
            controller.focusAddressBar(nil)
            #expect(await HiddenWindows.waitUntil { controller.addressBar.isEditing })
            let editor = try #require(controller.addressBar.field.currentEditor())
            #expect(editor.string == "/fixtures/some/folder")
            #expect(editor.selectedRange == NSRange(location: ("/fixtures/some/folder" as NSString).length, length: 0))
        }

        // MARK: Search

        @Test func typingInTheSearchFieldStartsOneSearchOnceTypingPauses() async throws {
            let world = TestWorld()
            let controller = BrowserWindowController(services: world.services, location: place("/fixtures/a"))
            controller.searchDelay = .milliseconds(150)
            controller.initialSearchScope = { .currentFolder }
            for typed in ["r", "re", "rep", "repo"] { controller.searchFieldTextChanged(typed) }
            // Nothing yet: typing has not paused.
            #expect(controller.location == place("/fixtures/a"))
            #expect(await HiddenWindows.waitUntil(3) { controller.location != self.place("/fixtures/a") })
            let folder = URL(fileURLWithPath: "/fixtures/a", isDirectory: true)
            #expect(controller.location == .search("repo", .folder(folder)))
            // One search was shown, not one per key.
            let searches = world.components.contentViews[0].shown.filter { if case .search = $0.location { return true } else { return false } }
            #expect(searches.count == 1)
            #expect(controller.addressBar.content == .place("Searching “a”"))
            // The scope bar offers both places, the folder selected, and "Other…" after them.
            #expect(controller.scopeBar.choices.segmentCount == 3)
            #expect(controller.scopeBar.choices.label(forSegment: 1) == "“a”")
            #expect(controller.scopeBar.choices.label(forSegment: 2) == "Other…")
            #expect(controller.scopeBar.choices.selectedSegment == 1)
            // The other place: the same words on the whole Mac, without a new step in the history.
            controller.searchIn(.thisMac)
            #expect(controller.location == .search("repo", .thisMac))
            #expect(controller.scopeBar.choices.selectedSegment == 0)
            #expect(controller.history.backList.map(\.location) == [place("/fixtures/a")])
            // Emptying the field goes back to where the search started.
            controller.searchFieldTextChanged("")
            #expect(controller.location == place("/fixtures/a"))
            #expect(!controller.history.canGoBack)
            controller.window?.close()
        }

        /// The scope bar's "Other…": the user chooses places, and the search runs in them; the segment
        /// then reads as the place, or as their number. "Network" is offered while a server is connected.
        @Test func aSearchCanLookInPlacesOfTheUsersChoosingAndOnTheConnectedServers() async throws {
            let world = TestWorld()
            let controller = BrowserWindowController(services: world.services, location: place("/fixtures/a"))
            let sidebar = world.components.sidebars[0]
            controller.initialSearchScope = { .thisMac }
            controller.search("notes")
            let bar = controller.scopeBar
            #expect(bar.shownChoices == [.thisMac, .folder(URL(fileURLWithPath: "/fixtures/a", isDirectory: true)), .other])

            // Cancelled: the search stays where it is.
            bar.choose(segment: 2)
            await controller.searchPlacesChoice?.value
            #expect(world.windows.folderQuestions == ["Choose the places to search."])
            #expect(controller.location == .search("notes", .thisMac))
            #expect(bar.choices.selectedSegment == 0)

            // One place chosen.
            let projects = URL(fileURLWithPath: "/fixtures/Projects", isDirectory: true)
            let photos = URL(fileURLWithPath: "/fixtures/Photos", isDirectory: true)
            world.windows.chosenFolders = [[projects]]
            bar.choose(segment: 2)
            await controller.searchPlacesChoice?.value
            #expect(controller.location == .search("notes", .places([projects])))
            #expect(bar.choices.label(forSegment: 2) == "“Projects”")
            #expect(bar.choices.selectedSegment == 2)
            #expect(controller.addressBar.content == .place("Searching “Projects”"))
            #expect(LiveSources.searchRequest(text: "notes", area: .places([projects]), filter: nil)?.scopes == ["/fixtures/Projects"])
            // Several.
            world.windows.chosenFolders = [[projects, photos]]
            bar.choose(segment: 2)
            await controller.searchPlacesChoice?.value
            #expect(controller.location == .search("notes", .places([projects, photos])))
            #expect(bar.choices.label(forSegment: 2) == "2 Places")
            #expect(controller.addressBar.content == .place("Searching 2 Places"))
            // The history has one step for the whole search, as for any change of where it looks.
            #expect(controller.history.backList.map(\.location) == [place("/fixtures/a")])

            // A server is connected: "Network" is offered, and searches the servers' volumes.
            sidebar.hasServerVolumes = true
            controller.searchIn(.thisMac)
            #expect(bar.shownChoices == [.thisMac, .folder(URL(fileURLWithPath: "/fixtures/a", isDirectory: true)), .network, .other])
            bar.choose(segment: 2)
            #expect(controller.location == .search("notes", .network))
            #expect(bar.choices.selectedSegment == 2)
            #expect(controller.addressBar.content == .place("Searching “Network”"))
            #expect(LiveSources.searchRequest(text: "notes", area: .network, filter: nil)?.scopes == ["kMDQueryScopeNetwork"])
            controller.window?.close()
        }

        /// A search in chosen places, or on the servers, comes back with the session as it was.
        @Test func aSearchInChosenPlacesIsWrittenDownAndReadBack() {
            let projects = URL(fileURLWithPath: "/fixtures/Projects", isDirectory: true)
            let photos = URL(fileURLWithPath: "/fixtures/Photos", isDirectory: true)
            for location in [Location.search("notes", .places([projects, photos])), .search("notes", .network),
                             .search("notes", .folder(projects)), .search("notes", .thisMac)] {
                #expect(SessionSnapshot.Place(location).location == location)
            }
        }

        @Test func aSearchStartsOnTheWholeMacWhenFindersSettingSaysSo() {
            let world = TestWorld()
            let controller = BrowserWindowController(services: world.services, location: place("/fixtures/a"))
            controller.initialSearchScope = { .thisMac }
            controller.search("  notes  ")
            #expect(controller.location == .search("notes", .thisMac))
            #expect(controller.scopeBar.choices.segmentCount == 3)
            #expect(controller.scopeBar.choices.selectedSegment == 0)
            #expect(controller.scopeBar.note.isEmpty)
            // Keywords Explorer reads say nothing; one it does not read yet is said.
            controller.search("kind:pdf notes")
            #expect(controller.scopeBar.note.isEmpty)
            controller.search("date:today notes")
            #expect(controller.scopeBar.note.isEmpty)
            controller.search("created:today notes")
            #expect(controller.scopeBar.note.isEmpty)
            controller.search("title:today notes")
            #expect(controller.scopeBar.note == "“title:” is searched as a plain word for now.")
            controller.window?.close()
        }

        /// Criteria rows under the scope bar: they narrow the search (without words too), go with it in the
        /// history, and are dropped with it; the field emptied with its button ends the search, rows and all.
        @Test func criteriaRowsNarrowTheSearchAndComeBackWithIt() async throws {
            let world = TestWorld()
            let controller = BrowserWindowController(services: world.services, location: place("/fixtures/a"))
            controller.searchDelay = .milliseconds(10)
            controller.initialSearchScope = { .thisMac }
            controller.search("report")
            let rows = SearchCriterion.all([.kind(.pdf), .date(.lastOpened, .withinLast(7, .days)),
                                            .any([.name(.contains, "draft"), .attribute("kMDItemUserTags", .text(.isExactly, "Red"))])])
            controller.scopeBar.criteria.show(rows)
            #expect(controller.scopeBar.criteria.criterion == rows)
            controller.applyCriteria()
            let filter = try #require(rows.filter())
            #expect(controller.location == .search("report", .thisMac, filter))
            // The search that runs: the typed words and the rows together.
            let request = try #require(LiveSources.searchRequest(text: "report", area: .thisMac, filter: filter))
            #expect(request.rawQuery == "((** = \"report*\"cdw)) && (\(filter.query))")

            // The words typed away: the rows alone go on searching.
            controller.searchFieldTextChanged("")
            #expect(controller.location == .search("", .thisMac, filter))
            #expect(LiveSources.searchRequest(text: "", area: .thisMac, filter: filter)?.rawQuery == filter.query)

            // Somewhere else and back: the rows come back with the search.
            controller.open(place("/fixtures/c"))
            #expect(controller.scopeBar.criteria.criterion == nil)
            controller.goBack(nil)
            #expect(controller.location == .search("", .thisMac, filter))
            #expect(controller.scopeBar.criteria.criterion == rows)

            // A row typed into changes the search once typing pauses.
            controller.scopeBar.criteria.removeAllRows()
            #expect(await HiddenWindows.waitUntil(3) { controller.location == .search("", .thisMac, nil) })

            // The field emptied with its button: the search ends.
            controller.searchFieldCommitted("")
            #expect(controller.location == place("/fixtures/a"))
            controller.window?.close()
        }

        /// Edit > Search by Name…: a search here with a row "Name matches" and nothing typed yet; once a
        /// name is typed in the row, only names are searched. In a search already, the row is added to it.
        @Test func searchByNameStartsASearchWithANameRow() async throws {
            let world = TestWorld()
            let controller = BrowserWindowController(services: world.services, location: place("/fixtures/a"))
            controller.searchDelay = .milliseconds(10)
            controller.initialSearchScope = { .currentFolder }
            controller.searchByName(nil)
            #expect(controller.location == .search("", .folder(URL(fileURLWithPath: "/fixtures/a", isDirectory: true))))
            let editor = controller.scopeBar.criteria
            #expect(editor.ruleEditor.numberOfRows == 1)
            // Nothing typed yet: the row asks for nothing.
            #expect(editor.criterion?.filter() == nil)
            let fields = editor.ruleEditor.displayValues(forRow: 0).compactMap { $0 as? NSTextField }.filter { $0.isEditable }
            let field = try #require(fields.first)
            field.stringValue = "budget"
            // (What the field tells its delegate, the editor, as a key is typed.)
            editor.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
            // (The editor reads its top rows as one "all of" group.)
            #expect(await HiddenWindows.waitUntil(3) { editor.criterion == .all([.name(.matches, "budget")]) })
            let filter = try #require(SearchCriterion.all([.name(.matches, "budget")]).filter())
            #expect(await HiddenWindows.waitUntil(3) { controller.location == .search("", .folder(URL(fileURLWithPath: "/fixtures/a", isDirectory: true)), filter) })
            // Again in the search: a second row.
            controller.searchByName(nil)
            #expect(editor.ruleEditor.numberOfRows == 2)
            controller.window?.close()
        }

        /// "Other…" in a row: the window lists every attribute (the system's and the rows that are none of
        /// its), the one chosen becomes the row's, and it stays in the pop-up for this window, for the
        /// next ones and for the next launch. Rows that say what is included change how the search runs.
        @Test func otherListsEveryAttributeAndTheOneChosenStaysInThePopUp() async throws {
            let world = TestWorld()
            let authors = SearchAttribute(name: "kMDItemAuthors", title: "Authors", summary: "Authors of this item", value: .text)
            let size = SearchAttribute(name: "kMDItemFSSize", title: "File size", summary: "Logical size of the file on disk in bytes", value: .number)
            world.services.searchAttributes = { [authors, size] }
            let controller = BrowserWindowController(services: world.services, location: place("/fixtures/a"))
            controller.searchDelay = .milliseconds(10)
            controller.initialSearchScope = { .thisMac }
            controller.search("report")
            let editor = controller.scopeBar.criteria
            editor.addRow()

            var listed: [String] = []
            var found: [String] = []
            world.windows.answers = [.alertFirstButtonReturn]
            world.windows.beforeAnswering = { alert in
                guard let list = alert.accessoryView as? AttributeListView else { return }
                listed = list.shown.map(\.title)
                list.filter("size")
                found = list.shown.map(\.name)
                list.filter("")
                list.setInMenu("explorer.fileExtension", true)
                list.select(named: "kMDItemAuthors")
            }
            controller.chooseSearchAttribute(forRow: 0)
            #expect(await HiddenWindows.waitUntil(5) { editor.menuAttributes.count == 2 })
            // The system's attributes and the special rows, by name.
            #expect(listed == ["Authors", "File extension", "File size", "Raw Query", "Spotlight items", "System files"])
            #expect(found == ["kMDItemFSSize"])
            #expect(world.windows.asked.last?.messageText == "Select a search attribute")
            // The box that was ticked and the attribute chosen are in the pop-up, and saved.
            #expect(editor.menuAttributes.map(\.name) == ["explorer.fileExtension", "kMDItemAuthors"])
            #expect(world.services.settings.current.searchMenuAttributes.map(\.name) == ["explorer.fileExtension", "kMDItemAuthors"])
            #expect(editor.criterion == .all([.attribute("kMDItemAuthors", .text(.matches, ""))]))
            // A window opened afterwards has them in its pop-up too.
            let second = BrowserWindowController(services: world.services, location: place("/fixtures/a"))
            #expect(second.scopeBar.criteria.menuAttributes.map(\.name) == ["explorer.fileExtension", "kMDItemAuthors"])
            second.window?.close()

            // Cancel: the row is about Kind again, and nothing changes in the pop-up.
            editor.addRow()
            world.windows.answers = [.alertSecondButtonReturn]
            world.windows.beforeAnswering = { alert in (alert.accessoryView as? AttributeListView)?.setInMenu("kMDItemFSSize", true) }
            controller.chooseSearchAttribute(forRow: 1)
            #expect(await HiddenWindows.waitUntil(5) { world.windows.asked.count == 2 })
            await HiddenWindows.settle(0.1)
            #expect(editor.menuAttributes.count == 2)

            // "System files are included": the search runs without the filter; "Spotlight items are
            // included": without the part of it that leaves out mail messages, contacts and chats.
            editor.show(.all([.kind(.pdf), .systemFiles(true)]))
            controller.applyCriteria()
            guard case .search(let words, let area, let filter, _) = controller.location else {
                Issue.record("not a search")
                return
            }
            #expect(filter?.includesSystemFiles == true)
            let unfiltered = try #require(LiveSources.searchRequest(text: words, area: area, filter: filter))
            #expect(!unfiltered.appliesFinderFilter)
            #expect(unfiltered.queryString == unfiltered.rawQuery)
            editor.show(.all([.spotlightItems(true)]))
            controller.applyCriteria()
            guard case .search(_, _, let nonFiles, _) = controller.location else { return }
            let request = try #require(LiveSources.searchRequest(text: "report", area: .thisMac, filter: nonFiles))
            #expect(request.appliesFinderFilter && request.includesSpotlightItems)
            #expect(request.rawQuery == "(** = \"report*\"cdw)")
            #expect(request.queryString.contains("MDSystemFile") && !request.queryString.contains("com.apple.mail.emlx"))
            controller.window?.close()
        }

        /// The rows' editor shows every kind of row and reads it back as it was.
        @Test func everyKindOfRowIsShownAndReadBack() {
            let editor = SearchCriteriaEditor()
            let rows = SearchCriterion.all([
                .kind(.folders), .contentType("com.apple.application"), .contentType("public.archive"), .kindNamed("jpeg"),
                // The second pop-up of Image, Music and Text.
                .kind(.images), .contentType("public.png"), .contentType("public.plain-text"), .kind(.music), .contentType("public.text"),
                .name(.beginsWith, "Inv"), .name(.isNot, "x"), .contents("total"),
                // Rows taken from "Other…".
                .fileExtension("key"), .rawQuery("kMDItemFSSize > 1000"),
                .attribute("kMDItemUserTags", .text(.isExactly, "Work")), .attribute("kMDItemAuthors", .text(.contains, "kim")),
                .attribute("kMDItemFSSize", .number(.isGreaterThan, 1_500_000)), .attribute("kMDItemPixelHeight", .number(.equals, 1080)),
                .attribute("kMDItemDueDate", .date(.thisWeek)), .attribute("kMDItemHasAlphaChannel", .flag(true)),
                .visibility(.either), .label(6), .systemFiles(true), .spotlightItems(false),
                .date(.modified, .thisWeek), .date(.created, .withinLast(3, .months)),
                .none([.date(.lastOpened, .today), .name(.isExactly, "x")]),
            ])
            editor.show(rows)
            #expect(editor.criterion == rows)
            #expect(editor.height == CGFloat(29) * editor.ruleEditor.rowHeight)
            // The attributes those rows are about joined the pop-up, each once.
            #expect(Set(editor.menuAttributes.map(\.name)) == [
                "explorer.fileExtension", "explorer.rawQuery", "kMDItemUserTags", "kMDItemAuthors", "kMDItemFSSize", "kMDItemPixelHeight",
                "kMDItemDueDate", "kMDItemHasAlphaChannel", "kMDItemFSInvisible", "kMDItemFSLabel", "explorer.systemFiles",
                "explorer.spotlightItems",
            ])
            #expect(editor.menuAttributes.count == 12)
            // A tag row from an earlier search is shown as the Tags attribute's row.
            editor.show(.all([.tag("Red")]))
            #expect(editor.criterion == .all([.attribute("kMDItemUserTags", .text(.isExactly, "Red"))]))
            // A row added by "+" is Finder's first one, "Kind is Any", which asks for nothing.
            editor.show(nil)
            editor.addRow()
            #expect(editor.ruleEditor.numberOfRows == 1)
            #expect(editor.criterion == nil)
            // Option-click on "+": a group with one row in it.
            editor.addRow(group: true)
            #expect(editor.ruleEditor.numberOfRows == 3)
            #expect(editor.ruleEditor.rowType(forRow: 1) == .compound)
            // A criterion no row can show (a kind Finder's pop-up does not list) is shown as Raw Query.
            editor.show(.all([.kind(.fonts)]))
            #expect(editor.ruleEditor.numberOfRows == 1)
            #expect(editor.criterion == .all([.rawQuery(SpotlightQueries.kind(.fonts))]))

            // "Other…" chosen in a row asks for an attribute, once; the one given becomes the row's and
            // stays in the pop-up; nothing chosen puts the row back to Kind.
            editor.show(nil)
            editor.menuAttributes = []
            var asked: [Int] = []
            var saved: [[String]] = []
            editor.onOther = { asked.append($0) }
            editor.onMenuChange = { saved.append($0.map(\.name)) }
            editor.addRow()
            editor.ruleEditor.setCriteria([editor.other], andDisplayValues: [NSMenuItem(title: "Other…", action: nil, keyEquivalent: "")], forRowAt: 0)
            NotificationCenter.default.post(name: NSRuleEditor.rowsDidChangeNotification, object: editor.ruleEditor)
            NotificationCenter.default.post(name: NSRuleEditor.rowsDidChangeNotification, object: editor.ruleEditor)
            #expect(asked == [0])
            #expect(editor.criterion == nil)
            let authors = SearchAttribute(name: "kMDItemAuthors", title: "Authors", summary: "Authors of this item", value: .text)
            editor.useAttribute(authors, forRow: 0)
            #expect(editor.criterion == .all([.attribute("kMDItemAuthors", .text(.matches, ""))]))
            #expect(editor.menuAttributes == [authors])
            #expect(saved == [["kMDItemAuthors"]])
            #expect(editor.usesAttribute(named: "kMDItemAuthors"))
            editor.addRow()
            editor.ruleEditor.setCriteria([editor.other], andDisplayValues: [NSMenuItem(title: "Other…", action: nil, keyEquivalent: "")], forRowAt: 1)
            NotificationCenter.default.post(name: NSRuleEditor.rowsDidChangeNotification, object: editor.ruleEditor)
            #expect(asked == [0, 1])
            editor.cancelOther(row: 1)
            #expect(editor.criterion == .all([.attribute("kMDItemAuthors", .text(.matches, ""))]))
            // The boxes ticked in the list decide what stays in the pop-up; what a row uses always stays.
            let size = SearchAttribute(name: "kMDItemFSSize", title: "File size", summary: "", value: .number)
            editor.adoptMenu(ticked: ["kMDItemFSSize"], from: [authors, size])
            #expect(editor.menuAttributes == [authors, size])
        }

        /// Save writes a smart folder in Saved Searches that reads back as the same search; a name already
        /// taken is never replaced.
        /// Show Search Criteria: a smart folder becomes a search that can be changed, with where it looks in
        /// the scope bar and its query as one Raw Query row.
        @Test func aSmartFoldersCriteriaCanBeShownAndChanged() async throws {
            let scratch = try Scratch()
            let world = TestWorld()
            let query = "(kMDItemContentTypeTree = \"com.adobe.pdf\"cd)"
            let file = scratch.url.appendingPathComponent("PDFs.savedSearch")
            try SavedSearch.make(query: query, scopes: ["/fixtures/Projects"], typedText: "", startedIn: "/fixtures/Projects",
                                 includesSystemFiles: true).data().write(to: file)
            let controller = BrowserWindowController(services: world.services, location: .savedSearch(file))
            let item = NSMenuItem(title: "Show Search Criteria", action: #selector(BrowserWindowController.showSearchCriteria(_:)), keyEquivalent: "")
            #expect(controller.validateUserInterfaceItem(item))
            controller.showSearchCriteria(nil)
            await controller.searchCriteriaLoad?.value
            let projects = URL(fileURLWithPath: "/fixtures/Projects", isDirectory: true)
            let rows = SearchCriterion.all([.rawQuery(query), .systemFiles(true)])
            #expect(controller.location == .search("", .folder(projects), rows.filter()))
            #expect(controller.scopeBar.criteria.criterion?.filter() == rows.filter())
            #expect(controller.scopeBar.choices.label(forSegment: 1) == "“Projects”")
            #expect(controller.scopeBar.choices.selectedSegment == 1)
            // Back leads to the smart folder again.
            #expect(controller.history.backList.map(\.location) == [.savedSearch(file)])
            // Not a smart folder any more: the command is off.
            #expect(!controller.validateUserInterfaceItem(item))
            controller.window?.close()
            // Where a smart folder looks, in the scope bar's terms.
            func area(_ scopes: [String]) -> SearchArea {
                BrowserWindowController.searchArea(for: SavedSearch.make(query: query, scopes: scopes, typedText: "", startedIn: nil)).area
            }
            #expect(area(["kMDQueryScopeComputer"]) == .thisMac)
            #expect(area([]) == .thisMac)
            #expect(area(["kMDQueryScopeNetwork"]) == .network)
            #expect(area(["/a", "/b"]) == .places([URL(fileURLWithPath: "/a", isDirectory: true), URL(fileURLWithPath: "/b", isDirectory: true)]))
        }

        /// Finder's "Add To Sidebar" box in the Save question: ticked at first, and a saved search then
        /// becomes a favourite; unticked, it does not. Without a list that can be changed there is no box.
        @Test func aSavedSearchIsAddedToTheSidebarWhenItsBoxIsTicked() async throws {
            let scratch = try Scratch()
            let world = TestWorld()
            world.services.savedSearchesFolder = scratch.url.appendingPathComponent("Saved Searches", isDirectory: true)
            let controller = BrowserWindowController(services: world.services, location: place("/fixtures/a"))
            let sidebar = world.components.sidebars[0]
            controller.initialSearchScope = { .thisMac }
            controller.search("report")
            // No list to change: no box.
            world.windows.answers = [.alertSecondButtonReturn]
            controller.saveSearch()
            #expect(await HiddenWindows.waitUntil(5) { world.windows.asked.count == 1 })
            #expect(world.windows.asked.first?.showsSuppressionButton == false)

            sidebar.canAddFavorites = true
            var boxTitle = ""
            var wasTicked = false
            world.windows.answers = [.alertFirstButtonReturn]
            world.windows.beforeAnswering = { alert in
                boxTitle = alert.suppressionButton?.title ?? ""
                wasTicked = alert.suppressionButton?.state == .on
                (alert.accessoryView as? NSTextField)?.stringValue = "Reports"
            }
            controller.saveSearch()
            let file = scratch.url.appendingPathComponent("Saved Searches/Reports.savedSearch")
            #expect(await HiddenWindows.waitUntil(5) { sidebar.addedFavorites.count == 1 })
            #expect(boxTitle == "Add To Sidebar")
            #expect(wasTicked)
            #expect(sidebar.addedFavorites.first?.map(\.path) == [file.path])
            // Unticked: saved, and not added.
            world.windows.answers = [.alertFirstButtonReturn]
            world.windows.beforeAnswering = { alert in
                alert.suppressionButton?.state = .off
                (alert.accessoryView as? NSTextField)?.stringValue = "Other reports"
            }
            controller.saveSearch()
            let other = scratch.url.appendingPathComponent("Saved Searches/Other reports.savedSearch")
            #expect(await HiddenWindows.waitUntil(5) { FileManager.default.fileExists(atPath: other.path) })
            await HiddenWindows.settle(0.2)
            #expect(sidebar.addedFavorites.count == 1)
            controller.window?.close()
        }

        @Test func saveWritesASmartFolderThatReadsBackAsTheSameSearch() async throws {
            let scratch = try Scratch()
            let world = TestWorld()
            world.services.savedSearchesFolder = scratch.url.appendingPathComponent("Saved Searches", isDirectory: true)
            let controller = BrowserWindowController(services: world.services, location: place("/fixtures/a"))
            controller.initialSearchScope = { .thisMac }
            controller.search("report")
            let rows = SearchCriterion.all([.kind(.pdf)])
            controller.scopeBar.criteria.show(rows)
            controller.applyCriteria()
            var offered = ""
            world.windows.answers = [.alertFirstButtonReturn]
            world.windows.beforeAnswering = { alert in
                let field = alert.accessoryView as? NSTextField
                offered = field?.stringValue ?? ""
                field?.stringValue = "PDF reports"
            }
            controller.saveSearch()
            let file = scratch.url.appendingPathComponent("Saved Searches/PDF reports.savedSearch")
            #expect(await HiddenWindows.waitUntil(5) { FileManager.default.fileExists(atPath: file.path) })
            #expect(offered == "Searching “This Mac”")
            let saved = try SavedSearch(contentsOf: file)
            let request = try #require(LiveSources.searchRequest(text: "report", area: .thisMac, filter: rows.filter()))
            #expect(saved.request == request)
            // The same name again: nothing is replaced, and the user is told.
            let before = try Data(contentsOf: file)
            world.windows.answers = [.alertFirstButtonReturn, .alertFirstButtonReturn]
            world.windows.beforeAnswering = { alert in (alert.accessoryView as? NSTextField)?.stringValue = "PDF reports" }
            controller.saveSearch()
            #expect(await HiddenWindows.waitUntil(5) { world.windows.asked.last?.messageText.contains("already exists") == true })
            #expect(try Data(contentsOf: file) == before)
            controller.window?.close()
        }

        // MARK: The real parts together, on a scratch folder

        /// A scratch folder: "Projects/Explorer" with a few files and a folder, "archive", two files and a
        /// hidden file.
        private final class Scratch {
            let url: URL

            init() throws {
                let fm = FileManager.default
                let made = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                    .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: made, withIntermediateDirectories: true)
                // The real path, as a listing returns it (the temporary folder is reached through a
                // symbolic link, and Foundation's own path clean-up hides that), so that URLs built here
                // equal the listed ones.
                let real = made.withUnsafeFileSystemRepresentation { path -> String in
                    guard let path, let resolved = realpath(path, nil) else { return made.path }
                    defer { free(resolved) }
                    return String(cString: resolved)
                }
                url = URL(fileURLWithPath: real, isDirectory: true)
                for folder in ["Projects/Explorer/Sources", "Projects/Website", "archive"] {
                    try fm.createDirectory(at: url.appendingPathComponent(folder), withIntermediateDirectories: true)
                }
                for file in ["notes 10.txt", "notes 2.txt", ".hidden", "Projects/Explorer/README.md",
                             "Projects/Explorer/notes.txt", "Projects/Explorer/Package.swift"] {
                    fm.createFile(atPath: url.appendingPathComponent(file).path, contents: Data("A line of text.\nAnother line.\n".utf8))
                }
            }

            deinit { try? FileManager.default.removeItem(at: url) }
        }

        /// The window's real parts, with a sidebar fed from fixtures.
        private final class RealParts: BrowserComponentFactory {
            func makeContentView(_ style: ViewStyle, services: AppServices) -> any BrowserContentView {
                style == .column ? ColumnStripViewController(services: services) : ListViewController(services: services)
            }

            func makeSidebar(services: AppServices) -> any SidebarComponent {
                SidebarViewController(content: FixtureSidebarContent(), volumes: RecordingVolumes(), disks: FixtureDisks(),
                                      services: services, home: URL(fileURLWithPath: "/fixtures/home", isDirectory: true))
            }

            func makePreview(services: AppServices) -> any PreviewComponent { PreviewViewController(services: services) }

            func makeQuickLook(for source: any QuickLookSource, services: AppServices) -> any QuickLookComponent {
                QuickLookCoordinator(source: source, services: services)
            }
        }

        /// The real parts with every kind of file view, as the app makes them (`RealParts` shows a list for
        /// icon and gallery view).
        private final class EveryRealPart: BrowserComponentFactory {
            private let others = RealParts()

            func makeContentView(_ style: ViewStyle, services: AppServices) -> any BrowserContentView {
                switch style {
                case .column: return ColumnStripViewController(services: services)
                case .icon: return IconViewController(services: services)
                case .list: return ListViewController(services: services)
                case .gallery: return GalleryViewController(services: services)
                }
            }

            func makeSidebar(services: AppServices) -> any SidebarComponent { others.makeSidebar(services: services) }
            func makePreview(services: AppServices) -> any PreviewComponent { others.makePreview(services: services) }
            func makeQuickLook(for source: any QuickLookSource, services: AppServices) -> any QuickLookComponent {
                others.makeQuickLook(for: source, services: services)
            }
        }

        /// Folders are really listed and watched; other places are empty.
        private final class RealFolders: ItemSourceProviding {
            func source(for location: Location) -> any ItemSource {
                if case .folder(let url) = location { return DirectorySource(url: url) }
                return FakeItemSource()
            }
        }

        /// A world whose folders are really listed and whose window parts are the real ones.
        private func realWorld(_ style: ViewStyle, scratch: Scratch, change: (inout BrowserSettings) -> Void = { _ in }) -> TestWorld {
            var settings = BrowserSettings()
            settings.viewStyle = style
            change(&settings)
            let world = TestWorld(settings: settings)
            world.services.sources = RealFolders()
            world.services.components = RealParts()
            world.places.roots = [scratch.url]
            return world
        }

        @Test func theListViewShowsARealFolderInFindersNameOrderWithoutHiddenFiles() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let world = realWorld(.list, scratch: scratch)
            let controller = BrowserWindowController(services: world.services, location: .folder(scratch.url))
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay)
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
            #expect(controller.content.summary.itemCount == 4)
            controller.content.select([scratch.url.appendingPathComponent("notes 2.txt"), scratch.url.appendingPathComponent("Projects")])
            // "archive", "notes 2.txt", "notes 10.txt", "Projects": numbers by value, case ignored.
            #expect(controller.content.selectedItems.map(\.name) == ["notes 2.txt", "Projects"])
            controller.content.select([scratch.url.appendingPathComponent("archive")])
            controller.openSelection(nil)
            #expect(controller.location == .folder(scratch.url.appendingPathComponent("archive")))
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
            #expect(controller.content.summary.itemCount == 0)
            controller.window?.close()
        }

        /// An order chosen by a click on a list's heading is told to the window: View > Sort By shows it,
        /// and it is the folder's order from then on, as Finder keeps one per folder (the window was once
        /// not told, and the menu ticked the old key).
        @Test func anOrderChosenOnAListsHeadingIsTheFoldersOrder() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let world = realWorld(.list, scratch: scratch)
            let controller = BrowserWindowController(services: world.services, location: .folder(scratch.url))
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay)
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
            #expect(controller.state.sort.key == .name)
            let list = try #require(controller.content as? ListViewController)
            let column = try #require(list.outline.tableColumns.first { $0.identifier.rawValue == ListColumn.size.rawValue })
            // What a click on the Size heading does: AppKit makes the column's own descriptor the first one.
            list.outline.sortDescriptors = [try #require(column.sortDescriptorPrototype)]
            #expect(list.sort.key == .size)
            #expect(controller.state.sort.key == .size)
            #expect(controller.state.sort.ascending == SortKey.size.startsAscending)
            // Into a folder: the same list view, in that folder's own order (nothing was chosen for it: by
            // name), with the heading and the menu saying so. Back, the first folder is by size again.
            controller.open(.folder(scratch.url.appendingPathComponent("archive")))
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
            #expect((controller.content as? ListViewController)?.sort.key == .name)
            #expect(controller.state.sort.key == .name)
            controller.goBack(nil)
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
            #expect((controller.content as? ListViewController)?.sort.key == .size)
            #expect(controller.state.sort.key == .size)
            controller.window?.close()
        }

        @Test func theColumnViewShowsTheWayToARealFolderAndFollowsANewFile() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let world = realWorld(.column, scratch: scratch)
            let project = scratch.url.appendingPathComponent("Projects/Explorer", isDirectory: true)
            let controller = BrowserWindowController(services: world.services, location: .folder(project))
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay)
            let columns = try #require(controller.content as? ColumnStripViewController)
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
            // One pane per folder from the sidebar place down: the scratch folder, Projects, Explorer.
            #expect(columns.panes.count == 3)
            #expect(controller.content.summary.itemCount == 4)
            #expect(controller.addressBar.content == .path(project.path))
            // A file made in the folder shown appears by itself.
            FileManager.default.createFile(atPath: project.appendingPathComponent("new file.txt").path, contents: Data())
            #expect(await HiddenWindows.waitUntil(10) { controller.content.summary.itemCount == 5 })
            controller.window?.close()
        }

        // MARK: Changing files: rename, new folder, undo

        /// A window on "Projects/Explorer" of a scratch folder, with real views, shown where nobody sees it.
        private func openProject(_ style: ViewStyle, _ scratch: Scratch,
                                 change: (inout BrowserSettings) -> Void = { _ in }) async throws -> (BrowserWindowController, TestWorld, URL) {
            let world = realWorld(style, scratch: scratch, change: change)
            let project = scratch.url.appendingPathComponent("Projects/Explorer", isDirectory: true)
            let controller = BrowserWindowController(services: world.services, location: .folder(project))
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay)
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
            return (controller, world, project)
        }

        private func names(in folder: URL) -> Set<String> {
            Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).subtracting([".DS_Store"])
        }

        /// The text of the name editor that is open in the window, if one is.
        private func editorText(_ controller: BrowserWindowController) -> String? {
            (controller.window?.firstResponder as? NSTextView)?.string
        }

        private func pressReturn(_ controller: BrowserWindowController) throws {
            HiddenWindows.key("\r", keyCode: 36, in: try #require(controller.window))
        }

        private func pressF2(_ controller: BrowserWindowController) throws {
            HiddenWindows.key("\u{F705}", keyCode: 120, in: try #require(controller.window))
        }

        /// Selects one item and waits until the view shows it selected.
        private func select(_ name: String, in project: URL, _ controller: BrowserWindowController) async {
            controller.content.select([project.appendingPathComponent(name)])
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.map(\.name) == [name] })
        }

        /// As it is unless switched off in Settings (as in Windows): Return opens the selected file with its
        /// app and no name editor opens; F2 renames, with the setting on or off.
        @Test(arguments: [ViewStyle.list, .column]) func returnOpensTheItemAndF2Renames(style: ViewStyle) async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(style, scratch)
            let window = try #require(controller.window)
            #expect(world.services.settings.current.returnOpens)
            await select("notes.txt", in: project, controller)
            try pressReturn(controller)
            #expect(await HiddenWindows.waitUntil { world.workspace.opened.flatMap(\.urls).contains { $0.lastPathComponent == "notes.txt" } })
            #expect(editorText(controller) == nil)
            HiddenWindows.key("\u{F705}", keyCode: 120, in: window)
            #expect(editorText(controller) == "notes.txt")
            HiddenWindows.key("\u{1b}", keyCode: 53, in: window)
            // Switched off: F2 still renames, and Return does too.
            world.services.settings.update { $0.returnOpens = false }
            await select("notes.txt", in: project, controller)
            HiddenWindows.key("\u{F705}", keyCode: 120, in: window)
            #expect(editorText(controller) == "notes.txt")
        }

        @Test(arguments: [ViewStyle.list, .column]) func returnRenamesTheSelectedItemInPlaceAndUndoGivesTheOldNameBack(style: ViewStyle) async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(style, scratch)
            let window = try #require(controller.window)
            // Return set to rename, as in Finder, in Settings.
            world.services.settings.update { $0.returnOpens = false }
            await select("notes.txt", in: project, controller)

            // Return opens the editor with the name, selected up to its extension: typing replaces the
            // name and keeps the kind.
            try pressReturn(controller)
            #expect(editorText(controller) == "notes.txt")
            let editor = try #require(window.firstResponder as? NSTextView)
            #expect(editor.selectedRange() == NSRange(location: 0, length: 5))
            HiddenWindows.type("minutes", into: window)
            #expect(editorText(controller) == "minutes.txt")
            try pressReturn(controller)
            await controller.fileChange?.value
            #expect(names(in: project) == ["README.md", "minutes.txt", "Package.swift", "Sources"])
            #expect(world.windows.asked.isEmpty)
            // The renamed file is selected under its new name, and the keyboard is back with the files.
            #expect(await HiddenWindows.waitUntil(10) { controller.content.selectedItems.map(\.name) == ["minutes.txt"] })
            #expect(editorText(controller) == nil)

            // Undo and Redo are the window's, and name what they undo.
            let undo = try #require(window.undoManager)
            #expect(undo === world.operations.undoManager)
            #expect(undo.undoMenuItemTitle == "Undo Rename")
            undo.undo()
            await world.operations.idle()
            #expect(names(in: project).contains("notes.txt"))
            undo.redo()
            await world.operations.idle()
            #expect(names(in: project).contains("minutes.txt"))
        }

        @Test func escapeGivesTheRenameUpAndNothingChanges() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(.list, scratch)
            let window = try #require(controller.window)
            await select("notes.txt", in: project, controller)
            controller.renameSelection(nil)
            HiddenWindows.type("something else", into: window)
            HiddenWindows.key("\u{1b}", keyCode: 53, in: window)
            #expect(editorText(controller) == nil)
            #expect(names(in: project).contains("notes.txt"))
            #expect(!world.operations.undoManager.canUndo)
            // With nothing or several items selected there is nothing to rename.
            controller.content.select([])
            #expect(!controller.content.beginRename(with: nil))
        }

        @Test func aNameThatIsTakenIsRefusedInFindersWordsAndTheEditorComesBack() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(.list, scratch)
            FileManager.default.createFile(atPath: project.appendingPathComponent("taken.txt").path, contents: Data())
            #expect(await HiddenWindows.waitUntil(10) { controller.content.summary.itemCount == 5 })
            await select("notes.txt", in: project, controller)
            world.windows.answers = [.alertFirstButtonReturn]
            #expect(controller.content.beginRename(with: "taken.txt"))
            try pressReturn(controller)
            await controller.fileChange?.value
            #expect(world.windows.asked.last?.messageText == "The name “taken” with extension “.txt” is already taken. Please choose a different name.")
            #expect(names(in: project).isSuperset(of: ["notes.txt", "taken.txt"]))
            // The editor is open again with what was typed.
            #expect(editorText(controller) == "taken.txt")
            #expect(!world.operations.undoManager.canUndo)
        }

        @Test func namesThatCannotBeUsedAreRefusedInFindersWords() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(.list, scratch)
            await select("notes.txt", in: project, controller)
            func tryName(_ name: String) async throws -> String? {
                world.windows.answers = [.alertFirstButtonReturn]
                #expect(controller.content.beginRename(with: name))
                try pressReturn(controller)
                await controller.fileChange?.value
                return world.windows.asked.last?.messageText
            }
            #expect(try await tryName("a:b.txt") == "The name “a:b.txt” can’t be used.")
            #expect(world.windows.asked.last?.informativeText == "Try using a name with fewer characters, or with no punctuation marks.")
            // Hidden files are not shown: a name that begins with a dot would make the file vanish.
            #expect(try await tryName(".notes.txt")?.hasPrefix("You can’t use a name that begins with a dot") == true)
            let long = String(repeating: "n", count: 260) + ".txt"
            #expect(try await tryName(long) == "The name “\(long)” can’t be used because it’s too long.")
            #expect(names(in: project).contains("notes.txt"))
            #expect(names(in: project).count == 4)
        }

        @Test func changingTheExtensionAsksAndTheCarefulButtonKeepsIt() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(.list, scratch)
            await select("notes.txt", in: project, controller)

            // "Keep .txt": only the name changes.
            world.windows.answers = [.alertFirstButtonReturn]
            #expect(controller.content.beginRename(with: "minutes.md"))
            try pressReturn(controller)
            await controller.fileChange?.value
            let question = try #require(world.windows.asked.last)
            #expect(question.messageText == "Are you sure you want to change the extension from “.txt” to “.md”?")
            #expect(question.buttons.map(\.title) == ["Keep .txt", "Use .md"])
            #expect(names(in: project).contains("minutes.txt"))
            #expect(await HiddenWindows.waitUntil(10) { controller.content.selectedItems.map(\.name) == ["minutes.txt"] })

            // "Use .md".
            world.windows.answers = [.alertSecondButtonReturn]
            #expect(controller.content.beginRename(with: "minutes.md"))
            try pressReturn(controller)
            await controller.fileChange?.value
            #expect(names(in: project).contains("minutes.md"))
            #expect(await HiddenWindows.waitUntil(10) { controller.content.selectedItems.map(\.name) == ["minutes.md"] })

            // A question that gets no answer changes nothing.
            world.windows.answers = []
            #expect(controller.content.beginRename(with: "minutes"))
            try pressReturn(controller)
            await controller.fileChange?.value
            #expect(world.windows.asked.last?.messageText == "Are you sure you want to remove the extension “.md”?")
            #expect(names(in: project).contains("minutes.md"))
        }

        @Test(arguments: [ViewStyle.list, .column]) func newFolderMakesAnUntitledFolderSelectsItAndStartsRenamingIt(style: ViewStyle) async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(style, scratch)
            let window = try #require(controller.window)
            controller.newFolder(nil)
            await controller.fileChange?.value
            #expect(names(in: project).contains("untitled folder"))
            // It appears, is selected, and its name is ready to be typed over.
            #expect(await HiddenWindows.waitUntil(10) { editorText(controller) == "untitled folder" })
            #expect(controller.content.selectedItems.map(\.name) == ["untitled folder"])
            HiddenWindows.type("Assets", into: window)
            try pressReturn(controller)
            await controller.fileChange?.value
            #expect(names(in: project) == ["README.md", "notes.txt", "Package.swift", "Sources", "Assets"])
            #expect(world.windows.asked.isEmpty)

            // Two steps to undo: the name, then the folder (which goes to the Trash, never deleted).
            let undo = world.operations.undoManager
            #expect(undo.undoMenuItemTitle == "Undo Rename")
            undo.undo()
            await world.operations.idle()
            #expect(undo.undoMenuItemTitle == "Undo New Folder")
            undo.undo()
            await world.operations.idle()
            #expect(names(in: project) == ["README.md", "notes.txt", "Package.swift", "Sources"])
            #expect(world.trash.names == ["untitled folder"])
        }

        @Test func newFolderWithSelectionGathersTheSelectedItems() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(.list, scratch)
            controller.content.select([project.appendingPathComponent("notes.txt"), project.appendingPathComponent("README.md")])
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.count == 2 })
            controller.newFolderWithSelection(nil)
            await controller.fileChange?.value
            #expect(names(in: project) == ["New Folder With Items", "Package.swift", "Sources"])
            #expect(names(in: project.appendingPathComponent("New Folder With Items")) == ["notes.txt", "README.md"])
            #expect(await HiddenWindows.waitUntil(10) { editorText(controller) == "New Folder With Items" })
            #expect(world.operations.undoManager.undoMenuItemTitle == "Undo New Folder with Selection of 2 Items")
            HiddenWindows.key("\u{1b}", keyCode: 53, in: try #require(controller.window))
            world.operations.undoManager.undo()
            await world.operations.idle()
            #expect(names(in: project) == ["README.md", "notes.txt", "Package.swift", "Sources"])
        }

        @Test func duplicateMakesACopyNextToTheItemAndSelectsIt() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(.list, scratch)
            await select("notes.txt", in: project, controller)
            controller.duplicateSelection(nil)
            await controller.fileChange?.value
            #expect(names(in: project).contains("notes copy.txt"))
            #expect(await HiddenWindows.waitUntil(10) { controller.content.selectedItems.map(\.name) == ["notes copy.txt"] })
            #expect(world.operations.undoManager.undoMenuItemTitle == "Undo Duplicate of “notes.txt”")
            world.operations.undoManager.undo()
            await world.operations.idle()
            #expect(!names(in: project).contains("notes copy.txt"))
            #expect(world.trash.names == ["notes copy.txt"])
        }

        @Test func pasteCopiesTheFilesOnTheClipboardIntoTheFolderShownAndAsksAboutATakenName() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(.list, scratch)
            func isOn(_ action: Selector) -> Bool {
                controller.validateUserInterfaceItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
            }
            // Nothing to paste yet (the test world's clipboard is its own and starts empty).
            #expect(!isOn(#selector(BrowserWindowController.paste(_:))))

            // Copy two files of the scratch folder's top level, as Command-C does, and paste them here.
            let first = scratch.url.appendingPathComponent("notes 2.txt")
            let second = scratch.url.appendingPathComponent("notes 10.txt")
            world.pasteboard.clearContents()
            world.pasteboard.writeObjects([first as NSURL, second as NSURL])
            #expect(isOn(#selector(BrowserWindowController.paste(_:))))
            controller.paste(nil)
            await controller.fileChange?.value
            #expect(names(in: project).isSuperset(of: ["notes 2.txt", "notes 10.txt"]))
            #expect(world.windows.asked.isEmpty)
            #expect(await HiddenWindows.waitUntil(10) { controller.content.selectedItems.map(\.name) == ["notes 2.txt"] })

            // Pasting them again: the names are taken. "Keep Both" with "Apply to All" asks once.
            world.windows.answers = [.alertFirstButtonReturn]
            world.windows.ticksSuppression = true
            controller.paste(nil)
            await controller.fileChange?.value
            let question = try #require(world.windows.asked.last)
            #expect(question.messageText == "An item named “notes 2.txt” already exists in this location. Do you want to replace it with the one you’re copying?")
            #expect(question.buttons.map(\.title) == ["Keep Both", "Stop", "Replace", "Skip"])
            #expect(world.windows.asked.count == 1)
            #expect(names(in: project).isSuperset(of: ["notes 2 2.txt", "notes 10 2.txt"]))

            // A question that is not answered stops the copy.
            world.windows.ticksSuppression = false
            world.windows.answers = []
            let before = names(in: project)
            controller.paste(nil)
            await controller.fileChange?.value
            #expect(names(in: project) == before)
        }

        /// Opening an alias whose original is gone: Finder's dialog. "OK" leaves it; "Fix Alias…" asks for
        /// the item it should open and makes it point there; "Delete Alias" moves it to the Trash.
        @Test func aBrokenAliasGetsFindersDialogWithFixAndDelete() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let project = scratch.url.appendingPathComponent("Projects/Explorer", isDirectory: true)
            // A link in the project that leads nowhere.
            let link = project.appendingPathComponent("shortcut")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: scratch.url.appendingPathComponent("gone.txt"))
            let (controller, world, _) = try await openProject(.list, scratch)
            controller.content.select([link])
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.map(\.name) == ["shortcut"] })

            // OK: nothing changes.
            world.windows.answers = [.alertFirstButtonReturn]
            controller.openSelection(nil)
            #expect(await HiddenWindows.waitUntil { world.windows.asked.count == 1 })
            let dialog = try #require(world.windows.asked.first)
            #expect(dialog.messageText == "The alias “shortcut” can’t be opened because the original item can’t be found.")
            #expect(dialog.buttons.map(\.title) == ["OK", "Fix Alias…", "Delete Alias"])
            #expect(world.workspace.opened.isEmpty)
            #expect(world.feedback.errorSounds == 0)

            // Fix Alias…: the panel asks for the item, and the link then opens it.
            let notes = project.appendingPathComponent("notes.txt")
            world.windows.answers = [.alertSecondButtonReturn]
            world.windows.chosenItems = [notes]
            controller.openSelection(nil)
            #expect(await HiddenWindows.waitUntil { world.windows.itemQuestions.count == 1 })
            #expect(world.windows.itemQuestions == ["Select the item you want alias “shortcut” to open."])
            await world.operations.idle()
            #expect(await HiddenWindows.waitUntil { (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == notes.path })
            #expect(world.trash.names == ["shortcut"])

            // Delete Alias: a link that leads nowhere again goes to the Trash.
            let other = project.appendingPathComponent("other shortcut")
            try FileManager.default.createSymbolicLink(at: other, withDestinationURL: scratch.url.appendingPathComponent("gone.txt"))
            #expect(await HiddenWindows.waitUntil(10) { controller.content.summary.itemCount == 6 })
            controller.content.select([other])
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.map(\.name) == ["other shortcut"] })
            world.windows.answers = [.alertThirdButtonReturn]
            controller.openSelection(nil)
            #expect(await HiddenWindows.waitUntil { world.windows.asked.count == 3 })
            #expect(await HiddenWindows.waitUntil(10) { !FileManager.default.fileExists(atPath: other.path) && (try? FileManager.default.attributesOfItem(atPath: other.path)) == nil })
            #expect(world.trash.names.contains("other shortcut"))
        }

        /// A folder pasted where a folder of that name is: Finder's question with Merge, and Merge makes
        /// the two folders one (what only the pasted folder has is added; what is there stays).
        @Test func aFolderPastedOntoAFolderOfTheSameNameCanBeMerged() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(.list, scratch)
            // Another "Sources" folder, elsewhere, with a file of its own.
            let other = scratch.url.appendingPathComponent("archive/Sources", isDirectory: true)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: other.appendingPathComponent("added.swift"))
            try Data("y".utf8).write(to: project.appendingPathComponent("Sources/there.swift"))
            world.pasteboard.clearContents()
            world.pasteboard.writeObjects([other as NSURL])
            // The fourth button: Merge.
            world.windows.answers = [NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1)]
            controller.paste(nil)
            await controller.fileChange?.value
            let question = try #require(world.windows.asked.first)
            #expect(question.messageText == "A folder named “Sources” already exists in this location. Do you want to merge or replace it with the one you’re copying?")
            #expect(question.informativeText.hasPrefix("Merge will combine the two folders, preserving all the newer items."))
            #expect(question.buttons.map(\.title) == ["Keep Both", "Stop", "Replace", "Merge"])
            #expect(world.windows.asked.count == 1)
            #expect(names(in: project.appendingPathComponent("Sources")) == ["added.swift", "there.swift"])
            #expect(names(in: project) == ["README.md", "notes.txt", "Package.swift", "Sources"])
            #expect(world.trash.names.isEmpty)
            // With several items the question also has Skip and "Apply to All"; each button is its answer.
            let several = RenameMessages.folderConflict(other, several: true)
            #expect(several.buttons.map(\.title) == ["Keep Both", "Stop", "Replace", "Merge", "Skip"])
            #expect(several.suppressionButton?.title == "Apply to All")
            let third = NSApplication.ModalResponse.alertThirdButtonReturn.rawValue
            #expect(BrowserWindowController.folderConflictChoice(.alertFirstButtonReturn) == .keepBoth)
            #expect(BrowserWindowController.folderConflictChoice(.alertSecondButtonReturn) == .stop)
            #expect(BrowserWindowController.folderConflictChoice(.alertThirdButtonReturn) == .replace)
            #expect(BrowserWindowController.folderConflictChoice(NSApplication.ModalResponse(rawValue: third + 1)) == .merge)
            #expect(BrowserWindowController.folderConflictChoice(NSApplication.ModalResponse(rawValue: third + 2)) == .skip)
            #expect(BrowserWindowController.folderConflictChoice(.abort) == .stop)
        }

        /// The Delete key (forward delete; fn-Delete on a Mac keyboard) moves the selection to the Trash
        /// while the file view has the keyboard. With Shift it is left alone, and while a name is being
        /// typed it is the text's key.
        @Test(arguments: [ViewStyle.list, .column]) func theDeleteKeyMovesTheSelectionToTheTrash(style: ViewStyle) async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(style, scratch)
            let window = try #require(controller.window)
            let delete = String(UnicodeScalar(NSDeleteFunctionKey)!)
            await select("notes.txt", in: project, controller)
            controller.content.focus()
            HiddenWindows.key(delete, keyCode: 117, modifiers: [.function, .shift], in: window)
            await controller.fileChange?.value
            #expect(world.trash.names.isEmpty)
            HiddenWindows.key(delete, keyCode: 117, modifiers: [.function], in: window)
            await controller.fileChange?.value
            #expect(world.trash.names == ["notes.txt"])
            #expect(world.operations.undoManager.undoMenuItemTitle == "Undo Move of “notes.txt”")
            // A name being typed: the key deletes in the text, and nothing goes to the Trash.
            await select("README.md", in: project, controller)
            controller.content.focus()
            try pressF2(controller)
            #expect(editorText(controller) != nil)
            HiddenWindows.key(delete, keyCode: 117, modifiers: [.function], in: window)
            await controller.fileChange?.value
            #expect(world.trash.names == ["notes.txt"])
            #expect(FileManager.default.fileExists(atPath: project.appendingPathComponent("README.md").path))
            controller.window?.close()
        }

        @Test func moveToTrashTakesTheSelectionAwayAndUndoBringsItBack() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(.list, scratch)
            controller.content.select([project.appendingPathComponent("notes.txt"), project.appendingPathComponent("README.md")])
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.count == 2 })
            controller.moveToTrash(nil)
            await controller.fileChange?.value
            #expect(names(in: project) == ["Package.swift", "Sources"])
            #expect(world.trash.names == ["notes.txt", "README.md"])
            #expect(world.windows.asked.isEmpty)
            #expect(await HiddenWindows.waitUntil(10) { controller.content.summary.itemCount == 2 })
            #expect(world.operations.undoManager.undoMenuItemTitle == "Undo Move of 2 Items")
            world.operations.undoManager.undo()
            await world.operations.idle()
            #expect(names(in: project) == ["README.md", "notes.txt", "Package.swift", "Sources"])
            #expect(world.trash.names.isEmpty)
        }

        /// Items dragged out of the file view and dropped on the Trash in the Dock go to the Trash as for Move
        /// to Trash (the Trash leaves them to the app they were dragged from), and Undo brings them back.
        @Test(arguments: [ViewStyle.list, .column, .icon]) func itemsDraggedOntoTheTrashInTheDockGoToTheTrash(style: ViewStyle) async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(style, scratch)
            controller.content(controller.content, draggedToTrash: [project.appendingPathComponent("notes.txt")])
            await controller.fileChange?.value
            #expect(world.trash.names == ["notes.txt"])
            #expect(names(in: project) == ["README.md", "Package.swift", "Sources"])
            #expect(world.windows.asked.isEmpty)
            #expect(world.operations.undoManager.undoMenuItemTitle == "Undo Move of “notes.txt”")
            world.operations.undoManager.undo()
            await world.operations.idle()
            #expect(names(in: project) == ["README.md", "notes.txt", "Package.swift", "Sources"])
            #expect(world.trash.names.isEmpty)
            controller.window?.close()
        }

        /// A project window whose answers about items on their way to the Trash are the test's own.
        private func openProject(_ scratch: Scratch, probe: TrashPlan.Probe,
                                 change: (inout BrowserSettings) -> Void = { _ in }) async throws -> (BrowserWindowController, TestWorld, URL) {
            let world = realWorld(.list, scratch: scratch, change: change)
            world.services.trashProbe = probe
            let project = scratch.url.appendingPathComponent("Projects/Explorer", isDirectory: true)
            let controller = BrowserWindowController(services: world.services, location: .folder(project))
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay)
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
            return (controller, world, project)
        }

        /// Takes the locks off again, so that the scratch folders can be removed.
        private func unlock(_ urls: [URL], and world: TestWorld) {
            for url in urls { FileLocks.set(false, on: url) }
            for name in world.trash.names { FileLocks.set(false, on: world.trash.folder.appendingPathComponent(name)) }
        }

        /// Finder asks before a locked item goes to the Trash; so does Explorer, in Finder's words. "Stop"
        /// leaves everything where it is; "Continue" takes the item, which is locked in the Trash as Finder
        /// leaves it, and Undo brings it back locked.
        @Test func aLockedItemIsAskedAboutBeforeItGoesToTheTrash() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(.list, scratch)
            let notes = project.appendingPathComponent("notes.txt")
            let readme = project.appendingPathComponent("README.md")
            #expect(FileLocks.set(true, on: notes))
            defer { unlock([notes], and: world) }
            controller.content.select([notes, readme])
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.count == 2 })

            world.windows.answers = [.alertSecondButtonReturn]
            controller.moveToTrash(nil)
            await controller.fileChange?.value
            #expect(world.windows.asked.count == 1)
            let question = try #require(world.windows.asked.first)
            #expect(question.messageText == "Item “notes.txt” is locked. Do you want to move it to the Trash anyway?")
            #expect(question.buttons.map(\.title) == ["Continue", "Stop"])
            #expect(!question.showsSuppressionButton)
            #expect(world.trash.names.isEmpty)
            #expect(names(in: project) == ["README.md", "notes.txt", "Package.swift", "Sources"])
            #expect(FileLocks.isLocked(notes))

            world.windows.answers = [.alertFirstButtonReturn]
            controller.moveToTrash(nil)
            await controller.fileChange?.value
            #expect(world.windows.asked.count == 2)
            #expect(world.trash.names == ["notes.txt", "README.md"])
            #expect(FileLocks.isLocked(world.trash.folder.appendingPathComponent("notes.txt")))
            #expect(!FileLocks.isLocked(world.trash.folder.appendingPathComponent("README.md")))

            world.operations.undoManager.undo()
            await world.operations.idle()
            #expect(names(in: project) == ["README.md", "notes.txt", "Package.swift", "Sources"])
            #expect(FileLocks.isLocked(notes))
            #expect(!FileLocks.isLocked(readme))
        }

        /// With several locked items the question has "Apply to All", and ticking it answers for the rest.
        @Test func severalLockedItemsAreAnsweredForAtOnceWithApplyToAll() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(.list, scratch)
            let notes = project.appendingPathComponent("notes.txt")
            let readme = project.appendingPathComponent("README.md")
            FileLocks.set(true, on: notes)
            FileLocks.set(true, on: readme)
            defer { unlock([notes, readme], and: world) }
            controller.content.select([notes, readme])
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.count == 2 })
            // One at a time: two questions.
            world.windows.answers = [.alertFirstButtonReturn, .alertSecondButtonReturn]
            controller.moveToTrash(nil)
            await controller.fileChange?.value
            #expect(world.windows.asked.count == 2)
            #expect(world.windows.asked.allSatisfy { $0.showsSuppressionButton && $0.suppressionButton?.title == "Apply to All" })
            // The second was answered with Stop: nothing went, not even the first.
            #expect(world.trash.names.isEmpty)
            // "Apply to All": one question, and both go.
            world.windows.ticksSuppression = true
            world.windows.answers = [.alertFirstButtonReturn]
            controller.moveToTrash(nil)
            await controller.fileChange?.value
            #expect(world.windows.asked.count == 3)
            #expect(world.trash.names == ["notes.txt", "README.md"])
        }

        /// An item on a disk that keeps no Trash (most servers): the system says so when asked to move it,
        /// and then Finder's question about removing it for good is asked. "Cancel" leaves it; "Delete"
        /// removes it. The other items have gone to the Trash by then.
        @Test func itemsOnADiskWithNoTrashAreRemovedForGoodAfterFindersQuestion() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let world = realWorld(.list, scratch: scratch)
            // A Trash that says of "notes.txt" what the system says of an item on such a disk.
            let inner = world.trash.trasher
            world.services.operations = FileOperations(trash: { url in
                if url.lastPathComponent == "notes.txt" { throw CocoaError(.featureUnsupported) }
                return try inner(url)
            })
            let project = scratch.url.appendingPathComponent("Projects/Explorer", isDirectory: true)
            let controller = BrowserWindowController(services: world.services, location: .folder(project))
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay)
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
            controller.content.select([project.appendingPathComponent("notes.txt"), project.appendingPathComponent("README.md")])
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.count == 2 })

            world.windows.answers = [.alertSecondButtonReturn]
            controller.moveToTrash(nil)
            await controller.fileChange?.value
            let question = try #require(world.windows.asked.first)
            #expect(question.messageText == "Are you sure you want to delete “notes.txt”?")
            #expect(question.informativeText == "This item will be deleted immediately. You can’t undo this action.")
            #expect(question.buttons.map(\.title) == ["Delete", "Cancel"])
            // Cancel: the item with no Trash to go to stays; the other is in the Trash.
            #expect(names(in: project) == ["notes.txt", "Package.swift", "Sources"])
            #expect(world.trash.names == ["README.md"])

            controller.content.select([project.appendingPathComponent("notes.txt")])
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.count == 1 })
            world.windows.answers = [.alertFirstButtonReturn]
            controller.moveToTrash(nil)
            await controller.fileChange?.value
            #expect(world.windows.asked.count == 2)
            #expect(names(in: project) == ["Package.swift", "Sources"])
            // It is gone for good, not in the Trash.
            #expect(world.trash.names == ["README.md"])
        }

        /// An item in iCloud Drive leaves every device with it: Finder's question says so first.
        @Test func itemsInICloudDriveAreAskedAboutBeforeTheyGoToTheTrash() async throws {
            defer { HiddenWindows.closeAll() }
            var probe = TrashPlan.Probe.locksOnly
            probe.isInCloud = { _ in true }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(scratch, probe: probe)
            controller.content.select([project.appendingPathComponent("notes.txt")])
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.count == 1 })
            world.windows.answers = [.alertSecondButtonReturn]
            controller.moveToTrash(nil)
            await controller.fileChange?.value
            let question = try #require(world.windows.asked.first)
            #expect(question.messageText == "Are you sure you want to delete “notes.txt” from iCloud?")
            #expect(question.informativeText == "This item will be moved to the Trash on this Mac and deleted from iCloud\u{a0}Drive and your other iCloud devices.")
            #expect(question.buttons.map(\.title) == ["Delete", "Cancel"])
            #expect(world.trash.names.isEmpty)
            controller.content.select([project.appendingPathComponent("notes.txt"), project.appendingPathComponent("README.md")])
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.count == 2 })
            world.windows.answers = [.alertFirstButtonReturn]
            controller.moveToTrash(nil)
            await controller.fileChange?.value
            #expect(world.windows.asked.last?.messageText == "Are you sure you want to delete these 2 items from iCloud?")
            #expect(world.trash.names == ["notes.txt", "README.md"])
        }

        /// Items moved out of iCloud Drive to a folder that is not in it leave their other devices: asked
        /// first. Cancel leaves them; Move moves them. Within iCloud Drive, and with Finder's warning off,
        /// nothing is asked.
        @Test func movingItemsOutOfICloudDriveIsAskedAboutFirst() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let outside = scratch.url.appendingPathComponent("Outside", isDirectory: true)
            let alsoInCloud = scratch.url.appendingPathComponent("Projects/Other", isDirectory: true)
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: alsoInCloud, withIntermediateDirectories: true)
            // "In iCloud": everything under Projects.
            var probe = TrashPlan.Probe.locksOnly
            probe.isInCloud = { $0.path.contains("/Projects/") }
            let (controller, world, project) = try await openProject(scratch, probe: probe)
            let notes = project.appendingPathComponent("notes.txt"), readme = project.appendingPathComponent("README.md")

            world.windows.answers = [.alertSecondButtonReturn]
            controller.moveItems([notes], into: outside)
            await controller.fileChange?.value
            let question = try #require(world.windows.asked.first)
            #expect(question.messageText == "Are you sure you want to remove “notes.txt” from iCloud\u{a0}Drive?")
            #expect(question.informativeText == "This item will be moved to this Mac and deleted from iCloud\u{a0}Drive and your other iCloud devices.")
            #expect(question.buttons.map(\.title) == ["Move", "Cancel"])
            #expect(FileManager.default.fileExists(atPath: notes.path))
            #expect(names(in: outside).isEmpty)

            world.windows.answers = [.alertFirstButtonReturn]
            controller.moveItems([notes, readme], into: outside)
            await controller.fileChange?.value
            #expect(world.windows.asked.last?.messageText == "Are you sure you want to remove these 2 items from iCloud\u{a0}Drive?")
            #expect(Set(names(in: outside)) == ["notes.txt", "README.md"])
            #expect(!FileManager.default.fileExists(atPath: notes.path))

            // To another folder in iCloud Drive: nothing leaves it, nothing is asked.
            let asked = world.windows.asked.count
            controller.moveItems([project.appendingPathComponent("Package.swift")], into: alsoInCloud)
            await controller.fileChange?.value
            #expect(world.windows.asked.count == asked)
            #expect(names(in: alsoInCloud) == ["Package.swift"])
            // Finder's warning off: nothing is asked.
            world.settings.update { $0.warnsBeforeRemovingFromICloudDrive = false }
            controller.moveItems([alsoInCloud.appendingPathComponent("Package.swift")], into: outside)
            await controller.fileChange?.value
            #expect(world.windows.asked.count == asked)
            #expect(FileManager.default.fileExists(atPath: outside.appendingPathComponent("Package.swift").path))
        }

        /// With Finder's "Show warning before removing from iCloud Drive" off, nothing is asked.
        @Test func itemsInICloudDriveGoWithoutAQuestionWhenFindersWarningIsOff() async throws {
            defer { HiddenWindows.closeAll() }
            var probe = TrashPlan.Probe.locksOnly
            probe.isInCloud = { _ in true }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(scratch, probe: probe) { $0.warnsBeforeRemovingFromICloudDrive = false }
            controller.content.select([project.appendingPathComponent("notes.txt")])
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.count == 1 })
            controller.moveToTrash(nil)
            await controller.fileChange?.value
            #expect(world.windows.asked.isEmpty)
            #expect(world.trash.names == ["notes.txt"])
        }

        /// An item on a disk that cannot be written cannot go anywhere: it stays, and Finder's sentence says
        /// so. The items that can go, go.
        @Test func anItemOnADiskThatCannotBeWrittenStaysAndThatIsSaid() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            var probe = TrashPlan.Probe.locksOnly
            probe.isOnReadOnlyDisk = { $0.lastPathComponent == "notes.txt" }
            let (controller, world, project) = try await openProject(scratch, probe: probe)
            controller.content.select([project.appendingPathComponent("notes.txt"), project.appendingPathComponent("README.md")])
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.count == 2 })
            controller.moveToTrash(nil)
            await controller.fileChange?.value
            #expect(world.windows.asked.count == 1)
            #expect(world.windows.asked.first?.messageText == "The item “notes.txt” can’t be moved to the Trash because it can’t be deleted.")
            #expect(world.trash.names == ["README.md"])
            #expect(names(in: project) == ["notes.txt", "Package.swift", "Sources"])
        }

        /// The results of a search arrive in batches. A list that showed its top was held in place like a
        /// scrolled one, so results that sorted before the first batch's first row ended up above the
        /// window's edge, behind the bar that says where the search looks: in the real app the first row
        /// (columns) or two (list) of a search for "helvetica" could not be seen (2026-11-25, with real
        /// keys). A view at its top stays at its top.
        @Test(arguments: [ViewStyle.list, .column]) func theFirstResultsOfASearchAreNotBehindTheScopeBar(style: ViewStyle) async throws {
            defer { HiddenWindows.closeAll() }
            var settings = BrowserSettings()
            settings.viewStyle = style
            let world = TestWorld(settings: settings)
            world.services.components = RealParts()
            let folder = URL(fileURLWithPath: "/fixtures/a", isDirectory: true)
            let files = (1...40).map { FileItem.fixture("/fixtures/a/file \($0).txt") }
            world.sources.folders[folder] = files
            let controller = BrowserWindowController(services: world.services, location: .folder(folder))
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay)
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })

            func table() throws -> NSTableView {
                if let list = controller.content as? ListViewController { return list.outline }
                let columns = try #require(controller.content as? ColumnStripViewController)
                let pane = try #require(columns.panes.last)
                return pane.table
            }
            /// How far the first row's top edge is from the top of what the view shows, and how far under
            /// the scope bar (in a list: under the headings) it starts (less than nothing: behind it).
            func firstRow() throws -> (fromTop: CGFloat, underBar: CGFloat?) {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                let table = try table()
                let scroll = try #require(table.enclosingScrollView)
                let fromTop = table.rect(ofRow: 0).minY - (scroll.contentView.bounds.minY + scroll.contentInsets.top)
                let bar = controller.scopeBar.view
                guard bar.window != nil else { return (fromTop, nil) }
                // What is above the rows: the bar, and in a list the headings under it.
                var above = bar.convert(bar.bounds, to: nil).minY
                if let header = table.headerView { above = min(above, header.convert(header.bounds, to: nil).minY) }
                return (fromTop, above - table.convert(table.rect(ofRow: 0), to: nil).maxY)
            }
            // (A table keeps a few points free above its first row; where the first row starts in a view
            // that shows its top is read here, in the folder, before the search.)
            let inTheFolder = try firstRow()

            // The search starts and the bar comes in while nothing has been found yet, as with Spotlight.
            world.sources.manual = true
            controller.search("file")
            #expect(await HiddenWindows.waitUntil(5) { controller.location == .search("file", .thisMac) })
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            await HiddenWindows.settle(0.3)
            #expect(controller.scopeBar.view.window === window)
            let found = try #require(world.sources.made.last { $0.location == .search("file", .thisMac) }).source
            world.sources.manual = false
            // The first batch: the names that sort last. Shown, and then the batch that sorts before it.
            found.send(.reset)
            found.send(.added(Array(files[20...])))
            #expect(await HiddenWindows.waitUntil(5) { controller.content.summary.itemCount == 20 })
            window.displayIfNeeded()
            await HiddenWindows.settle(0.2)
            found.send(.added(Array(files[..<20])))
            found.send(.finishedInitialLoad)
            #expect(await HiddenWindows.waitUntil(5) { controller.content.summary.itemCount == 40 })
            await HiddenWindows.settle(0.3)
            let searching = try firstRow()
            #expect(abs(searching.fromTop - inTheFolder.fromTop) <= 0.5,
                    "at its top the first row starts \(inTheFolder.fromTop) points down; the first result starts \(searching.fromTop) points down")
            let underBar = try #require(searching.underBar)
            #expect(underBar >= -0.5, "the first result starts \(-underBar) points behind the scope bar")
            let shown = try table()
            #expect(shown.rows(in: shown.visibleRect).location == 0)

            // A list the user has scrolled is still held in place while rows come in above what it shows.
            let scroll = try #require(shown.enclosingScrollView)
            let down = shown.rect(ofRow: 12).minY - scroll.contentInsets.top
            scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: down))
            scroll.reflectScrolledClipView(scroll.contentView)
            let firstVisible = shown.rows(in: NSRect(x: 0, y: down + scroll.contentInsets.top + 1, width: 10, height: 10)).location
            found.send(.added((41...45).map { FileItem.fixture("/fixtures/a/a file \($0).txt") }))
            #expect(await HiddenWindows.waitUntil(5) { controller.content.summary.itemCount == 45 })
            await HiddenWindows.settle(0.2)
            let nowVisible = shown.rows(in: NSRect(x: 0, y: scroll.contentView.bounds.minY + scroll.contentInsets.top + 1, width: 10, height: 10)).location
            #expect(nowVisible == firstVisible + 5)

            // Back in the folder the bar is gone and the folder shows its top again.
            controller.endSearch()
            #expect(await HiddenWindows.waitUntil(5) { controller.location == .folder(folder) && controller.content.summary.itemCount == 40 })
            await HiddenWindows.settle(0.3)
            #expect(controller.scopeBar.view.window == nil)
        }

        // MARK: Drops

        /// Files dropped on an application's row are opened with that application, as in Finder; the
        /// application dropped on itself is not.
        @Test func filesDroppedOnAnApplicationAreOpenedWithIt() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let project = scratch.url.appendingPathComponent("Projects/Explorer", isDirectory: true)
            // The least an application needs, so that the listing takes it for one.
            let app = project.appendingPathComponent("Viewer.app", isDirectory: true)
            try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
            let info: [String: Any] = ["CFBundleIdentifier": "com.example.explorer-tests.viewer", "CFBundleName": "Viewer",
                                       "CFBundleExecutable": "Viewer", "CFBundlePackageType": "APPL"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: app.appendingPathComponent("Contents/Info.plist"))
            try Data(repeating: 0, count: 64).write(to: app.appendingPathComponent("Contents/MacOS/Viewer"))
            let (controller, world, _) = try await openProject(.list, scratch)
            let list = try #require(controller.content as? ListViewController)
            let outline = list.outline
            let row = try #require((0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? ListNode }.first { $0.item.name == "Viewer.app" })
            #expect(row.item.isApplication)
            list.drops.modifiers = { [] }
            let notes = project.appendingPathComponent("notes.txt")
            let drag = FakeDraggingInfo(files: [notes], sequence: 1)
            #expect(list.outlineView(outline, validateDrop: drag, proposedItem: row, proposedChildIndex: NSOutlineViewDropOnItemIndex) == .generic)
            #expect(list.outlineView(outline, acceptDrop: drag, item: row, childIndex: NSOutlineViewDropOnItemIndex))
            #expect(world.workspace.opened.count == 1)
            #expect(world.workspace.opened.first?.urls == [notes])
            #expect(world.workspace.opened.first?.application?.lastPathComponent == "Viewer.app")
            // Nothing was moved or copied.
            #expect(FileManager.default.fileExists(atPath: notes.path))
            #expect(world.operations.undoManager.canUndo == false)
            // The application on itself: nothing.
            let itself = FakeDraggingInfo(files: [app], sequence: 2)
            #expect(list.outlineView(outline, validateDrop: itself, proposedItem: row, proposedChildIndex: NSOutlineViewDropOnItemIndex) == [])
        }


        /// Files dropped on the list: on its background into the folder shown, on a folder's row into
        /// that folder; moved on the same disk, copied with Option; nothing where nothing can be done.
        @Test func filesDroppedOnTheListAreMovedOrCopiedAsInFinder() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(.list, scratch)
            let list = try #require(controller.content as? ListViewController)
            let outline = list.outline
            func node(_ name: String) throws -> ListNode {
                try #require((0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? ListNode }.first { $0.item.name == name })
            }
            list.drops.modifiers = { [] }

            // On the background: into the folder shown, moved (the same disk).
            let notes2 = scratch.url.appendingPathComponent("notes 2.txt")
            let first = FakeDraggingInfo(files: [notes2], sequence: 1)
            #expect(list.outlineView(outline, validateDrop: first, proposedItem: nil, proposedChildIndex: 2) == .move)
            #expect(list.outlineView(outline, acceptDrop: first, item: nil, childIndex: 2))
            await controller.fileChange?.value
            #expect(names(in: project).contains("notes 2.txt"))
            #expect(!names(in: scratch.url).contains("notes 2.txt"))
            #expect(world.operations.undoManager.undoMenuItemTitle == "Undo Move of “notes 2.txt”")
            #expect(await HiddenWindows.waitUntil(10) { controller.content.selectedItems.map(\.name) == ["notes 2.txt"] })

            // With Option: a copy, and the original stays.
            list.drops.modifiers = { .option }
            let notes10 = scratch.url.appendingPathComponent("notes 10.txt")
            let second = FakeDraggingInfo(files: [notes10], sequence: 2)
            #expect(list.outlineView(outline, validateDrop: second, proposedItem: nil, proposedChildIndex: -1) == .copy)
            #expect(list.outlineView(outline, acceptDrop: second, item: nil, childIndex: -1))
            await controller.fileChange?.value
            #expect(names(in: project).contains("notes 10.txt"))
            #expect(names(in: scratch.url).contains("notes 10.txt"))
            list.drops.modifiers = { [] }

            // On a folder's row: into that folder.
            #expect(await HiddenWindows.waitUntil(10) { outline.numberOfRows == 6 })
            let sources = try node("Sources")
            let notes = project.appendingPathComponent("notes.txt")
            let third = FakeDraggingInfo(files: [notes], sequence: 3)
            #expect(list.outlineView(outline, validateDrop: third, proposedItem: sources, proposedChildIndex: NSOutlineViewDropOnItemIndex) == .move)
            #expect(list.outlineView(outline, acceptDrop: third, item: sources, childIndex: NSOutlineViewDropOnItemIndex))
            await controller.fileChange?.value
            #expect(FileManager.default.fileExists(atPath: project.appendingPathComponent("Sources/notes.txt").path))

            // Nothing: a file on a file's row is in that row's folder already; a folder on itself.
            let readme = try node("README.md")
            let fourth = FakeDraggingInfo(files: [project.appendingPathComponent("Package.swift")], sequence: 4)
            #expect(list.outlineView(outline, validateDrop: fourth, proposedItem: readme, proposedChildIndex: NSOutlineViewDropOnItemIndex) == [])
            let fifth = FakeDraggingInfo(files: [project.appendingPathComponent("Sources")], sequence: 5)
            #expect(list.outlineView(outline, validateDrop: fifth, proposedItem: sources, proposedChildIndex: NSOutlineViewDropOnItemIndex) == [])
            // A source that only lets its files be copied: a copy even on the same disk.
            let sixth = FakeDraggingInfo(files: [scratch.url.appendingPathComponent("notes 10.txt")], sequence: 6, allows: .copy)
            #expect(list.outlineView(outline, validateDrop: sixth, proposedItem: sources, proposedChildIndex: NSOutlineViewDropOnItemIndex) == .copy)
        }

        @Test func filesDroppedOnAColumnGoIntoItsFolderOrTheFolderRowTheyAreOn() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, _, project) = try await openProject(.column, scratch)
            let strip = try #require(controller.content as? ColumnStripViewController)
            let pane = try #require(strip.panes.last)
            #expect(pane.folderURL.map(Location.key) == Location.key(project))
            pane.drops.modifiers = { [] }
            let notes2 = scratch.url.appendingPathComponent("notes 2.txt")
            let first = FakeDraggingInfo(files: [notes2], sequence: 1)
            #expect(pane.tableView(pane.table, validateDrop: first, proposedRow: 0, proposedDropOperation: .above) == .move)
            #expect(pane.tableView(pane.table, acceptDrop: first, row: 0, dropOperation: .above))
            await controller.fileChange?.value
            #expect(names(in: project).contains("notes 2.txt"))
            // On the row of a folder: into it.
            let sourcesRow = try #require(pane.row(of: project.appendingPathComponent("Sources", isDirectory: true)) ?? pane.row(of: project.appendingPathComponent("Sources")))
            let second = FakeDraggingInfo(files: [scratch.url.appendingPathComponent("notes 10.txt")], sequence: 2)
            #expect(pane.tableView(pane.table, validateDrop: second, proposedRow: sourcesRow, proposedDropOperation: .on) == .move)
            #expect(pane.tableView(pane.table, acceptDrop: second, row: sourcesRow, dropOperation: .on))
            await controller.fileChange?.value
            #expect(FileManager.default.fileExists(atPath: project.appendingPathComponent("Sources/notes 10.txt").path))
        }

        // MARK: Tags

        private func tags(_ url: URL) -> [String] {
            FileTags.read(url)
        }

        /// Control-1 puts the first favourite tag on (Finder's seven colours when it has none: Red), and
        /// takes it off again when every selected item has it; Control-0 takes every tag off; Undo puts
        /// back what was there.
        @Test func favouriteTagsGoOnAndOffAndControlZeroTakesEveryTagOff() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(.list, scratch)
            let notes = project.appendingPathComponent("notes.txt")
            let readme = project.appendingPathComponent("README.md")
            controller.content.select([notes, readme])
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.count == 2 })
            let red = NSMenuItem(title: "", action: #selector(BrowserWindowController.toggleFavoriteTag(_:)), keyEquivalent: "1")
            red.tag = 1
            #expect(controller.validateUserInterfaceItem(red))
            #expect(red.title == "Red")
            #expect(red.state == .off)
            controller.toggleFavoriteTag(red)
            await controller.fileChange?.value
            #expect(tags(notes) == ["Red"])
            #expect(tags(readme) == ["Red"])
            #expect(world.operations.undoManager.undoMenuItemTitle == "Undo Add Tag “Red”")
            // The rows learn of it (the folder is watched), and the menu item is ticked.
            #expect(await HiddenWindows.waitUntil(10) { controller.content.selectedItems.allSatisfy { $0.tags == ["Red"] } })
            #expect(controller.validateUserInterfaceItem(red))
            #expect(red.state == .on)
            // Again: off, since both have it.
            controller.toggleFavoriteTag(red)
            await controller.fileChange?.value
            #expect(tags(notes).isEmpty)
            // Two tags on, then Control-0.
            try FileTags.write(["Red", "Work"], to: notes)
            controller.removeAllTags(nil)
            await controller.fileChange?.value
            #expect(tags(notes).isEmpty)
            #expect(world.operations.undoManager.undoMenuItemTitle == "Undo Edit Tags")
            world.operations.undoManager.undo()
            await world.operations.idle()
            #expect(tags(notes) == ["Red", "Work"])
            // A tag that is not a favourite has no key: Control-8 is nothing.
            let eighth = NSMenuItem(title: "", action: #selector(BrowserWindowController.toggleFavoriteTag(_:)), keyEquivalent: "8")
            eighth.tag = 8
            #expect(!controller.validateUserInterfaceItem(eighth))
        }

        /// The Tags… editor: what is typed there becomes an item's tags; with several items it shows the
        /// tags they all have, and adds and takes off for each of them.
        @Test func theTagsEditorSetsTagsAndWithSeveralItemsAddsAndTakesOffForEach() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(.list, scratch)
            let notes = project.appendingPathComponent("notes.txt")
            let readme = project.appendingPathComponent("README.md")
            try FileTags.write(["Red", "Work"], to: notes)
            try FileTags.write(["Work"], to: readme)
            controller.content.select([notes])
            #expect(await HiddenWindows.waitUntil(10) { controller.content.selectedItems.first?.tags == ["Red", "Work"] })
            var shown: [String] = []
            world.windows.answers = [.alertFirstButtonReturn]
            world.windows.beforeAnswering = { alert in
                let field = alert.accessoryView as? NSTokenField
                shown = BrowserWindowController.tagNames(in: field?.objectValue)
                field?.objectValue = ["Work", "Done"]
            }
            controller.editTags(nil)
            await controller.fileChange?.value
            #expect(shown == ["Red", "Work"])
            #expect(tags(notes) == ["Work", "Done"])

            // Both: the editor shows what they share (Work); taking Work out and adding Later applies to each.
            controller.content.select([notes, readme])
            #expect(await HiddenWindows.waitUntil(10) {
                controller.content.selectedItems.count == 2 && controller.content.selectedItems.first { $0.name == "notes.txt" }?.tags == ["Work", "Done"]
            })
            world.windows.answers = [.alertFirstButtonReturn]
            world.windows.beforeAnswering = { alert in
                let field = alert.accessoryView as? NSTokenField
                shown = BrowserWindowController.tagNames(in: field?.objectValue)
                field?.objectValue = ["Later"]
            }
            controller.editTags(nil)
            await controller.fileChange?.value
            #expect(shown == ["Work"])
            #expect(tags(notes) == ["Done", "Later"])
            #expect(tags(readme) == ["Later"])
            // Cancel changes nothing.
            world.windows.answers = [.alertSecondButtonReturn]
            world.windows.beforeAnswering = { alert in (alert.accessoryView as? NSTokenField)?.objectValue = [] }
            controller.editTags(nil)
            await controller.fileChange?.value
            #expect(tags(readme) == ["Later"])
        }

        /// Put Back in the Trash: an item Explorer moved there goes back where it was (by Explorer's own
        /// journal), the menus show Put Back in place of Move to Trash, and an item nobody noted is said.
        @Test func putBackReturnsWhatExplorerTrashedAndSaysWhatNobodyNoted() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let trash = scratch.url.appendingPathComponent(".Trash", isDirectory: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let inTrash = trash.appendingPathComponent("notes.txt")
            let stray = trash.appendingPathComponent("stray.txt")
            FileManager.default.createFile(atPath: inTrash.path, contents: Data("note".utf8))
            FileManager.default.createFile(atPath: stray.path, contents: Data("?".utf8))
            let original = scratch.url.appendingPathComponent("Projects/Explorer/notes again.txt")
            let world = realWorld(.list, scratch: scratch)
            await world.services.trashJournal?.note([(original: original, inTrash: inTrash)])
            let controller = BrowserWindowController(services: world.services, location: .folder(trash))
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay)
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
            controller.content.select([inTrash])
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.map(\.name) == ["notes.txt"] })
            // The menus: in the Trash the File menu's Move to Trash is Put Back (the same key), and on.
            let back = NSMenuItem(title: "Put Back", action: #selector(BrowserWindowController.putBack(_:)), keyEquivalent: "")
            let toTrash = NSMenuItem(title: "Move to Trash", action: #selector(BrowserWindowController.moveToTrash(_:)), keyEquivalent: "")
            #expect(controller.validateUserInterfaceItem(back))
            #expect(controller.validateUserInterfaceItem(toTrash))
            #expect(toTrash.title == "Put Back")
            // Command-Delete there puts back.
            controller.moveToTrash(nil)
            await controller.fileChange?.value
            #expect(FileManager.default.fileExists(atPath: original.path))
            #expect(!FileManager.default.fileExists(atPath: inTrash.path))
            #expect(await world.services.trashJournal?.original(of: inTrash) == nil)
            // An item neither Finder nor Explorer noted: said, and left where it is.
            controller.content.select([stray])
            #expect(await HiddenWindows.waitUntil(10) { controller.content.selectedItems.map(\.name) == ["stray.txt"] })
            controller.putBack(nil)
            await controller.fileChange?.value
            #expect(world.windows.asked.last?.messageText.contains("doesn’t know where") == true)
            #expect(FileManager.default.fileExists(atPath: stray.path))
        }

        /// Nothing is dropped into the Trash folder by hand (Move to Trash is what puts things there).
        @Test func nothingIsDroppedIntoTheTrashFolder() throws {
            let drops = FileDrops()
            drops.modifiers = { [] }
            let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
            let drag = FakeDraggingInfo(files: [URL(fileURLWithPath: NSTemporaryDirectory())], sequence: 1)
            #expect(drops.action(for: drag, into: trash) == .none)
        }

        /// Empty Trash asks Finder's question, then erases what is in the Trash folders (every disk's) and
        /// nothing else; an empty Trash only makes the sound; with Option no question is asked.
        @Test func emptyTrashAsksThenErasesWhatIsInTheTrashFoldersAndNothingElse() async throws {
            let scratch = try Scratch()
            let trash = scratch.url.appendingPathComponent(".Trash", isDirectory: true)
            let other = scratch.url.appendingPathComponent("Disk/.Trashes/501", isDirectory: true)
            for folder in [trash, other] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            FileManager.default.createFile(atPath: trash.appendingPathComponent("old.txt").path, contents: Data("x".utf8))
            FileManager.default.createFile(atPath: other.appendingPathComponent("older.txt").path, contents: Data("x".utf8))
            let world = TestWorld()
            world.services.trashFolders = { [trash, other] }
            let (controller, _) = makeWindow(world)
            let outside = names(in: scratch.url)

            // Cancel: nothing goes.
            world.windows.answers = [.alertSecondButtonReturn]
            controller.emptyTrash(nil)
            await controller.fileChange?.value
            #expect(world.windows.asked.last?.messageText == "Are you sure you want to permanently erase the items in the Trash?")
            #expect(world.windows.asked.last?.buttons.map(\.title) == ["Empty Trash", "Cancel"])
            #expect(names(in: trash) == ["old.txt"])

            // Empty Trash: both Trash folders are emptied, and nothing beside them is touched.
            world.windows.answers = [.alertFirstButtonReturn]
            controller.emptyTrash(nil)
            await controller.fileChange?.value
            #expect(names(in: trash).isEmpty && names(in: other).isEmpty)
            #expect(names(in: scratch.url) == outside)
            #expect(FileManager.default.fileExists(atPath: scratch.url.appendingPathComponent("notes 2.txt").path))

            // An empty Trash: the sound, and no question.
            let asked = world.windows.asked.count
            controller.emptyTrash(nil)
            await controller.fileChange?.value
            #expect(world.windows.asked.count == asked)
            #expect(world.feedback.errorSounds == 1)

            // One item is named in the question; with Option there is no question.
            FileManager.default.createFile(atPath: trash.appendingPathComponent("one.txt").path, contents: Data("x".utf8))
            world.windows.answers = [.alertSecondButtonReturn]
            controller.emptyTrash(nil)
            await controller.fileChange?.value
            #expect(world.windows.asked.last?.messageText == "Are you sure you want to permanently erase “one.txt”?")
            controller.emptyTrashWithoutAsking(nil)
            await controller.fileChange?.value
            #expect(names(in: trash).isEmpty)
            #expect(world.windows.asked.count == asked + 1)
            controller.window?.close()
        }

        /// The Trash is a folder Explorer lists like any other, and every command worked in it: Move to
        /// Trash on what is there already, Rename (Finder's Put Back finds an item by its name), Duplicate,
        /// New Folder. Finder offers none of them there, and neither does Explorer now.
        @Test(arguments: [ViewStyle.list, .column]) func inTheTrashNothingIsRenamedCopiedOrTrashedAgain(style: ViewStyle) async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let trash = scratch.url.appendingPathComponent(".Trash", isDirectory: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let old = trash.appendingPathComponent("old.txt")
            FileManager.default.createFile(atPath: old.path, contents: Data("thrown away".utf8))
            let world = realWorld(style, scratch: scratch)
            let controller = BrowserWindowController(services: world.services, location: .folder(trash))
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay)
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
            func isOn(_ action: Selector) -> Bool {
                controller.validateUserInterfaceItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
            }
            world.pasteboard.clearContents()
            world.pasteboard.writeObjects([scratch.url.appendingPathComponent("notes 2.txt") as NSURL])
            #expect(!isOn(#selector(BrowserWindowController.newFolder(_:))))
            #expect(!isOn(#selector(BrowserWindowController.paste(_:))))
            #expect(!isOn(#selector(BrowserWindowController.moveItemsHere(_:))))
            controller.content.select([old])
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.map(\.name) == ["old.txt"] })
            for action in [#selector(BrowserWindowController.renameSelection(_:)), #selector(BrowserWindowController.duplicateSelection(_:)),
                           #selector(BrowserWindowController.makeAlias(_:)), #selector(BrowserWindowController.newFolderWithSelection(_:))] {
                #expect(!isOn(action))
            }
            // Command-Delete there is Put Back, never a second move to the Trash.
            let toTrash = NSMenuItem(title: "Move to Trash", action: #selector(BrowserWindowController.moveToTrash(_:)), keyEquivalent: "")
            #expect(controller.validateUserInterfaceItem(toTrash))
            #expect(toTrash.title == "Put Back")
            // Looking at it, opening it, copying it out and Get Info stay.
            #expect(isOn(#selector(BrowserWindowController.copy(_:))))
            #expect(isOn(#selector(BrowserWindowController.openSelection(_:))))
            #expect(isOn(#selector(BrowserWindowController.quickLookSelection(_:))))
            // No way round the menu: F2 opens no editor, and the command itself moves nothing (nobody
            // noted where this item was, so Put Back only says so).
            #expect(!controller.content.beginRename(with: nil))
            try pressF2(controller)
            #expect(editorText(controller) == nil)
            controller.moveToTrash(nil)
            await controller.fileChange?.value
            #expect(names(in: trash) == ["old.txt"])
            #expect(world.trash.names.isEmpty)
            #expect(!world.operations.undoManager.canUndo)
        }

        /// A list with a folder open and Select All: the folder and what is inside it are all selected.
        /// Move to Trash moved the folder and then stopped at the first item inside it, which had gone
        /// with it, saying it "can't be moved to the Trash", and left the rest of the selection behind.
        @Test func selectAllWithAFolderOpenInTheListGoesToTheTrashWithoutAComplaint() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, world, project) = try await openProject(.list, scratch)
            FileManager.default.createFile(atPath: project.appendingPathComponent("Sources/main.swift").path, contents: Data("print(1)".utf8))
            // Open "Sources" in place, then select every row, as Command-A does.
            let list = try #require(controller.content as? ListViewController)
            let outline = list.outline
            let sources = (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? ListNode }.first { $0.item.name == "Sources" }
            let folder = try #require(sources)
            outline.expandItem(folder)
            #expect(await HiddenWindows.waitUntil(10) { outline.numberOfRows == 5 })
            outline.selectAll(nil)
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.count == 5 })
            #expect(controller.content.selectedItems.map(\.name).contains("main.swift"))
            controller.moveToTrash(nil)
            await controller.fileChange?.value
            #expect(world.windows.asked.isEmpty)
            #expect(names(in: project).isEmpty)
            #expect(world.trash.names == ["README.md", "Package.swift", "Sources", "notes.txt"])
            #expect(world.operations.undoManager.undoMenuItemTitle == "Undo Move of 4 Items")
            world.operations.undoManager.undo()
            await world.operations.idle()
            #expect(names(in: project) == ["README.md", "notes.txt", "Package.swift", "Sources"])
            #expect(FileManager.default.fileExists(atPath: project.appendingPathComponent("Sources/main.swift").path))
        }

        @Test func theCommandsAreOfferedOnlyWhereTheyCanWork() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let (controller, _, project) = try await openProject(.list, scratch)
            func isOn(_ action: Selector) -> Bool {
                controller.validateUserInterfaceItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
            }
            #expect(isOn(#selector(BrowserWindowController.newFolder(_:))))
            #expect(!isOn(#selector(BrowserWindowController.renameSelection(_:))))
            #expect(!isOn(#selector(BrowserWindowController.newFolderWithSelection(_:))))
            await select("notes.txt", in: project, controller)
            #expect(isOn(#selector(BrowserWindowController.renameSelection(_:))))
            let gather = NSMenuItem(title: "", action: #selector(BrowserWindowController.newFolderWithSelection(_:)), keyEquivalent: "")
            #expect(controller.validateUserInterfaceItem(gather))
            #expect(gather.title == "New Folder with “notes.txt”")
            // While a name is being typed the file commands step back, and Undo belongs to the typing.
            controller.renameSelection(nil)
            #expect(!isOn(#selector(BrowserWindowController.newFolder(_:))))
            let window = try #require(controller.window)
            #expect(window.undoManager !== controller.services.operations.undoManager)
            HiddenWindows.key("\u{1b}", keyCode: 53, in: window)
            #expect(window.undoManager === controller.services.operations.undoManager)
            // A place that is not a folder has nowhere to put a new folder.
            controller.open(.recents)
            #expect(!isOn(#selector(BrowserWindowController.newFolder(_:))))
        }

        @Test func aFolderThatDoesNotExistSaysSoInsteadOfListing() async throws {
            let scratch = try Scratch()
            let world = realWorld(.list, scratch: scratch)
            let missing = scratch.url.appendingPathComponent("no such folder", isDirectory: true)
            let controller = BrowserWindowController(services: world.services, location: .folder(missing))
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .failed(.notFound(missing)) })
            controller.window?.close()
        }

        /// The file view runs on under the sidebar (`automaticallyAdjustsSafeAreaInsets`, as Finder's columns
        /// do); the path bar and the status bar under it must not: what they show starts where the sidebar
        /// ends (asked in review, 2026-11-26).
        @Test func thePathAndStatusBarsStartWhereTheSidebarEnds() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let world = realWorld(.list, scratch: scratch) {
                $0.showsPathBar = true
                $0.showsStatusBar = true
                $0.showsSidebar = true
            }
            let project = scratch.url.appendingPathComponent("Projects/Explorer", isDirectory: true)
            let controller = BrowserWindowController(services: world.services, location: .folder(project))
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1000, height: 600))
            func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }
            for style in [ViewStyle.list, .column] {
                controller.setViewStyle(style)
                #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
                window.contentView?.layoutSubtreeIfNeeded()
                let sidebarEdge = frame(controller.sidebar.viewController.view).maxX
                #expect(sidebarEdge > 100)
                let path = frame(controller.pathBar.pathControl)
                let status = frame(controller.statusBar.view)
                #expect(path.minX >= sidebarEdge, "\(style): the path starts at \(path.minX), the sidebar ends at \(sidebarEdge)")
                #expect(status.minX >= sidebarEdge - 1, "\(style): the status bar starts at \(status.minX), the sidebar ends at \(sidebarEdge)")
            }
            controller.window?.close()
        }

        @Test(.enabled(if: HiddenWindows.picturesPossible)) func picturesOfTheWindowInColumnAndListView() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let world = realWorld(.column, scratch: scratch) {
                $0.columnTextSize = 17
                $0.listTextSize = 16
                $0.showsPathBar = true
                $0.showsStatusBar = true
            }
            world.services.icons = SystemIcons()
            let project = scratch.url.appendingPathComponent("Projects/Explorer", isDirectory: true)
            let controller = BrowserWindowController(services: world.services, location: .folder(project))
            let window = try #require(controller.window as? ExplorerWindow)
            window.appearance = NSAppearance(named: .darkAqua)
            window.setContentSize(NSSize(width: 1180, height: 640))
            try HiddenWindows.show(window, .belowDesktop)
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
            controller.content.select([project.appendingPathComponent("notes.txt")])
            await HiddenWindows.settle(1.5)
            try HiddenWindows.checkNothingVisible()
            try HiddenWindows.saveSnapshot(window, named: "window-column-view")
            controller.setViewStyle(.list)
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
            await HiddenWindows.settle(1.0)
            try HiddenWindows.checkNothingVisible()
            try HiddenWindows.saveSnapshot(window, named: "window-list-view")
            controller.focusAddressBar(nil)
            await HiddenWindows.settle(0.4)
            try HiddenWindows.saveSnapshot(window, named: "window-address-bar-editing")
            controller.window?.close()
        }

        /// A window on the real file views comes up with the keyboard in its files, in every view, with the
        /// path standing in the window's content: the path is not being edited, and a letter typed picks the
        /// file whose name starts with it. The same after the view is changed.
        @Test(arguments: [ViewStyle.icon, .list, .column])
        func aWindowComesUpWithTheKeyboardInItsFilesNotInItsPath(style: ViewStyle) async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let world = realWorld(style, scratch: scratch)
            world.services.components = EveryRealPart()
            let controller = BrowserWindowController(services: world.services, location: .folder(scratch.url))
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1000, height: 600))
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
            await HiddenWindows.settle(0.3)
            #expect(controller.pathIsAtBottom)
            switch style {
            case .icon: #expect(controller.content is IconViewController)
            case .list: #expect(controller.content is ListViewController)
            case .column: #expect(controller.content is ColumnStripViewController)
            case .gallery: #expect(controller.content is GalleryViewController)
            }
            func theFilesHaveTheKeyboard(_ letter: String, picks name: String, _ when: String) async {
                #expect(!controller.addressBar.isEditing, "\(when)")
                #expect(controller.addressBar.field.currentEditor() == nil, "\(when)")
                HiddenWindows.type(letter, into: window)
                await HiddenWindows.settle(0.2)
                #expect(controller.content.selectedItems.map(\.name) == [name], "\(when): “\(letter)” typed")
                #expect(!controller.addressBar.isEditing, "\(when), after a letter")
                // (Long enough for the next letter to start a new name.)
                await HiddenWindows.settle(1.2)
            }
            // (A file: a folder picked in column view would be opened in the next column.)
            await theFilesHaveTheKeyboard("n", picks: "notes 2.txt", "as the window comes up in \(style)")
            let other: ViewStyle = style == .list ? .column : .list
            controller.setViewStyle(other)
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
            await HiddenWindows.settle(0.3)
            await theFilesHaveTheKeyboard("a", picks: "archive", "after changing to \(other)")
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }

        /// Folders are really listed; Recents lists what the test says.
        private final class RealFoldersWithRecents: ItemSourceProviding {
            let recents: [FileItem]

            init(recents: [FileItem]) { self.recents = recents }

            func source(for location: Location) -> any ItemSource {
                if case .folder(let url) = location { return DirectorySource(url: url) }
                if case .recents = location { return FakeItemSource(recents) }
                return FakeItemSource()
            }
        }

        /// Recents on the real file views, with a file selected: its path in the strip at the window's foot,
        /// the place's name before and after, and the folders that lead to the file while the folders key is
        /// held. With pictures of each, for a look.
        @Test(.enabled(if: HiddenWindows.picturesPossible)) func recentsShowsThePathOfTheFileSelectedInTheStrip() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let project = scratch.url.appendingPathComponent("Projects/Explorer", isDirectory: true)
            let files = ["notes.txt", "Package.swift", "README.md"].map { project.appendingPathComponent($0) }
                + [scratch.url.appendingPathComponent("notes 2.txt")]
            let recents = files.map { FileItem.fixture($0.path, size: 30, modified: Date(), kind: "Document") }
            let world = realWorld(.list, scratch: scratch) { $0.listTextSize = 16 }
            world.services.sources = RealFoldersWithRecents(recents: recents)
            world.services.icons = SystemIcons()
            let controller = BrowserWindowController(services: world.services, location: .recents)
            controller.foldersDelay = .zero
            let window = try #require(controller.window as? ExplorerWindow)
            window.appearance = NSAppearance(named: .darkAqua)
            window.setContentSize(NSSize(width: 814, height: 419))
            try HiddenWindows.show(window, .belowDesktop)
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded && controller.content.summary.itemCount == 4 })
            await HiddenWindows.settle(0.8)
            let bar = controller.addressBar
            #expect(bar.content == .place("Recents"))
            try HiddenWindows.saveSnapshot(window, named: "recents-1-nothing-selected")

            let readme = project.appendingPathComponent("README.md")
            controller.content.select([readme])
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.map(\.url) == [readme] })
            #expect(bar.content == .item(readme.path, isFolder: false))
            #expect(bar.field.stringValue == readme.path)
            #expect(!bar.view.isHidden && controller.addressAccessory.holds(bar.view))
            await HiddenWindows.settle(0.8)
            try HiddenWindows.checkNothingVisible()
            try HiddenWindows.saveSnapshot(window, named: "recents-2-file-selected")

            // The folders key: the folders that lead to the file, each to be clicked.
            controller.modifiersChanged([.option])
            await controller.foldersSwitch?.value
            #expect(controller.addressAccessory.showsFolders)
            // (The bar's steps are of the path as the system writes it, without the link the temporary
            // folder is reached through.)
            #expect(controller.folderBar.components.last?.url.standardizedFileURL.path == readme.standardizedFileURL.path)
            #expect(controller.folderBar.components.suffix(3).map(\.title) == ["Projects", "Explorer", "README.md"])
            await HiddenWindows.settle(0.8)
            try HiddenWindows.saveSnapshot(window, named: "recents-3-folders-key-held")
            controller.modifiersChanged([])

            // Another file: its path. Two, and none: the place's name.
            let other = scratch.url.appendingPathComponent("notes 2.txt")
            controller.content.select([other])
            #expect(await HiddenWindows.waitUntil { bar.field.stringValue == other.path })
            controller.content.select([readme, other])
            #expect(await HiddenWindows.waitUntil { bar.content == .place("Recents") })
            controller.content.select([])
            #expect(await HiddenWindows.waitUntil { controller.content.selectedItems.isEmpty })
            #expect(bar.content == .place("Recents"))
            #expect(bar.field.stringValue == "Recents")
            controller.window?.close()
        }

        /// Pictures of the window with its path along its foot, for a look at it: in list view and in column
        /// view, with the status bar and without, while a path is typed, and with the folders key held.
        @Test(.enabled(if: HiddenWindows.picturesPossible)) func picturesOfTheWindowWithItsPathAtTheBottom() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try Scratch()
            let world = realWorld(.list, scratch: scratch) {
                $0.columnTextSize = 17
                $0.listTextSize = 16
                $0.showsStatusBar = true
            }
            world.services.icons = SystemIcons()
            world.services.components = EveryRealPart()
            let project = scratch.url.appendingPathComponent("Projects/Explorer", isDirectory: true)
            let controller = BrowserWindowController(services: world.services, location: .folder(project))
            controller.foldersDelay = .zero
            let window = try #require(controller.window as? ExplorerWindow)
            window.appearance = NSAppearance(named: .darkAqua)
            window.setContentSize(NSSize(width: 1000, height: 560))
            try HiddenWindows.show(window, .belowDesktop)
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
            controller.content.select([project.appendingPathComponent("notes.txt")])
            await HiddenWindows.settle(1.5)
            try HiddenWindows.checkNothingVisible()
            try HiddenWindows.saveSnapshot(window, named: "path-at-bottom-1-list")
            controller.setViewStyle(.column)
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
            await HiddenWindows.settle(1.0)
            try HiddenWindows.saveSnapshot(window, named: "path-at-bottom-2-columns")
            world.settings.update { $0.showsStatusBar = false }
            await HiddenWindows.settle(0.6)
            try HiddenWindows.saveSnapshot(window, named: "path-at-bottom-3-no-status-bar")
            // A path being typed, with the list of what the folder holds above the bar.
            controller.focusAddressBar(nil)
            HiddenWindows.type("/", into: window)
            #expect(await HiddenWindows.waitUntil(5) { !controller.addressBar.suggestions.isEmpty })
            await HiddenWindows.settle(0.5)
            try HiddenWindows.checkNothingVisible()
            try HiddenWindows.saveSnapshot(window, named: "path-at-bottom-4-typing")
            // Escape closes the list, and again leaves the bar.
            HiddenWindows.key("\u{1b}", keyCode: 53, in: window)
            HiddenWindows.key("\u{1b}", keyCode: 53, in: window)
            #expect(!controller.addressBar.isEditing)
            // A narrow window; then with the folders key held: Finder's path bar in the strip.
            window.setContentSize(NSSize(width: 814, height: 419))
            await HiddenWindows.settle(0.8)
            try HiddenWindows.saveSnapshot(window, named: "path-at-bottom-5-narrow")
            controller.modifiersChanged([.option])
            await controller.foldersSwitch?.value
            await HiddenWindows.settle(1.0)
            #expect(controller.addressAccessory.showsFolders)
            try HiddenWindows.saveSnapshot(window, named: "path-at-bottom-6-folders-key-held")
            controller.modifiersChanged([])
            // In list view, where the rows run on under the strip.
            controller.setViewStyle(.list)
            #expect(await HiddenWindows.waitUntil { controller.content.summary.state == .loaded })
            await HiddenWindows.settle(0.8)
            try HiddenWindows.saveSnapshot(window, named: "path-at-bottom-7-narrow-list")
            // A long list: its rows end at the strip (what is under the strip is the strip's own).
            controller.open(.folder(URL(fileURLWithPath: "/System/Library/CoreServices", isDirectory: true)))
            #expect(await HiddenWindows.waitUntil(15) { controller.content.summary.state == .loaded && controller.content.summary.itemCount > 50 })
            await HiddenWindows.settle(1.0)
            try HiddenWindows.saveSnapshot(window, named: "path-at-bottom-8-long-list")
            controller.setViewStyle(.icon)
            #expect(await HiddenWindows.waitUntil(15) { controller.content.summary.state == .loaded })
            await HiddenWindows.settle(1.0)
            try HiddenWindows.saveSnapshot(window, named: "path-at-bottom-9-icons")
            controller.window?.close()
        }
    }
}
