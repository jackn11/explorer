import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// Explorer's own folder dialog (File Elsewhere…, Change Folder…, a search's Other…, the folders Semantic
/// Search reads): a window of Explorer's own parts, in the folder dialog form of a browser window. Its window
/// is shown outside every display, never as a sheet; the files are made in a scratch folder, which stands for
/// the home folder.
extension UITests {
    @Suite struct FolderDialogTests {
        /// A scratch home, a world of real parts on it (the column view, the sidebar on made-up rows, the disk's
        /// own listings) and the standard folders for it.
        private struct Rig {
            let scratch: BrowserScratch
            let world: TestWorld
            let places: SystemPlaces
        }

        private func makeRig() throws -> Rig {
            let scratch = try BrowserScratch()
            let world = TestWorld()
            // Column view starts at the scratch folder, as it starts at the home folder.
            world.places.roots = [scratch.url]
            let sidebar = FixtureSidebarContent(ReadmePictures.sidebar(), allTags: ReadmePictures.tags)
            let volumes = VolumeMonitor()
            volumes.start()
            world.services.sources = LiveSources(volumes: volumes, tagColors: world.tagColors)
            world.services.components = LiveComponents(sidebarContent: sidebar, volumes: volumes, home: scratch.url)
            var places = SystemPlaces(home: scratch.url)
            places.computerName = { "Test Mac" }
            return Rig(scratch: scratch, world: world, places: places)
        }

        /// The dialog on `folder`, its window outside every display, every column read.
        private func open(_ rig: Rig, on folder: URL, message: String = "Choose where these go") async throws -> FolderDialog {
            let dialog = FolderDialog(message: message, startingIn: folder, services: rig.world.services, places: rig.places)
            let window = try #require(dialog.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: FolderDialog.defaultSize)
            // Clicks are taken as in the window being worked in (a test window is never the key one).
            window.drawAsFocusedWindow()
            #expect(await read(dialog))
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            return dialog
        }

        /// Waits until every column of the dialog has been read.
        private func read(_ dialog: FolderDialog) async -> Bool {
            await HiddenWindows.waitUntil(10) {
                guard let strip = dialog.browser.content as? ColumnStripViewController, !strip.panes.isEmpty else { return false }
                return strip.panes.allSatisfy { pane in
                    if case .loaded = pane.list.state { return true }
                    return false
                }
            }
        }

        private func columns(_ dialog: FolderDialog) throws -> ColumnStripViewController {
            try #require(dialog.browser.content as? ColumnStripViewController)
        }

        /// A path as the dialog's answers are compared: standardized (the scratch folder is reached through
        /// "/private" or not, depending on who made the URL).
        private func path(_ url: URL) -> String { url.standardizedFileURL.path }

        /// The names in a column, in order.
        private func names(_ pane: ColumnPane) -> [String] {
            (0..<pane.table.numberOfRows).compactMap { pane.item(atRow: $0)?.name }
        }

        /// The row of the item with this name in a column.
        private func row(_ pane: ColumnPane, _ name: String) throws -> Int {
            try #require((0..<pane.table.numberOfRows).first { pane.item(atRow: $0)?.name == name }, "no \(name) in \(names(pane))")
        }

        private func click(_ pane: ColumnPane, _ name: String, modifiers: NSEvent.ModifierFlags = [], count: Int = 1) throws {
            HiddenWindows.click(pane.table, at: pane.table.center(ofRow: try row(pane, name)), clickCount: count, modifiers: modifiers)
        }

        private func key(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], in dialog: FolderDialog) throws {
            HiddenWindows.key(characters, keyCode: code, modifiers: modifiers, in: try #require(dialog.window))
        }

        /// What the dialog answers when `act` is done in it, as paths; nil when it has not answered.
        private func answer(of dialog: FolderDialog, _ act: () throws -> Void) async throws -> [String]? {
            var answered: [URL]?
            dialog.onAnswer = { answered = $0 }
            try act()
            await dialog.choosing?.value
            _ = await HiddenWindows.waitUntil(1) { answered != nil }
            return answered?.map(path)
        }

        /// A menu's titles, a separator as "-".
        private func titles(_ menu: NSMenu?) -> [String] {
            (menu?.items ?? []).map { $0.isSeparatorItem ? "-" : $0.title }
        }

        // MARK: Opening

        /// It opens on the folder it is given, as a window's column view shows it: a column for each folder from
        /// the home folder down, the way there selected, the folder's contents in the last column, files dimmed.
        /// Above them what is asked; below them New Folder, Cancel and Choose, the default button.
        @Test func itOpensOnTheFolderItIsGivenInColumnView() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let bills = try rig.scratch.makeFolder("Papers/Bills")
            rig.scratch.makeFile("Papers/Bills/water.pdf")
            try rig.scratch.makeFolder("Papers/Bills/Old")
            let dialog = try await open(rig, on: bills)
            #expect(dialog.browser.location == .folder(bills))
            #expect(dialog.browser.state.viewStyle == .column)
            let panes = try columns(dialog).panes
            #expect(panes.map { $0.folderURL.map(path) } == [path(rig.scratch.url), path(bills.deletingLastPathComponent()), path(bills)])
            #expect(panes.map { $0.selectedItems.map(\.name) } == [["Papers"], ["Bills"], []])
            let last = try #require(panes.last)
            #expect(names(last) == ["Old", "water.pdf"])
            // A file is dimmed; a folder is not.
            func dimmed(_ name: String) throws -> Bool? {
                (last.tableView(last.table, viewFor: nil, row: try row(last, name)) as? FileNameCellView)?.isDimmed
            }
            #expect(try dimmed("water.pdf") == true)
            #expect(try dimmed("Old") == false)
            #expect(dialog.messageField.stringValue == "Choose where these go")
            #expect(dialog.chosenFolders.map(path) == [path(bills)])
            #expect(dialog.chooseButton.isEnabled)
            #expect(dialog.chooseButton.keyEquivalent == "\r", "\(dialog.chooseButton.keyEquivalent.unicodeScalars.map(\.value))")
            #expect(dialog.cancelButton.isEnabled && dialog.newFolderButton.isEnabled)
            // The sidebar has the window's rows but AirDrop, which is nowhere to choose.
            #expect(dialog.browser.sidebar.leavesOutAirDrop)
            // The file view has the keyboard.
            #expect(dialog.window?.firstResponder === last.table || panes.contains { dialog.window?.firstResponder === $0.table })
            try HiddenWindows.checkNothingVisible()
        }

        /// Given no folder it opens on the one such a dialog showed last; when that folder has gone, on the
        /// nearest folder above it that is still there; with none kept, on the home folder.
        @Test func givenNoFolderItOpensWhereTheLastOneWas() async throws {
            let rig = try makeRig()
            let store = rig.world.store
            #expect(await FolderDialog.start(for: nil, store: store, places: rig.places) == rig.scratch.url)
            let trips = try rig.scratch.makeFolder("Pictures/Trips")
            store.set(trips.path, forKey: FolderDialog.lastFolderKey)
            #expect(path(await FolderDialog.start(for: nil, store: store, places: rig.places)) == path(trips))
            // A folder asked for comes first.
            let papers = try rig.scratch.makeFolder("Papers")
            #expect(await FolderDialog.start(for: papers, store: store, places: rig.places) == papers)
            // Gone: the nearest folder above it.
            try FileManager.default.removeItem(at: trips)
            #expect(path(await FolderDialog.start(for: nil, store: store, places: rig.places)) == path(trips.deletingLastPathComponent()))
            // Something kept that is no path: the home folder.
            store.set("Pictures", forKey: FolderDialog.lastFolderKey)
            #expect(await FolderDialog.start(for: nil, store: store, places: rig.places) == rig.scratch.url)
        }

        // MARK: Answers

        /// Choose answers the folders selected; with none selected, the folder shown. A file selected (a path
        /// typed to it selects it) is no answer: Choose answers the folder it is in. The folder shown is kept for
        /// the next dialog.
        @Test func chooseAnswersTheSelectedFoldersOrTheFolderShown() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            let bills = try rig.scratch.makeFolder("Papers/Bills")
            let taxes = try rig.scratch.makeFolder("Papers/Taxes")
            let note = rig.scratch.makeFile("Papers/note.txt")

            // Nothing selected in the folder shown: that folder.
            let first = try await open(rig, on: papers)
            #expect(try await answer(of: first) { first.chooseButton.performClick(nil) } == [path(papers)])
            #expect(first.isFinished && !first.chooseButton.isEnabled)
            #expect(rig.world.store.string(forKey: FolderDialog.lastFolderKey).map { path(URL(fileURLWithPath: $0)) } == path(papers))
            first.close()

            // One folder, clicked: that folder.
            let second = try await open(rig, on: papers)
            let pane = try #require(columns(second).panes.last)
            try click(pane, "Bills")
            #expect(pane.selectedItems.map(\.name) == ["Bills"])
            #expect(second.chosenFolders.map(path) == [path(bills)])
            // Two, the second Command-clicked: both.
            try click(pane, "Taxes", modifiers: [.command])
            #expect(pane.selectedItems.map(\.name) == ["Bills", "Taxes"])
            #expect(try await answer(of: second) { second.chooseButton.performClick(nil) } == [path(bills), path(taxes)])
            second.close()

            // A file: a click on it selects nothing; selected for the user (a path typed to it), Choose answers
            // its folder.
            let third = try await open(rig, on: papers)
            let files = try #require(columns(third).panes.last)
            try click(files, "note.txt")
            #expect(files.selectedItems.isEmpty)
            third.browser.open(.folder(papers), selecting: [note])
            #expect(files.selectedItems.map(\.name) == ["note.txt"])
            #expect(try await answer(of: third) { third.chooseButton.performClick(nil) } == [path(papers)])
            third.close()
            try HiddenWindows.checkNothingVisible()
        }

        /// Cancel answers no folder: the button, Escape and Command-Period. Return and Enter choose, as the
        /// default button does.
        @Test func cancelEscapeAndReturn() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            let cancels: [(String, (FolderDialog) throws -> Void)] = [
                ("Cancel", { $0.cancelButton.performClick(nil) }),
                ("Escape", { try self.key("\u{1b}", 53, in: $0) }),
                ("Command-Period", { try self.key(".", 47, [.command], in: $0) }),
            ]
            for (name, act) in cancels {
                let dialog = try await open(rig, on: papers)
                #expect(try await answer(of: dialog) { try act(dialog) } == [], "\(name)")
                #expect(dialog.isFinished, "\(name)")
                dialog.close()
            }
            let chooses: [(String, (FolderDialog) throws -> Void)] = [
                ("Return", { try self.key("\r", 36, in: $0) }),
                ("Enter", { try self.key("\u{3}", 76, in: $0) }),
            ]
            for (name, act) in chooses {
                let dialog = try await open(rig, on: papers)
                #expect(try await answer(of: dialog) { try act(dialog) } == [path(papers)], "\(name)")
                dialog.close()
            }
            try HiddenWindows.checkNothingVisible()
        }

        // MARK: Only folders

        /// A double-click on a file opens nothing: no app is asked to open it, nothing is selected, the dialog
        /// stays where it is and has not answered. A double-click on a folder goes into it, in the dialog.
        @Test func aDoubleClickOnAFileOpensNothing() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            let bills = try rig.scratch.makeFolder("Papers/Bills")
            rig.scratch.makeFile("Papers/note.txt")
            let dialog = try await open(rig, on: papers)
            let pane = try #require(columns(dialog).panes.last)
            try click(pane, "note.txt", count: 2)
            await HiddenWindows.settle(0.3)
            #expect(rig.world.workspace.opened.isEmpty)
            #expect(rig.world.windows.shown.isEmpty)
            #expect(pane.selectedItems.isEmpty)
            #expect(dialog.browser.location == .folder(papers))
            #expect(!dialog.isFinished)
            // A folder: into it, and still no answer.
            try click(pane, "Bills", count: 2)
            #expect(await HiddenWindows.waitUntil(5) { dialog.browser.location == .folder(bills) })
            #expect(rig.world.workspace.opened.isEmpty)
            #expect(rig.world.windows.shown.isEmpty)
            #expect(!dialog.isFinished)
            #expect(dialog.chosenFolders.map(path) == [path(bills)])
            try HiddenWindows.checkNothingVisible()
        }

        /// The keyboard selects no file either: Down and Up go from folder to folder past the files between
        /// them, so do Tab and Shift-Tab (the next and the previous by name), and Select All selects every
        /// folder of the column and none of its files.
        @Test func arrowKeysTabAndSelectAllSkipFiles() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            // Folders and files in one order by name (not folders first).
            rig.world.settings.update { $0.keepsFoldersOnTop = false }
            let papers = try rig.scratch.makeFolder("Papers")
            let alpha = try rig.scratch.makeFolder("Papers/Alpha")
            rig.scratch.makeFile("Papers/Beta.txt")
            rig.scratch.makeFile("Papers/Delta.txt")
            let gamma = try rig.scratch.makeFolder("Papers/Gamma")
            rig.scratch.makeFile("Papers/Omega.txt")
            let dialog = try await open(rig, on: papers)
            let pane = try #require(columns(dialog).panes.last)
            #expect(names(pane) == ["Alpha", "Beta.txt", "Delta.txt", "Gamma", "Omega.txt"])
            try click(pane, "Alpha")
            // (A real click gives the column the keyboard as well; a test's click reaches the table alone.)
            dialog.window?.makeFirstResponder(pane.table)
            #expect(pane.selectedItems.map(\.name) == ["Alpha"])
            func press(_ key: Int, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [.function, .numericPad]) throws {
                try self.key(String(try #require(UnicodeScalar(key))), code, modifiers, in: dialog)
            }
            // Down: past the two files to Gamma; again: there is no folder below it, so it stays.
            try press(NSDownArrowFunctionKey, 125)
            #expect(pane.selectedItems.map(\.name) == ["Gamma"])
            try press(NSDownArrowFunctionKey, 125)
            #expect(pane.selectedItems.map(\.name) == ["Gamma"])
            // Up: past the files back to Alpha.
            try press(NSUpArrowFunctionKey, 126)
            #expect(pane.selectedItems.map(\.name) == ["Alpha"])
            // Tab: past the files to Gamma, then round past the last file to Alpha; Shift-Tab: back to Gamma.
            try press(0x09, 48, [])
            #expect(pane.selectedItems.map(\.name) == ["Gamma"])
            try press(0x09, 48, [])
            #expect(pane.selectedItems.map(\.name) == ["Alpha"])
            try press(0x19, 48, [.shift])
            #expect(pane.selectedItems.map(\.name) == ["Gamma"])
            // Select All, as the Edit menu sends it to the file view.
            let responder = try #require(dialog.window?.firstResponder)
            #expect(responder === pane.table)
            #expect(responder.tryToPerform(#selector(NSResponder.selectAll(_:)), with: nil))
            #expect(pane.selectedItems.map(\.name) == ["Alpha", "Gamma"])
            #expect(dialog.chosenFolders.map(path) == [path(alpha), path(gamma)])
            try HiddenWindows.checkNothingVisible()
        }

        // MARK: New Folder

        /// New Folder makes a folder in the folder shown and names it in place, as in a window: the button, and
        /// Shift-Command-N. Choose then answers the new folder, under the name typed.
        @Test func newFolderMakesAFolderInTheFolderShown() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            let dialog = try await open(rig, on: papers)
            dialog.newFolderButton.performClick(nil)
            await dialog.browser.fileChange?.value
            let made = papers.appendingPathComponent("untitled folder", isDirectory: true)
            #expect(await HiddenWindows.waitUntil(5) { FileManager.default.fileExists(atPath: made.path) })
            // Named in place: the name is being typed; Return keeps it and does not answer the dialog.
            #expect(await HiddenWindows.waitUntil(5) { dialog.window?.firstResponder is NSText })
            let editor = try #require(dialog.window?.firstResponder as? NSTextView)
            editor.string = "Receipts"
            try key("\r", 36, in: dialog)
            await dialog.browser.fileChange?.value
            let receipts = papers.appendingPathComponent("Receipts", isDirectory: true)
            #expect(await HiddenWindows.waitUntil(5) { FileManager.default.fileExists(atPath: receipts.path) })
            #expect(!dialog.isFinished)
            #expect(await HiddenWindows.waitUntil(5) { dialog.chosenFolders.map(path) == [path(receipts)] })
            #expect(try await answer(of: dialog) { try key("\r", 36, in: dialog) } == [path(receipts)])
            dialog.close()

            // Shift-Command-N.
            let again = try await open(rig, on: papers)
            try key("N", 45, [.command, .shift], in: again)
            await again.browser.fileChange?.value
            #expect(await HiddenWindows.waitUntil(5) {
                FileManager.default.fileExists(atPath: papers.appendingPathComponent("untitled folder", isDirectory: true).path)
            })
            #expect(await HiddenWindows.waitUntil(5) { again.window?.firstResponder is NSText })
            again.cancel()
            again.close()
            try HiddenWindows.checkNothingVisible()
        }

        /// New Folder from the right-click menu of a column's empty space makes the folder in that column's
        /// folder, which need not be the folder shown.
        @Test func newFolderFromAColumnsMenuMakesItInThatColumn() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let bills = try rig.scratch.makeFolder("Papers/Bills")
            let papers = bills.deletingLastPathComponent()
            let dialog = try await open(rig, on: bills)
            let panes = try columns(dialog).panes
            #expect(panes.count == 3)
            // The empty space of the middle column (Papers), below its rows.
            let middle = panes[1]
            let below = NSPoint(x: middle.table.bounds.midX, y: middle.table.bounds.maxY - 4)
            let menu = try #require(ViewEvents.rightClickMenu(in: middle.table, at: below))
            let item = try #require(menu.item(withTitle: "New Folder"))
            #expect(dialog.browser.validateUserInterfaceItem(item))
            #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
            await dialog.browser.fileChange?.value
            #expect(await HiddenWindows.waitUntil(5) {
                FileManager.default.fileExists(atPath: papers.appendingPathComponent("untitled folder", isDirectory: true).path)
            })
            #expect(!FileManager.default.fileExists(atPath: bills.appendingPathComponent("untitled folder", isDirectory: true).path))
            dialog.cancel()
            dialog.close()
            try HiddenWindows.checkNothingVisible()
        }

        // MARK: Menus

        /// A right-click in the dialog shows a window's menu, for the same place and items: on empty space the
        /// same items; on a folder the same, but Open in New Tab and Open in New Window, which would leave the
        /// dialog, are one Open, which goes into the folder in the dialog.
        @Test func theRightClickMenusAreAWindows() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            try rig.scratch.makeFolder("Papers/Bills")
            rig.scratch.makeFile("Papers/note.txt")
            let dialog = try await open(rig, on: papers)
            let window = BrowserWindowController(services: rig.world.services, state: BrowserState(location: .folder(papers), viewStyle: .column),
                                                 places: rig.places)
            window.contextMenuProvider = { [weak window] items, folder in
                window.map { ContextMenus.menu(for: items, in: $0, backgroundOf: folder) }
            }
            defer { window.close() }
            try HiddenWindows.show(try #require(window.window as? ExplorerWindow), .offDisplay, size: FolderDialog.defaultSize)
            window.window?.contentView?.layoutSubtreeIfNeeded()
            let windowPane = try #require((window.content as? ColumnStripViewController)?.panes.last)
            #expect(await HiddenWindows.waitUntil(10) { self.names(windowPane) == ["Bills", "note.txt"] })
            let pane = try #require(columns(dialog).panes.last)

            // Empty space.
            func background(_ pane: ColumnPane) -> NSMenu? {
                ViewEvents.rightClickMenu(in: pane.table, at: NSPoint(x: pane.table.bounds.midX, y: pane.table.bounds.maxY - 4))
            }
            let windowBackground = titles(background(windowPane))
            #expect(windowBackground.first == "New Folder")
            #expect(titles(background(pane)) == windowBackground)

            // A folder.
            func onRow(_ pane: ColumnPane, _ name: String) throws -> NSMenu? {
                ViewEvents.rightClickMenu(in: pane.table, at: pane.table.center(ofRow: try row(pane, name)))
            }
            let windowFolder = titles(try onRow(windowPane, "Bills"))
            #expect(Array(windowFolder.prefix(2)) == ["Open in New Tab", "Open in New Window"])
            #expect(titles(try onRow(pane, "Bills")) == ["Open"] + windowFolder.dropFirst(2))
            try HiddenWindows.checkNothingVisible()
        }

        // MARK: Settings

        /// What is changed in the dialog stays in it: its view, its widths and the rest are not what windows start
        /// with. The one thing the app keeps is the folder shown last.
        @Test func theDialogKeepsItsChangesToItself() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            let before = rig.world.store.values.keys.sorted()
            let dialog = try await open(rig, on: papers)
            dialog.browser.state.setViewStyle(.list)
            dialog.cancel()
            dialog.close()
            #expect(rig.world.store.values.keys.sorted() == (before + [FolderDialog.lastFolderKey]).sorted())
            #expect(rig.world.settings.current.columnShowsPreview == BrowserSettings().columnShowsPreview)
            try HiddenWindows.checkNothingVisible()
        }

        /// The dialog is no window of the app's, though a window asked for it: the session file does not record
        /// it, it never joins a window's tabs, the Window menu does not list it, and the folders gone to in it
        /// are not Recent Folders.
        @Test func theDialogIsNoWindowOfTheApps() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            let bills = try rig.scratch.makeFolder("Papers/Bills")
            let taxes = try rig.scratch.makeFolder("Taxes")

            // Its window is left out of the Window menu and of tabs, where a window's is not. (Read before
            // anything is shown: the test harness leaves every window it shows out of the Window menu.)
            let unshown = FolderDialog(message: "Choose where these go", startingIn: papers, services: rig.world.services, places: rig.places)
            let ordinary = BrowserWindowController(services: rig.world.services, state: BrowserState(location: .folder(papers), viewStyle: .column),
                                                   places: rig.places)
            #expect(unshown.window?.isExcludedFromWindowsMenu == true)
            #expect(ordinary.window?.isExcludedFromWindowsMenu == false)
            #expect(unshown.window?.tabbingMode == .disallowed)
            #expect(ordinary.window?.tabbingMode != .disallowed)
            unshown.close()
            ordinary.close()

            // The app's windows as the app keeps them: a window manager with a session file and Recent Folders.
            let recent = RecentFolders(store: rig.world.store, persists: false)
            let manager = WindowManager(services: rig.world.services, places: rig.places)
            manager.onExplicitNavigation = { recent.note($0) }
            manager.recentFolders = { recent.folders }
            // (Each change the windows tell the session file of is counted, and never written.)
            final class Count { var value = 0 }
            let changes = Count()
            let session = SessionStore(file: rig.scratch.url.appendingPathComponent("Session.json")) { _, _ in
                changes.value += 1
                return {}
            }
            manager.session = session
            rig.world.windows.parksWindows = true
            rig.world.windows.folderDialogPlaces = rig.places
            let controller = manager.newWindow(at: .folder(papers))
            let window = try #require(controller.window)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(await HiddenWindows.waitUntil(10) { controller.content.summary.state == .loaded })
            await HiddenWindows.settle(0.3)
            let snapshot = manager.snapshot()
            let changesBefore = changes.value
            #expect(snapshot.windows.map(\.tabs.count) == [1])
            #expect(recent.folders.map(path) == [path(papers)])

            // The dialog, asked for by the window as the app asks for it.
            let windows = rig.world.windows
            let asking = Task { [controller] in
                await windows.chooseFolders(message: "Choose the places to search.", startingIn: papers, in: controller.window,
                                            services: controller.services)
            }
            #expect(await HiddenWindows.waitUntil(5) { rig.world.windows.folderDialogs.count == 1 })
            let dialog = try #require(rig.world.windows.folderDialogs.first)
            let dialogWindow = try #require(dialog.window)
            #expect(await read(dialog))
            dialogWindow.contentView?.layoutSubtreeIfNeeded()
            // Gone to in it: Bills, with a double-click; then another folder, as a path typed in it is gone to.
            try click(try #require(columns(dialog).panes.last), "Bills", count: 2)
            #expect(await HiddenWindows.waitUntil(5) { dialog.browser.location == .folder(bills) })
            dialog.browser.open(.folder(taxes))
            #expect(dialog.browser.location == .folder(taxes))
            #expect(await read(dialog))

            // Not a tab of the window, and no command would make it one.
            #expect(dialogWindow.tabbedWindows == nil)
            #expect(window.tabbedWindows?.contains(dialogWindow) != true)
            for action in [#selector(NSWindow.mergeAllWindows(_:)), #selector(NSWindow.moveTabToNewWindow(_:)),
                           #selector(NSWindow.toggleTabBar(_:)), #selector(NSWindow.toggleTabOverview(_:))] {
                #expect(!dialogWindow.validateMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: "")), "\(action)")
            }
            let newTab = NSMenuItem(title: "", action: #selector(BrowserWindowController.newTab(_:)), keyEquivalent: "")
            #expect(!dialog.browser.validateUserInterfaceItem(newTab))

            dialog.cancel()
            #expect(await asking.value == [])
            // The windows and the session are as they were: one window, and no word of the dialog to the session.
            #expect(manager.controllers.count == 1 && manager.controllers.first === controller)
            #expect(manager.snapshot() == snapshot)
            #expect(changes.value == changesBefore)
            session.saveNow()
            let saved = try #require(await SessionStore.load(from: session.file))
            #expect(saved == snapshot)
            // Recent Folders has only the folder the window opened on.
            #expect(recent.folders.map(path) == [path(papers)])
            #expect(rig.world.windows.problems.isEmpty)
            controller.close()
            try HiddenWindows.checkNothingVisible()
        }
    }
}
