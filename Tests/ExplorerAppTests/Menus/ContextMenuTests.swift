import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

/// The right-click menus and Get Info. No menu is popped up: each is built and looked at.
extension UITests {
    @Suite struct ContextMenuTests {
        private func makeWindow(_ world: TestWorld) -> (BrowserWindowController, StubContentView) {
            let controller = BrowserWindowController(services: world.services,
                                                     location: .folder(URL(fileURLWithPath: "/fixtures/a", isDirectory: true)))
            return (controller, world.components.contentViews[world.components.contentViews.count - 1])
        }

        /// The titles of a menu's items; a separator is "-".
        private func titles(_ menu: NSMenu) -> [String] {
            menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
        }

        @Test func aContextMenuHoldsWhatExplorerPutInItAndNoServices() {
            // AppKit appends the Services that take files to a context menu, unless the menu says no: for a file
            // those are Finder's "Show in Finder" and "Show Info in Finder".
            let menu = NSMenu()
            #expect(menu.allowsContextMenuPlugIns)
            #expect(ContextMenus.shown(menu) === menu)
            #expect(!menu.allowsContextMenuPlugIns)
            #expect(ContextMenus.shown(nil) == nil)
        }

        @Test func aFileOffersOpenOpenWithInfoQuickLookCopyAndShare() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            let file = FileItem.fixture("/fixtures/a/report.pdf")
            files.userSelects([file])
            let menu = ContextMenus.menu(for: [file], in: controller)
            let shown = titles(menu)
            #expect(Array(shown.prefix(16)) == ["Open", "Open With", "Always Open With", "-", "Move to Trash", "Delete Immediately…", "-", "Get Info",
                                                "Rename", "Compress “report.pdf”", "Duplicate", "Make Alias", "Quick Look", "Copy",
                                                "Copy as Pathname", "-"])
            // Then the share item (the system's own), and the tags: Finder's row of colour dots and Tags….
            #expect(shown.count == 20)
            #expect(Array(shown.suffix(3)) == ["-", "Tags", "Tags…"])
            // The symbols that are shown: for these commands and no other but Share, whose item is the system's. (The
            // system gives some commands, Copy for one, a symbol by itself and leaves it out on macOS 27.)
            if #available(macOS 27.0, *) {
                let shownSymbols = menu.items.filter { $0.image != nil && $0.preferredImageVisibility == .visible && !$0.title.hasPrefix("Share") }
                #expect(shownSymbols.map(\.title) == ["Move to Trash", "Delete Immediately…", "Tags…"])
            }
            #expect(menu.item(withTitle: "Tags")?.submenu?.items.count == 7)
            #expect(menu.item(withTitle: "Open With")?.submenu != nil)
            #expect(menu.item(withTitle: "Copy as Pathname")?.isAlternate == true)
            // Option shows Always Open With and Delete Immediately… in place of Open With and Move to Trash.
            #expect(menu.item(withTitle: "Always Open With")?.isAlternate == true)
            #expect(menu.item(withTitle: "Always Open With")?.keyEquivalentModifierMask == [.option])
            #expect(menu.item(withTitle: "Delete Immediately…")?.isAlternate == true)
            // Every command goes to this window (the share item is the system's).
            let share = menu.items[16]
            #expect(menu.items.filter { $0.action != nil && $0.submenu == nil && $0 !== share }.allSatisfy { $0.target === controller })
            controller.window?.close()
        }

        @Test func aFolderOffersNewTabAndNewWindowAndAPackageItsContents() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            let folder = FileItem.fixture("/fixtures/a/sub", isDirectory: true)
            files.userSelects([folder])
            #expect(Array(titles(ContextMenus.menu(for: [folder], in: controller)).prefix(7)) == ["Open in New Tab", "Open in New Window", "-", "Move to Trash",
                                                                                              "Delete Immediately…", "-", "Get Info"])
            var app = FileItem.fixture("/fixtures/a/Tool.app", isDirectory: true)
            app.isPackage = true
            app.isApplication = true
            files.userSelects([app])
            #expect(Array(titles(ContextMenus.menu(for: [app], in: controller)).prefix(5)) == ["Open", "Open With", "Always Open With", "Show Package Contents", "-"])
            controller.window?.close()
        }

        @Test func anItemElsewhereAlsoOffersItsEnclosingFolder() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            let elsewhere = FileItem.fixture("/fixtures/other/found.txt")
            files.userSelects([elsewhere])
            #expect(titles(ContextMenus.menu(for: [elsewhere], in: controller)).suffix(2) == ["-", "Show in Enclosing Folder"])
            controller.window?.close()
        }

        @Test func theBackgroundOffersInfoAndSortBy() {
            let world = TestWorld()
            let (controller, _) = makeWindow(world)
            let menu = ContextMenus.menu(for: [], in: controller)
            #expect(titles(menu) == ["New Folder", "-", "Get Info", "-", "Use Groups", "Sort By"])
            #expect(menu.item(withTitle: "Sort By")?.submenu?.items.count == 8)
            controller.window?.close()
        }

        @Test func getInfoIsAskedForTheSelectionOrTheFolderShown() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            controller.getInfo(nil)
            #expect(world.info.requests.map { $0.map(\.path) } == [["/fixtures/a"]])
            let file = FileItem.fixture("/fixtures/a/report.pdf")
            files.userSelects([file])
            controller.getInfo(nil)
            #expect(world.info.requests.last == [file.url])
            controller.window?.close()
        }

        @Test func openWithOpensTheSelectedFilesWithTheChosenApp() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            let file = FileItem.fixture("/fixtures/a/report.pdf")
            let folder = FileItem.fixture("/fixtures/a/sub", isDirectory: true)
            files.userSelects([file, folder])
            let app = URL(fileURLWithPath: "/fixtures/Apps/Viewer.app", isDirectory: true)
            let item = NSMenuItem(title: "Viewer", action: #selector(BrowserWindowController.openSelectionWith(_:)), keyEquivalent: "")
            item.representedObject = app
            controller.openSelectionWith(item)
            #expect(world.workspace.opened.count == 1)
            #expect(world.workspace.opened.first?.urls == [file.url])
            #expect(world.workspace.opened.first?.application == app)
            controller.window?.close()
        }

        private func app(_ name: String, isDefault: Bool = false, version: String? = nil) -> OpenWithMenu.App {
            OpenWithMenu.App(url: URL(fileURLWithPath: "/fixtures/Apps/\(name) \(version ?? "").app", isDirectory: true), name: name,
                             isDefault: isDefault, version: version)
        }

        @Test func openWithListsTheAppsWithTheirIconsAsFinderDoes() {
            let store = URL(fileURLWithPath: "/fixtures/Apps/Store.app", isDirectory: true)
            let apps = [app("Viewer", isDefault: true), app("Editor"), app("Painter", version: "2.1")]
            let items = OpenWithMenu.items(for: apps, fileCount: 1, appStore: store, always: false, target: nil)
            #expect(items.map { $0.isSeparatorItem ? "-" : $0.title }
                    == ["Viewer (default)", "-", "Editor", "Painter (2.1)", "-", "App Store…", "Other…"])
            for item in items where (item.representedObject as? URL).map({ $0 != store }) == true {
                #expect(item.image?.size == NSSize(width: 16, height: 16))
                // Without this macOS 27 leaves the icons out of the menu, though the items have them.
                if #available(macOS 27.0, *) { #expect(item.preferredImageVisibility == .visible) }
            }
            // The name in the menu's own colour, what follows it in grey.
            let title = items[0].attributedTitle
            #expect(title?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .labelColor)
            #expect(title?.attribute(.foregroundColor, at: 6, effectiveRange: nil) as? NSColor == .secondaryLabelColor)
            #expect(items[5].image == nil && items[6].image == nil)
        }

        @Test func openWithForSeveralFilesOffersNoAppStoreAndSaysWhenThereIsNoApp() {
            let store = URL(fileURLWithPath: "/fixtures/Apps/Store.app", isDirectory: true)
            func titles(_ apps: [OpenWithMenu.App], _ count: Int) -> [String] {
                OpenWithMenu.items(for: apps, fileCount: count, appStore: store, always: false, target: nil).map { $0.isSeparatorItem ? "-" : $0.title }
            }
            #expect(titles([app("Viewer", isDefault: true)], 2) == ["Viewer (default)", "-", "Other…"])
            #expect(titles([], 2) == ["<None>", "-", "Other…"])
            #expect(titles([], 1) == ["<None>", "-", "App Store…", "Other…"])
        }

        @Test func theAppStoreNeverBecomesAFilesOwnApp() {
            let store = URL(fileURLWithPath: "/fixtures/Apps/Store.app", isDirectory: true)
            let items = OpenWithMenu.items(for: [app("Viewer", isDefault: true)], fileCount: 1, appStore: store, always: true, target: nil)
            #expect(items.first?.action == #selector(BrowserWindowController.alwaysOpenSelectionWith(_:)))
            #expect(items.first(where: { $0.title == "App Store…" })?.action == #selector(BrowserWindowController.openSelectionWith(_:)))
        }

        @Test func appsAreListedByNameAndTwoOfOneNameByTheirVersions() {
            func found(_ path: String, _ name: String, _ version: String? = nil) -> OpenWithMenu.Found {
                OpenWithMenu.Found(url: URL(fileURLWithPath: "/fixtures/\(path).app", isDirectory: true), name: name, version: version)
            }
            let all = [found("a/Editor", "Editor", "9.2"), found("b/Editor", "Editor", "10.0"), found("c/Editor", "Editor", "9.2"),
                       found("viewer 10", "viewer 10"), found("Viewer 9", "Viewer 9"), found("Painter", "Painter")]
            let listed = OpenWithMenu.listed(all, preferred: all[5].url)
            // The default first; then by name without regard to case, numbers by their value, the newer of two
            // copies first, and one entry for copies that are the same.
            #expect(listed.map(\.name) == ["Painter", "Editor", "Editor", "Viewer 9", "viewer 10"])
            #expect(listed.map(\.version) == [nil, "10.0", "9.2", nil, nil])
            #expect(listed.map(\.isDefault) == [true, false, false, false, false])
            #expect(OpenWithMenu.listed(all, preferred: nil).allSatisfy { !$0.isDefault })
        }

        @Test func aFileOfAnUnknownKindIsListedWithTheAppsThatOpenAnyFile() throws {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent("made.explorertestunknownkind")
            try Data("x".utf8).write(to: file)
            let text = folder.appendingPathComponent("made.txt")
            try Data("x".utf8).write(to: text)
            #expect(!OpenWithMenu.applications(for: file).isEmpty)
            let one = OpenWithMenu.applications(for: text), both = OpenWithMenu.applications(for: [text, file])
            #expect(one.first?.isDefault == true)
            #expect(Set(both.map(\.url)).isSubset(of: Set(one.map(\.url))))
            #expect(OpenWithMenu.applications(for: [URL]()).isEmpty)
        }

        @Test func alwaysOpenWithMakesTheAppEachFilesOwnThenOpensThem() async {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            let file = FileItem.fixture("/fixtures/a/report.pdf")
            let other = FileItem.fixture("/fixtures/a/notes.txt")
            files.userSelects([file, other])
            let app = URL(fileURLWithPath: "/fixtures/Apps/Viewer.app", isDirectory: true)
            let item = NSMenuItem(title: "Viewer", action: #selector(BrowserWindowController.alwaysOpenSelectionWith(_:)), keyEquivalent: "")
            item.representedObject = app
            controller.alwaysOpenSelectionWith(item)
            #expect(await HiddenWindows.waitUntil { world.workspace.opened.count == 1 })
            #expect(world.workspace.defaultsSet.map(\.file) == [file.url, other.url])
            #expect(world.workspace.defaultsSet.allSatisfy { $0.application == app })
            #expect(world.workspace.opened.first?.urls == [file.url, other.url])
            // The system refuses: Finder's LA21 says so, and the files still open.
            world.workspace.defaultsAccepted = false
            files.userSelects([file])
            controller.alwaysOpenSelectionWith(item)
            #expect(await HiddenWindows.waitUntil { world.workspace.opened.count == 2 })
            #expect(world.windows.asked.last?.messageText == "You can’t change the item “report.pdf” to always open in the selected application.")
            controller.window?.close()
        }

        @Test func otherAsksForAnAppWithFindersMessageAndItsAlwaysBox() async {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            let file = FileItem.fixture("/fixtures/a/report.pdf")
            files.userSelects([file])
            let app = URL(fileURLWithPath: "/fixtures/Apps/Editor.app", isDirectory: true)
            // Cancelled: nothing opens.
            world.windows.chosenApplications = [nil, (app, false), (app, true)]
            controller.openSelectionWithOther(nil)
            #expect(await HiddenWindows.waitUntil { world.windows.applicationQuestions.count == 1 })
            #expect(world.windows.applicationQuestions[0].message == "Choose an application to open the document “report.pdf”.")
            #expect(!world.windows.applicationQuestions[0].alwaysTicked)
            await HiddenWindows.settle(0.2)
            #expect(world.workspace.opened.isEmpty)
            // Chosen: opens with it, the file's own app unchanged.
            controller.openSelectionWithOther(nil)
            #expect(await HiddenWindows.waitUntil { world.workspace.opened.count == 1 })
            #expect(world.workspace.opened[0].application == app && world.workspace.defaultsSet.isEmpty)
            // From Always Open With: the box comes ticked, and the app becomes the file's own.
            controller.alwaysOpenSelectionWithOther(nil)
            #expect(await HiddenWindows.waitUntil { world.workspace.opened.count == 2 })
            #expect(world.windows.applicationQuestions[2].alwaysTicked)
            #expect(world.workspace.defaultsSet.map(\.file) == [file.url])
            controller.window?.close()
        }

        @Test func compressAndDeleteImmediatelyAreOfferedWithFindersTitles() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            let file = FileItem.fixture("/fixtures/a/report.pdf")
            let other = FileItem.fixture("/fixtures/a/notes.txt")
            let compress = NSMenuItem(title: "Compress", action: #selector(BrowserWindowController.compressSelection(_:)), keyEquivalent: "")
            let delete = NSMenuItem(title: "Delete Immediately…", action: #selector(BrowserWindowController.deleteImmediately(_:)), keyEquivalent: "")
            #expect(!controller.validateUserInterfaceItem(compress) && compress.title == "Compress")
            #expect(!controller.validateUserInterfaceItem(delete))
            files.userSelects([file])
            #expect(controller.validateUserInterfaceItem(compress) && compress.title == "Compress “report.pdf”")
            #expect(controller.validateUserInterfaceItem(delete))
            files.userSelects([file, other])
            #expect(controller.validateUserInterfaceItem(compress) && compress.title == "Compress 2 Items")
            // Items of different folders (a search's results): Compress is not offered.
            files.userSelects([file, FileItem.fixture("/fixtures/b/elsewhere.txt")])
            #expect(!controller.validateUserInterfaceItem(compress))
            #expect(ContextMenus.menu(for: [file, FileItem.fixture("/fixtures/b/elsewhere.txt")], in: controller).items
                .allSatisfy { $0.action != #selector(BrowserWindowController.compressSelection(_:)) })
            controller.window?.close()
        }

        @Test func itemsInICloudOfferDownloadNowAndRemoveDownload() async {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            var inCloud = FileItem.fixture("/fixtures/a/cloud.pdf")
            inCloud.cloud = CloudState(download: .notDownloaded)
            var here = FileItem.fixture("/fixtures/a/here.pdf")
            here.cloud = CloudState(download: .current)
            let plain = FileItem.fixture("/fixtures/a/plain.pdf")
            func titles(_ items: [FileItem]) -> [String] { ContextMenus.menu(for: items, in: controller).items.map(\.title) }
            // A file only in iCloud: Download Now, right after Move to Trash and Delete Immediately….
            files.userSelects([inCloud])
            let cloudMenu = titles([inCloud])
            let trash = cloudMenu.firstIndex(of: "Move to Trash")
            #expect(trash.map { Array(cloudMenu[$0...($0 + 2)]) } == ["Move to Trash", "Delete Immediately…", "Download Now"])
            #expect(!cloudMenu.contains("Remove Download"))
            // One on this Mac: Remove Download; several: Remove Downloads.
            #expect(titles([here]).contains("Remove Download") && !titles([here]).contains("Download Now"))
            var other = FileItem.fixture("/fixtures/a/other.pdf")
            other.cloud = CloudState(download: .downloaded)
            #expect(titles([here, other]).contains("Remove Downloads"))
            // An item that is not in iCloud has neither.
            #expect(!titles([plain]).contains("Download Now") && !titles([plain]).contains("Remove Download"))
            // One that is shared through iCloud: Finder's item for the system's own sharing window, right
            // after Share. Not for an item that is not shared, nor for several.
            var shared = FileItem.fixture("/fixtures/a/shared.pdf")
            shared.cloud = CloudState(download: .current, isShared: true)
            var sharedFolder = FileItem.fixture("/fixtures/a/Shared", isDirectory: true)
            sharedFolder.cloud = CloudState(download: .current, isShared: true)
            files.userSelects([shared])
            let sharedMenu = ContextMenus.menu(for: [shared], in: controller)
            let manage = sharedMenu.indexOfItem(withTitle: "Manage Shared File…")
            #expect(manage > 0 && sharedMenu.item(at: manage - 1)?.title.hasPrefix("Share") == true)
            #expect(titles([sharedFolder]).contains("Manage Shared Folder…"))
            #expect(!titles([here]).contains("Manage Shared File…") && !titles([shared, sharedFolder]).contains("Manage Shared File…"))
            controller.manageSharedItem(nil)
            #expect(world.workspace.sharingManaged == [shared.url])
            // The system has no window for it: said with the alert sound.
            world.workspace.managesSharing = false
            let sounds = world.feedback.errorSounds
            controller.manageSharedItem(nil)
            #expect(world.feedback.errorSounds == sounds + 1)

            files.userSelects([inCloud, here, plain])
            controller.downloadNow(nil)
            #expect(world.workspace.downloadsStarted == [inCloud.url])
            controller.removeDownload(nil)
            #expect(await HiddenWindows.waitUntil { world.workspace.downloadsRemoved == [here.url] })
            // Refused: said so.
            world.workspace.removesDownloads = false
            files.userSelects([here])
            controller.removeDownload(nil)
            #expect(await HiddenWindows.waitUntil { world.windows.asked.count == 1 })
            #expect(world.windows.asked[0].messageText == "The download of “here.pdf” couldn’t be removed.")
            controller.window?.close()
        }

        /// The control of the batch-rename window with Finder's identifier.
        private func control<T: NSView>(_ identifier: String, _ type: T.Type, in view: NSView?) -> T? {
            guard let view else { return nil }
            if let found = view as? T, found.accessibilityIdentifier() == identifier { return found }
            for sub in view.subviews {
                if let found = control(identifier, type, in: sub) { return found }
            }
            return nil
        }

        @Test func severalItemsAreRenamedAtOnceInFindersWindow() async throws {
            let world = TestWorld()
            let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            for name in ["IMG_1.jpg", "IMG_2.jpg", "other.txt"] {
                FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data("x".utf8))
            }
            let controller = BrowserWindowController(services: world.services, location: .folder(folder))
            let files = world.components.contentViews[world.components.contentViews.count - 1]
            let one = FileItem.fixture(folder.appendingPathComponent("IMG_1.jpg").path)
            let two = FileItem.fixture(folder.appendingPathComponent("IMG_2.jpg").path)
            files.userSelects([one, two])
            // Finder's titles: "Rename 2 Items…", in the menu bar and the right-click menu.
            let rename = NSMenuItem(title: "Rename", action: #selector(BrowserWindowController.renameSelection(_:)), keyEquivalent: "")
            #expect(controller.validateUserInterfaceItem(rename) && rename.title == "Rename 2 Items…")
            #expect(ContextMenus.menu(for: [one, two], in: controller).items.contains { $0.title == "Rename 2 Items…" })

            // Format, Name and Index, "Trip ": the example follows; Rename.
            world.windows.beforeAnswering = { [self] alert in
                let view = alert.accessoryView
                guard let kind = control("Format Popup", NSPopUpButton.self, in: view),
                      let custom = control("Custom Format Text", NSTextField.self, in: view) else { return }
                kind.selectItem(withTitle: "Format")
                kind.sendAction(kind.action, to: kind.target)
                custom.stringValue = "Trip "
                NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: custom)
            }
            world.windows.answers = [.alertFirstButtonReturn]
            controller.renameSelection(nil)
            #expect(await HiddenWindows.waitUntil {
                (try? FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()) == ["Trip 1.jpg", "Trip 2.jpg", "other.txt"]
            })
            let asked = try #require(world.windows.asked.first)
            #expect(asked.messageText == "Rename 2 Items")
            #expect(asked.buttons.map(\.title) == ["Rename", "Cancel"])
            // One undo step for both.
            #expect(world.operations.undoManager.undoActionName == "Rename 2 Items")

            // A name that is taken: nothing is renamed, and Finder's words say why.
            let renamedOne = FileItem.fixture(folder.appendingPathComponent("Trip 1.jpg").path)
            let renamedTwo = FileItem.fixture(folder.appendingPathComponent("Trip 2.jpg").path)
            files.userSelects([renamedOne, renamedTwo])
            world.windows.beforeAnswering = { [self] alert in
                let view = alert.accessoryView
                guard let kind = control("Format Popup", NSPopUpButton.self, in: view),
                      let find = control("Find Text", NSTextField.self, in: view),
                      let replace = control("Replace Text", NSTextField.self, in: view) else { return }
                kind.selectItem(withTitle: "Replace Text")
                find.stringValue = "2"
                replace.stringValue = "1"
            }
            world.windows.answers = [.alertFirstButtonReturn]
            controller.renameSelection(nil)
            #expect(await HiddenWindows.waitUntil { world.windows.asked.count == 3 })
            #expect(world.windows.asked[2].messageText == "The name “Trip 1.jpg” would be given to more than one item.")
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["Trip 1.jpg", "Trip 2.jpg", "other.txt"])
            controller.window?.close()
        }

        @Test func connectToServerMountsWithTheSystemsSignInAndShowsTheShare() async throws {
            let world = TestWorld()
            let (controller, _) = makeWindow(world)
            let share = URL(fileURLWithPath: "/fixtures/Volumes/Share", isDirectory: true)
            world.servers.answer = .success([share])
            world.windows.beforeAnswering = { alert in
                (alert.accessoryView as? ConnectToServerForm)?.field.stringValue = "smb://nas.local/Share"
            }
            world.windows.answers = [.alertFirstButtonReturn]
            controller.connectToServer(nil)
            #expect(await HiddenWindows.waitUntil { controller.location == .folder(share) })
            let asked = try #require(world.windows.asked.first)
            #expect(asked.messageText == "Connect to Server")
            #expect(asked.buttons.map(\.title) == ["Connect", "Cancel", "Browse"])
            #expect((asked.accessoryView as? ConnectToServerForm)?.field.placeholderString == "Server Address")
            #expect(world.servers.mounted == [URL(string: "smb://nas.local/Share")!])
            #expect(controller.recentServers == ["smb://nas.local/Share"])

            // The next time the server connected to last is offered.
            world.windows.beforeAnswering = nil
            world.windows.answers = [.alertSecondButtonReturn]
            controller.connectToServer(nil)
            #expect(await HiddenWindows.waitUntil { world.windows.asked.count == 2 })
            #expect((world.windows.asked[1].accessoryView as? ConnectToServerForm)?.field.objectValues as? [String] == ["smb://nas.local/Share"])

            // A failure is told in Finder's words; cancelling the sign-in says nothing.
            world.servers.answer = .failure(.failed("Connection refused"))
            controller.connect(to: URL(string: "smb://other.local")!)
            #expect(await HiddenWindows.waitUntil { world.windows.asked.count == 3 })
            #expect(world.windows.asked[2].messageText == "There was a problem connecting to the server “other.local”.")
            #expect(world.windows.asked[2].informativeText == "Connection refused")
            world.servers.answer = .failure(.cancelled)
            controller.connect(to: URL(string: "smb://other.local")!)
            #expect(await HiddenWindows.waitUntil { world.servers.mounted.count == 3 })
            await HiddenWindows.settle(0.2)
            #expect(world.windows.asked.count == 3)
            controller.window?.close()
        }

        /// Finder's Connect to Server window beyond the address: "+" adds the address typed to the favourite
        /// servers (which come first in the field's list), the clock's menu lists both lists and can take a
        /// favourite away or clear the recent servers, and Browse shows the Network page.
        @Test func connectToServerKeepsFavouriteServersAndBrowsesTheNetwork() async throws {
            let world = TestWorld()
            world.store.set(["smb://old.local/Films", "smb://nas.local/Share"], forKey: ConnectToServerForm.recentsKey)
            let form = ConnectToServerForm(store: world.store)
            #expect(form.field.objectValues as? [String] == ["smb://old.local/Films", "smb://nas.local/Share"])
            // Something that is no address is not added; a bare name is the server it stands for.
            form.field.stringValue = "   "
            form.addFavorite(nil)
            #expect(form.favorites.isEmpty)
            form.field.stringValue = "nas.local/Share"
            form.addFavorite(nil)
            form.addFavorite(nil)
            #expect(form.favorites == ["smb://nas.local/Share"])
            // Favourites first in the field's list, each server once.
            #expect(form.field.objectValues as? [String] == ["smb://nas.local/Share", "smb://old.local/Films"])
            let menu = try #require(form.listButton.menu)
            form.menuNeedsUpdate(menu)
            #expect(menu.items.dropFirst().map(\.title) == ["Favorite Servers", "smb://nas.local/Share", "Recent Servers", "smb://old.local/Films",
                                                            "smb://nas.local/Share", "", "Remove from Favorite Servers", "Clear Recent Servers…"])
            #expect(menu.item(withTitle: "Remove from Favorite Servers")?.isEnabled == true)
            // Choosing a server puts it in the field.
            form.choose(try #require(menu.item(withTitle: "smb://old.local/Films")))
            #expect(form.field.stringValue == "smb://old.local/Films")
            form.menuNeedsUpdate(menu)
            #expect(menu.item(withTitle: "Remove from Favorite Servers")?.isEnabled == false)
            form.clearRecents(nil)
            #expect(form.recents.isEmpty)
            #expect(form.field.objectValues as? [String] == ["smb://nas.local/Share"])
            form.field.stringValue = "smb://nas.local/Share"
            form.removeFavorite(nil)
            #expect(form.favorites.isEmpty)
            #expect(world.store.object(forKey: ConnectToServerForm.favoritesKey) == nil)

            // Browse: the Network page.
            let (controller, _) = makeWindow(world)
            world.windows.answers = [.alertThirdButtonReturn]
            controller.connectToServer(nil)
            #expect(await HiddenWindows.waitUntil { controller.location == .network })
            #expect(world.servers.mounted.isEmpty)
            controller.window?.close()
        }

        @Test func picturesOfferFindersQuickActions() throws {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            var picture = FileItem.fixture("/fixtures/a/photo.png")
            picture.contentType = .png
            var other = FileItem.fixture("/fixtures/a/photo2.jpg")
            other.contentType = .jpeg
            var pdf = FileItem.fixture("/fixtures/a/report.pdf")
            pdf.contentType = .pdf
            func quickActions(_ items: [FileItem]) -> [String]? {
                files.userSelects(items)
                return ContextMenus.menu(for: items, in: controller).item(withTitle: "Quick Actions")?.submenu?.items
                    .filter { !$0.isAlternate }.map { $0.isSeparatorItem ? "-" : $0.title }
            }
            // With Option held, Rotate Left is Rotate Right.
            files.userSelects([picture])
            let turns = ContextMenus.menu(for: [picture], in: controller).item(withTitle: "Quick Actions")?.submenu?.items ?? []
            let right = try #require(turns.first { $0.isAlternate })
            #expect(right.title == "Rotate Right" && right.keyEquivalentModifierMask == [.option])
            #expect(turns.firstIndex(of: right) == 1)
            #expect(right.action == #selector(BrowserWindowController.quickRotateRight(_:)))
            #expect(quickActions([picture]) == ["Rotate Left", "Markup", "Create PDF", "Convert Image", "Remove Background", "-", "Customize…"])
            #expect(quickActions([pdf]) == ["Markup", "Add Password", "-", "Customize…"])
            // A movie can be turned and trimmed, a sound trimmed; kinds that cannot be written again
            // without encoding them anew have no actions. Several: Trim works on one at a time.
            var movie = FileItem.fixture("/fixtures/a/clip.mov")
            movie.contentType = .quickTimeMovie
            var second = FileItem.fixture("/fixtures/a/other.mp4")
            second.contentType = .mpeg4Movie
            var song = FileItem.fixture("/fixtures/a/song.m4a")
            song.contentType = .mpeg4Audio
            var mp3 = FileItem.fixture("/fixtures/a/song.mp3")
            mp3.contentType = .mp3
            #expect(quickActions([movie]) == ["Rotate Left", "Trim", "-", "Customize…"])
            #expect(quickActions([movie, second]) == ["Rotate Left", "-", "Customize…"])
            #expect(quickActions([song]) == ["Trim", "-", "Customize…"])
            #expect(quickActions([mp3]) == nil)
            #expect(quickActions([pdf, pdf]) == ["Add Password", "-", "Customize…"])
            // Several pictures: Markup works on one at a time.
            #expect(quickActions([picture, other]) == ["Rotate Left", "Create PDF", "Convert Image", "Remove Background", "-", "Customize…"])
            // Nothing in common, or a folder: no Quick Actions.
            #expect(quickActions([picture, pdf]) == nil)
            #expect(quickActions([FileItem.fixture("/fixtures/a/sub", isDirectory: true)]) == nil)
            // Customize… opens System Settings' page for them; Markup goes to the system's editor.
            files.userSelects([pdf])
            controller.customizeQuickActions(nil)
            #expect(world.workspace.quickActionSettingsOpened == 1)
            controller.quickMarkup(nil)
            #expect(world.workspace.markedUp == [pdf.url])
            controller.window?.close()
        }

        @Test func servicesAreGivenTheSelectedFiles() {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            #expect(controller.validRequestor(forSendType: .fileURL, returnType: nil) as AnyObject? !== controller)
            let file = FileItem.fixture("/fixtures/a/report.pdf")
            files.userSelects([file])
            #expect(controller.validRequestor(forSendType: .fileURL, returnType: nil) as AnyObject? === controller)
            // Services that send something back (text replaced in place) are not offered for files.
            #expect(controller.validRequestor(forSendType: .fileURL, returnType: .string) as AnyObject? !== controller)
            // A pasteboard of the test's own, never the general one.
            let board = NSPasteboard(name: NSPasteboard.Name("explorer-tests-\(UUID().uuidString)"))
            defer { board.releaseGlobally() }
            #expect(controller.writeSelection(to: board, types: [.fileURL]))
            #expect((board.readObjects(forClasses: [NSURL.self]) as? [URL]) == [file.url])
            controller.window?.close()
        }

        @Test func theBatchRenameWindowShowsFindersControlsAndAnExample() {
            let form = BatchRenameForm(first: FileItem.fixture("/fixtures/a/IMG_1.jpg"))
            #expect(form.kindPopup.itemTitles == ["Replace Text", "Add Text", "Format"])
            #expect(form.formatPopup.itemTitles == ["Name and Index", "Name and Counter", "Name and Date"])
            #expect(form.addPlacePopup.itemTitles == ["after name", "before name"])
            form.findField.stringValue = "IMG_"
            form.replaceField.stringValue = "Holiday "
            form.update()
            #expect(form.rule == .replace(find: "IMG_", with: "Holiday "))
            #expect(form.exampleLabel.stringValue == "Example: Holiday 1.jpg")
            form.kind = 1
            form.addField.stringValue = " copy"
            form.update()
            #expect(form.exampleLabel.stringValue == "Example: IMG_1 copy.jpg")
            form.kind = 2
            #expect(form.rule == .format(.nameAndIndex, text: "Untitled", place: .afterName, startAt: 1))
            #expect(form.exampleLabel.stringValue == "Example: Untitled1.jpg")
            form.formatPopup.selectItem(at: 1)
            form.startField.stringValue = "7"
            form.update()
            #expect(form.exampleLabel.stringValue == "Example: Untitled00007.jpg")
        }

        @Test func deleteImmediatelyAsksFindersQuestionFirst() async throws {
            let world = TestWorld()
            let (controller, files) = makeWindow(world)
            let file = FileItem.fixture("/fixtures/a/report.pdf")
            files.userSelects([file])
            // Cancel: nothing is deleted (the fixture paths do not exist, and nothing is touched).
            world.windows.answers = [.alertSecondButtonReturn]
            controller.deleteImmediately(nil)
            #expect(await HiddenWindows.waitUntil { world.windows.asked.count == 1 })
            let question = world.windows.asked[0]
            #expect(question.messageText == "Are you sure you want to delete “report.pdf”?")
            #expect(question.informativeText == "This item will be deleted immediately. You can’t undo this action.")
            #expect(question.buttons.map(\.title) == ["Delete", "Cancel"])
            files.userSelects([file, FileItem.fixture("/fixtures/a/notes.txt")])
            controller.deleteImmediately(nil)
            #expect(await HiddenWindows.waitUntil { world.windows.asked.count == 2 })
            #expect(world.windows.asked[1].messageText == "Are you sure you want to delete the 2 selected items?")
            #expect(world.windows.asked[1].informativeText == "2 items will be deleted immediately. You can’t undo this action.")
            controller.window?.close()
        }
    }
}
