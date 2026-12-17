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

        /// - Parameter rows: the sidebar's rows, made for the scratch folder; without it the sidebar of the
        ///   README's pictures.
        private func makeRig(sidebar rows: ((BrowserScratch) -> SidebarSnapshot)? = nil) throws -> Rig {
            let scratch = try BrowserScratch()
            let world = TestWorld()
            // Column view starts at the scratch folder, as it starts at the home folder.
            world.places.roots = [scratch.url]
            let sidebar = FixtureSidebarContent(rows?(scratch) ?? ReadmePictures.sidebar(), allTags: ReadmePictures.tags)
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

        /// Cancel answers no folder: the button, Escape, Command-Period and Command-W. Return and Enter choose,
        /// as the default button does.
        @Test func cancelEscapeAndReturn() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            let cancels: [(String, (FolderDialog) throws -> Void)] = [
                ("Cancel", { $0.cancelButton.performClick(nil) }),
                ("Escape", { try self.key("\u{1b}", 53, in: $0) }),
                ("Command-Period", { try self.key(".", 47, [.command], in: $0) }),
                ("Command-W", { try self.key("w", 13, [.command], in: $0) }),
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

        // MARK: Renames, and a path being typed

        /// A key press that is also the app's current event while the window gets it, as a key really pressed
        /// is. (AppKit reads the key from there when it offers the Return that ended the typing of a name to
        /// the window's default button.) Afterwards the current event is one that is no key, as it is once a
        /// key has been let go.
        private func pressedKey(_ characters: String, _ code: UInt16, in dialog: FolderDialog) throws {
            let app = NSApplication.shared
            let window = try #require(dialog.window)
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                      context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                                      isARepeat: false, keyCode: code))
            app.postEvent(event, atStart: true)
            _ = app.nextEvent(matching: .keyDown, until: nil, inMode: .default, dequeue: true)
            #expect(app.currentEvent?.type == .keyDown && app.currentEvent?.keyCode == code)
            window.sendEvent(event)
            let after = try #require(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                                                        subtype: 0, data1: 0, data2: 0))
            app.postEvent(after, atStart: true)
            _ = app.nextEvent(matching: .applicationDefined, until: nil, inMode: .default, dequeue: true)
            #expect(app.currentEvent?.type == .applicationDefined)
        }

        /// Types a name over the one being edited and keeps it with Return, then waits for the rename.
        /// `pressed`: the Return is the app's current event too, as a key really pressed is.
        private func name(_ name: String, in dialog: FolderDialog, pressed: Bool = false) async throws {
            #expect(await HiddenWindows.waitUntil(5) { dialog.window?.firstResponder is NSText })
            try #require(dialog.window?.firstResponder as? NSTextView).string = name
            if pressed { try pressedKey("\r", 36, in: dialog) } else { try key("\r", 36, in: dialog) }
            await dialog.browser.fileChange?.value
        }

        /// Return in a name keeps the name and nothing else: the dialog has not answered and stays up, for a
        /// new folder's name and for a folder renamed. Return pressed again, with no name being typed, chooses.
        @Test func returnInANameDoesNotChoose() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            let receipts = papers.appendingPathComponent("Receipts", isDirectory: true)
            let invoices = papers.appendingPathComponent("Invoices", isDirectory: true)
            let dialog = try await open(rig, on: papers)
            let pane = try #require(columns(dialog).panes.last)
            var answered: [URL]?
            dialog.onAnswer = { answered = $0 }
            /// Lets a Choose that the Return set off run to its end.
            func settle() async {
                await dialog.browser.fileChange?.value
                await dialog.choosing?.value
                await HiddenWindows.settle(0.3)
                await dialog.choosing?.value
            }

            // A new folder, named.
            dialog.newFolderButton.performClick(nil)
            await dialog.browser.fileChange?.value
            try await name("Receipts", in: dialog, pressed: true)
            #expect(await HiddenWindows.waitUntil(5) { FileManager.default.fileExists(atPath: receipts.path) })
            await settle()
            #expect(!dialog.isFinished)
            #expect(answered == nil)
            #expect(await HiddenWindows.waitUntil(5) { pane.selectedItems.map(\.name) == ["Receipts"] })

            // That folder, renamed.
            dialog.window?.makeFirstResponder(pane.table)
            dialog.browser.renameSelection(nil)
            try await name("Invoices", in: dialog, pressed: true)
            #expect(await HiddenWindows.waitUntil(5) { FileManager.default.fileExists(atPath: invoices.path) })
            await settle()
            #expect(!dialog.isFinished)
            #expect(answered == nil)
            #expect(await HiddenWindows.waitUntil(5) { pane.selectedItems.map(\.name) == ["Invoices"] })

            // No name being typed: Return chooses.
            #expect(!(dialog.window?.firstResponder is NSText))
            try pressedKey("\r", 36, in: dialog)
            await settle()
            #expect(dialog.isFinished)
            #expect(answered.map { $0.map(path) } == [path(invoices)])
            dialog.close()
            try HiddenWindows.checkNothingVisible()
        }

        /// A folder renamed in the dialog is answered under its new name only while that is still where it is.
        /// A second new folder, left under the name the first one was made with, is a folder of its own:
        /// Choose answers it, not the first one.
        @Test func aSecondNewFolderIsAnsweredAsItself() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            let dialog = try await open(rig, on: papers)
            let pane = try #require(columns(dialog).panes.last)
            // The first new folder, named Receipts.
            dialog.newFolderButton.performClick(nil)
            await dialog.browser.fileChange?.value
            try await name("Receipts", in: dialog)
            #expect(await HiddenWindows.waitUntil(5) { pane.selectedItems.map(\.name) == ["Receipts"] })
            // The second, in the same folder, left as it was made: Escape gives its name up, not the dialog.
            dialog.newFolderButton.performClick(nil)
            await dialog.browser.fileChange?.value
            let untitled = papers.appendingPathComponent("untitled folder", isDirectory: true)
            #expect(await HiddenWindows.waitUntil(5) { FileManager.default.fileExists(atPath: untitled.path) })
            #expect(await HiddenWindows.waitUntil(5) { dialog.window?.firstResponder is NSText })
            try key("\u{1b}", 53, in: dialog)
            #expect(await HiddenWindows.waitUntil(5) { !(dialog.window?.firstResponder is NSText) })
            #expect(!dialog.isFinished)
            #expect(pane.selectedItems.map(\.name) == ["untitled folder"])
            #expect(try await answer(of: dialog) { dialog.chooseButton.performClick(nil) } == [path(untitled)])
            dialog.close()
            try HiddenWindows.checkNothingVisible()
        }

        /// A renamed folder is found again by its path as it is written, whether or not anything is at that path.
        /// (Under "/private", where the system keeps what tests make, a path that is asked of the disk comes
        /// back written differently once the folder is gone, and the other tests here cannot tell.)
        @Test func aRenameIsFoundByItsPathAsWritten() throws {
            let scratch = try BrowserScratch()
            let made = try scratch.makeFolder("Here")
            // The folder under its real path, as the system reports it.
            let real = try #require(realpath(made.path, nil))
            defer { free(real) }
            let folder = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            let there = FolderDialog.renameKey(folder)
            try FileManager.default.removeItem(at: folder)
            #expect(FolderDialog.renameKey(folder) == there)
        }

        /// A rename that was undone is forgotten: the folder is answered under the name it has again.
        @Test func anUndoneRenameIsForgotten() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            let bills = try rig.scratch.makeFolder("Papers/Bills")
            let invoices = papers.appendingPathComponent("Invoices", isDirectory: true)
            let dialog = try await open(rig, on: papers)
            let pane = try #require(columns(dialog).panes.last)
            try click(pane, "Bills")
            dialog.window?.makeFirstResponder(pane.table)
            dialog.browser.renameSelection(nil)
            try await name("Invoices", in: dialog)
            #expect(await HiddenWindows.waitUntil(5) { FileManager.default.fileExists(atPath: invoices.path) })
            #expect(await HiddenWindows.waitUntil(5) { pane.selectedItems.map(\.name) == ["Invoices"] })
            #expect(dialog.chosenFolders.map(path) == [path(invoices)])
            // Undone: it is Bills again, on disk and in the column.
            rig.world.operations.undoManager.undo()
            #expect(await HiddenWindows.waitUntil(5) {
                FileManager.default.fileExists(atPath: bills.path) && !FileManager.default.fileExists(atPath: invoices.path)
            })
            #expect(await HiddenWindows.waitUntil(5) { names(pane) == ["Bills"] })
            try click(pane, "Bills")
            #expect(pane.selectedItems.map(\.name) == ["Bills"])
            #expect(try await answer(of: dialog) { dialog.chooseButton.performClick(nil) } == [path(bills)])
            dialog.close()
            try HiddenWindows.checkNothingVisible()
        }

        /// Choose and New Folder pressed while a path is being typed go to that path first, as Return in the
        /// path does, and do nothing else: the dialog answers, and the folder is made, where it then is.
        /// A path that was only clicked into, with nothing typed, holds nothing up.
        @Test func aPathBeingTypedIsGoneToFirst() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            let taxes = try rig.scratch.makeFolder("Taxes")
            let trips = try rig.scratch.makeFolder("Trips")
            let dialog = try await open(rig, on: papers)
            /// Types a path into the dialog's path, without Return.
            func type(_ folder: URL) async throws {
                dialog.browser.addressBar.beginEditing()
                #expect(await HiddenWindows.waitUntil(5) { dialog.window?.firstResponder is NSText })
                try #require(dialog.window?.firstResponder as? NSTextView).string = folder.path
            }
            func shown() -> String? { dialog.browser.location.folderURL.map(path) }

            // Choose: there first, and no answer; again: that folder.
            try await type(taxes)
            #expect(try await answer(of: dialog) { dialog.chooseButton.performClick(nil) } == nil)
            #expect(!dialog.isFinished)
            #expect(await HiddenWindows.waitUntil(5) { shown() == path(taxes) })
            #expect(!(dialog.window?.firstResponder is NSText))

            // New Folder: there first, and no folder yet; again: a folder there.
            try await type(trips)
            dialog.newFolderButton.performClick(nil)
            #expect(await HiddenWindows.waitUntil(5) { shown() == path(trips) })
            await dialog.browser.fileChange?.value
            for folder in [papers, taxes, trips] {
                #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("untitled folder").path))
            }
            dialog.newFolderButton.performClick(nil)
            await dialog.browser.fileChange?.value
            #expect(await HiddenWindows.waitUntil(5) {
                FileManager.default.fileExists(atPath: trips.appendingPathComponent("untitled folder").path)
            })
            #expect(await HiddenWindows.waitUntil(5) { dialog.window?.firstResponder is NSText })
            try key("\u{1b}", 53, in: dialog)
            #expect(await HiddenWindows.waitUntil(5) { !(dialog.window?.firstResponder is NSText) })
            dialog.cancel()
            dialog.close()

            // The path clicked into and nothing typed: Choose answers at once.
            let plain = try await open(rig, on: papers)
            plain.browser.addressBar.beginEditing()
            #expect(await HiddenWindows.waitUntil(5) { plain.window?.firstResponder is NSText })
            #expect(try await answer(of: plain) { plain.chooseButton.performClick(nil) } == [path(papers)])
            plain.close()
            try HiddenWindows.checkNothingVisible()
        }

        /// A disk that is slow to say whether the folder shown last is still there does not hold the dialog up:
        /// after a moment it starts on the home folder.
        @Test func aSlowDiskDoesNotHoldTheDialogUp() async throws {
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            rig.world.store.set(papers.path, forKey: FolderDialog.lastFolderKey)
            // The disk says at once: the folder shown last.
            let last = await FolderDialog.start(for: nil, store: rig.world.store, places: rig.places)
            #expect(path(last) == path(papers))
            // It takes ten seconds to say: the home folder, long before that.
            var slow = rig.places
            slow.nearestExistingFolder = { url in
                try? await Task.sleep(for: .seconds(10))
                return url
            }
            let asked = ContinuousClock.now
            let start = await FolderDialog.start(for: nil, store: rig.world.store, places: slow)
            let waited = ContinuousClock.now - asked
            #expect(start == slow.home)
            #expect(waited < .seconds(5))
        }

        // MARK: No file is selected, and no page is shown

        /// The Right key moves into a folder's column and lands on its first folder, past the files before it;
        /// into a column that holds only files it does not move.
        @Test func theRightKeyLandsOnAFolder() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            // Folders and files in one order by name (not folders first).
            rig.world.settings.update { $0.keepsFoldersOnTop = false }
            let papers = try rig.scratch.makeFolder("Papers")
            try rig.scratch.makeFolder("Papers/Bills")
            rig.scratch.makeFile("Papers/Bills/april.txt")
            let paid = try rig.scratch.makeFolder("Papers/Bills/Paid")
            try rig.scratch.makeFolder("Papers/Notes")
            rig.scratch.makeFile("Papers/Notes/list.txt")
            let dialog = try await open(rig, on: papers)
            let strip = try columns(dialog)
            let first = try #require(strip.panes.last)
            func lastColumn() -> [String] { strip.panes.last.map { self.names($0) } ?? [] }
            func pressRight() throws {
                try key(String(try #require(UnicodeScalar(NSRightArrowFunctionKey))), 124, [.function, .numericPad], in: dialog)
            }

            // Bills holds a file, then a folder: the folder is what the key lands on.
            try click(first, "Bills")
            dialog.window?.makeFirstResponder(first.table)
            #expect(await HiddenWindows.waitUntil(5) { lastColumn() == ["april.txt", "Paid"] })
            let bills = try #require(strip.panes.last)
            try pressRight()
            #expect(bills.selectedItems.map(\.name) == ["Paid"])
            #expect(dialog.window?.firstResponder === bills.table)
            #expect(dialog.chosenFolders.map(path) == [path(paid)])

            // Notes holds only a file: the keyboard stays where it is, and nothing is selected there.
            try click(first, "Notes")
            dialog.window?.makeFirstResponder(first.table)
            #expect(await HiddenWindows.waitUntil(5) { lastColumn() == ["list.txt"] })
            let notes = try #require(strip.panes.last)
            try pressRight()
            #expect(notes.selectedItems.isEmpty)
            #expect(dialog.window?.firstResponder === first.table)
            #expect(first.selectedItems.map(\.name) == ["Notes"])
            try HiddenWindows.checkNothingVisible()
        }

        /// A force click on a file does nothing, as a click on it: the file is not selected and its name is not
        /// edited. On a folder's name it edits the name, as in a window.
        @Test func aForceClickSelectsNoFile() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            try rig.scratch.makeFolder("Papers/Bills")
            rig.scratch.makeFile("Papers/note.txt")
            let dialog = try await open(rig, on: papers)
            let pane = try #require(columns(dialog).panes.last)
            /// A force click on the name in a row, as AppKit hands it to the table.
            func forceClickName(_ name: String) throws {
                let cell = try #require(pane.table.view(atColumn: 0, row: try row(pane, name), makeIfNecessary: true) as? FileNameCellView)
                cell.layoutSubtreeIfNeeded()
                let spot = NSPoint(x: 6, y: cell.nameField.bounds.midY)
                try #require(FileTables.forceClick(in: pane.table, at: pane.table.convert(spot, from: cell.nameField), nameColumn: 0)?.action == .rename)
                pane.table.quickLook(with: try #require(ViewEvents.mouse(.leftMouseDown, in: cell.nameField, at: spot)))
            }

            try forceClickName("note.txt")
            #expect(pane.selectedItems.isEmpty)
            #expect(!(dialog.window?.firstResponder is NSText))

            try forceClickName("Bills")
            #expect(pane.selectedItems.map(\.name) == ["Bills"])
            #expect((dialog.window?.firstResponder as? NSTextView)?.string == "Bills")
            try key("\u{1b}", 53, in: dialog)
            #expect(await HiddenWindows.waitUntil(5) { !(dialog.window?.firstResponder is NSText) })
            #expect(!dialog.isFinished)
            try HiddenWindows.checkNothingVisible()
        }

        /// In icon view no file is selected either: a right-click on one shows the folder's own menu, as on
        /// empty space, a force click on one does nothing, and the arrow keys go past files to the next folder
        /// in the same row or column.
        @Test func iconViewSelectsNoFileEither() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            // Folders and files in one order by name (not folders first).
            rig.world.settings.update { $0.keepsFoldersOnTop = false }
            let papers = try rig.scratch.makeFolder("Papers")
            let alpha = try rig.scratch.makeFolder("Papers/Alpha")
            rig.scratch.makeFile("Papers/Beta.txt")
            try rig.scratch.makeFolder("Papers/Gamma")
            let dialog = try await open(rig, on: papers)
            dialog.browser.state.setViewStyle(.icon)
            #expect(await HiddenWindows.waitUntil(5) { dialog.browser.content is IconViewController })
            let icons = try #require(dialog.browser.content as? IconViewController)
            let collection = icons.collection
            /// Waits until the icon view shows `count` items, laid out.
            func shows(_ count: Int) async -> Bool {
                let listed = await HiddenWindows.waitUntil(10) {
                    icons.summary.state == .loaded && collection.numberOfItems(inSection: 0) == count
                }
                dialog.window?.contentView?.layoutSubtreeIfNeeded()
                dialog.window?.displayIfNeeded()
                return listed
            }
            func selected() -> [String] { icons.selectedItems.map(\.name) }
            func frame(_ index: Int) throws -> NSRect {
                try #require(collection.layoutAttributesForItem(at: IndexPath(item: index, section: 0))).frame
            }
            /// The middle of the name under an icon, in the collection view.
            func nameSpot(_ index: Int, _ name: String) throws -> NSPoint {
                let icon = try #require(collection.item(at: IndexPath(item: index, section: 0)) as? IconItem)
                try #require(icon.nameField.stringValue == name)
                return collection.convert(NSPoint(x: icon.nameField.bounds.midX, y: icon.nameField.bounds.midY), from: icon.nameField)
            }
            func press(_ key: Int, _ code: UInt16) throws {
                try self.key(String(try #require(UnicodeScalar(key))), code, [.function, .numericPad], in: dialog)
            }
            #expect(await shows(3))

            // A right-click on the file: nothing is selected, and the menu is the one of empty space.
            let onFile = try nameSpot(1, "Beta.txt")
            #expect(titles(ViewEvents.rightClickMenu(in: collection, at: onFile)).first == "New Folder")
            #expect(selected().isEmpty)
            // On a folder: the folder is selected, and the menu is its own.
            #expect(titles(ViewEvents.rightClickMenu(in: collection, at: try nameSpot(0, "Alpha"))).first == "Open")
            #expect(selected() == ["Alpha"])
            icons.select([])
            #expect(selected().isEmpty)

            // A force click on the file's name: nothing is selected, and no name is edited.
            collection.quickLook(with: try #require(ViewEvents.mouse(.leftMouseDown, in: collection, at: onFile)))
            #expect(selected().isEmpty)
            #expect(!(dialog.window?.firstResponder is NSText))

            // Right and Left: the three stand in one row, the file between the folders.
            let row = (try frame(0).midY, try frame(2).midY)
            try #require(abs(row.0 - row.1) < 1)
            icons.select([alpha])
            dialog.window?.makeFirstResponder(collection)
            #expect(selected() == ["Alpha"])
            try press(NSRightArrowFunctionKey, 124)
            #expect(selected() == ["Gamma"])
            try press(NSRightArrowFunctionKey, 124)
            #expect(selected() == ["Gamma"])
            try press(NSLeftArrowFunctionKey, 123)
            #expect(selected() == ["Alpha"])
            try press(NSLeftArrowFunctionKey, 123)
            #expect(selected() == ["Alpha"])

            // Up and Down: a row of folders, a row of files under it and a row of folders under that. (How
            // many icons a row holds is read from a folder of forty.)
            let probe = try rig.scratch.makeFolder("Probe")
            for index in 0..<40 { try rig.scratch.makeFolder(String(format: "Probe/p%02d", index)) }
            dialog.browser.open(.folder(probe))
            #expect(await shows(40))
            let top = try frame(0).midY
            let perRow = try (0..<40).map { try frame($0).midY }.filter { abs($0 - top) < 1 }.count
            try #require(perRow >= 2 && perRow < 40)
            let grid = try rig.scratch.makeFolder("Grid")
            for index in 0..<perRow {
                try rig.scratch.makeFolder(String(format: "Grid/a%02d", index))
                rig.scratch.makeFile(String(format: "Grid/b%02d.txt", index))
                try rig.scratch.makeFolder(String(format: "Grid/c%02d", index))
            }
            dialog.browser.open(.folder(grid))
            #expect(await shows(3 * perRow))
            icons.select([grid.appendingPathComponent("a01", isDirectory: true)])
            dialog.window?.makeFirstResponder(collection)
            #expect(selected() == ["a01"])
            try press(NSDownArrowFunctionKey, 125)
            #expect(selected() == ["c01"])
            try press(NSDownArrowFunctionKey, 125)
            #expect(selected() == ["c01"])
            try press(NSUpArrowFunctionKey, 126)
            #expect(selected() == ["a01"])
            try HiddenWindows.checkNothingVisible()
        }

        /// The dialog never becomes a page no folder can be chosen from: New Smart Folder, which would make it a
        /// search, is off in it, and "AirDrop" typed as its path is a name that means nothing there.
        @Test func theDialogShowsNoSearchAndNoAirDrop() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            let dialog = try await open(rig, on: papers)
            let smartFolder = NSMenuItem(title: "", action: #selector(BrowserWindowController.newSmartFolder(_:)), keyEquivalent: "")
            #expect(!dialog.browser.validateUserInterfaceItem(smartFolder))

            dialog.browser.addressBar.beginEditing()
            #expect(await HiddenWindows.waitUntil(5) { dialog.window?.firstResponder is NSText })
            try #require(dialog.window?.firstResponder as? NSTextView).string = "AirDrop"
            let sounds = rig.world.feedback.errorSounds
            try key("\r", 36, in: dialog)
            // Refused as a path to nothing is: the field stays, with its error sound.
            #expect(await HiddenWindows.waitUntil(5) { rig.world.feedback.errorSounds == sounds + 1 })
            #expect(dialog.browser.location == .folder(papers))
            #expect(dialog.window?.firstResponder is NSText)
            #expect(!dialog.isFinished)
            try key("\u{1b}", 53, in: dialog)
            #expect(await HiddenWindows.waitUntil(5) { !(dialog.window?.firstResponder is NSText) })
            try HiddenWindows.checkNothingVisible()
        }

        // MARK: Links to folders, a copy under way, drags, the sidebar, the Inspector

        /// A symbolic link that leads to a folder is no file: it is not dimmed, it can be selected, and Choose
        /// answers it under its own path. A link to a file is a file.
        @Test func aLinkToAFolderCanBeChosen() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            let bills = try rig.scratch.makeFolder("Papers/Bills")
            let note = rig.scratch.makeFile("Papers/note.txt")
            let toBills = try rig.scratch.makeSymbolicLink("Papers/Shortcut", to: bills)
            try rig.scratch.makeSymbolicLink("Papers/Pointer", to: note)
            let dialog = try await open(rig, on: papers)
            let pane = try #require(columns(dialog).panes.last)
            // (Where a link leads is read after the listing.)
            #expect(await HiddenWindows.waitUntil(5) {
                (0..<pane.table.numberOfRows).compactMap { pane.item(atRow: $0) }.first { $0.name == "Shortcut" }?.linksToFolder == true
            })
            func dimmed(_ name: String) throws -> Bool? {
                (pane.tableView(pane.table, viewFor: nil, row: try row(pane, name)) as? FileNameCellView)?.isDimmed
            }
            #expect(try dimmed("Shortcut") == false)
            #expect(try dimmed("Pointer") == true)
            try click(pane, "Pointer")
            #expect(pane.selectedItems.isEmpty)
            try click(pane, "Shortcut")
            #expect(pane.selectedItems.map(\.name) == ["Shortcut"])
            #expect(dialog.chosenFolders.map(path) == [path(toBills)])
            #expect(try await answer(of: dialog) { dialog.chooseButton.performClick(nil) } == [path(toBills)])
            try HiddenWindows.checkNothingVisible()
        }

        /// Choose answers at once while another change to files that was started in the dialog is still under
        /// way (a copy can take minutes): only a name is waited for.
        @Test func chooseDoesNotWaitForACopy() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            let dialog = try await open(rig, on: papers)
            // A change to files that takes long, as the window keeps it.
            let copy = Task { _ = try? await Task.sleep(for: .seconds(20)) }
            defer { copy.cancel() }
            dialog.browser.fileChange = copy
            let began = Date()
            #expect(try await answer(of: dialog) { dialog.choose() } == [path(papers)])
            #expect(Date().timeIntervalSince(began) < 5)
            try HiddenWindows.checkNothingVisible()
        }

        /// A folder dragged to the dialog from another window or another app is not moved into the folder
        /// shown: the dialog goes to it, as the system's panel does (for a file, to its folder), and the pointer
        /// gets no badge. The sidebar's rows take nothing from elsewhere. What is dragged within the dialog is
        /// moved as in a window, and nothing is opened by being dropped on an application.
        @Test func whatIsDraggedToItIsShownNotMoved() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            let bills = try rig.scratch.makeFolder("Papers/Bills")
            let old = try rig.scratch.makeFolder("Papers/Old")
            let water = rig.scratch.makeFile("Papers/Bills/water.pdf")
            let trips = try rig.scratch.makeFolder("Trips")
            let dialog = try await open(rig, on: papers)
            let pane = try #require(columns(dialog).panes.last)
            pane.drops.modifiers = { [] }
            let onBills = try row(pane, "Bills")
            func shown() -> String? { dialog.browser.location.folderURL.map(path) }

            // Within the dialog (the drag began in its own list): a move, as in a window.
            let own = FakeDraggingInfo(files: [old], sequence: 1)
            own.destinationWindow = dialog.window
            own.source = pane.table
            #expect(pane.tableView(pane.table, validateDrop: own, proposedRow: onBills, proposedDropOperation: .on) == .move)
            // No file is opened by being dropped on an application here, wherever it comes from.
            let viewer = rig.scratch.url.appendingPathComponent("Viewer.app", isDirectory: true)
            #expect(!pane.drops.canOpen(own, with: viewer))
            #expect(pane.drops.canOpen(FakeDraggingInfo(files: [old], sequence: 2), with: viewer))

            // From elsewhere (another app: the drag has no source here), over a folder's row: no badge, and
            // the dialog goes to the folder. Nothing is moved.
            let folder = FakeDraggingInfo(files: [trips], sequence: 3)
            folder.destinationWindow = dialog.window
            #expect(pane.tableView(pane.table, validateDrop: folder, proposedRow: onBills, proposedDropOperation: .on) == .generic)
            #expect(pane.tableView(pane.table, acceptDrop: folder, row: onBills, dropOperation: .on))
            #expect(await HiddenWindows.waitUntil(5) { shown() == path(trips) })
            #expect(FileManager.default.fileExists(atPath: trips.path))
            #expect(!FileManager.default.fileExists(atPath: bills.appendingPathComponent("Trips").path))

            // A file from elsewhere: its folder is shown.
            #expect(await read(dialog))
            let last = try #require(columns(dialog).panes.last)
            let file = FakeDraggingInfo(files: [water], sequence: 4)
            file.destinationWindow = dialog.window
            #expect(last.tableView(last.table, validateDrop: file, proposedRow: -1, proposedDropOperation: .on) == .generic)
            #expect(last.tableView(last.table, acceptDrop: file, row: -1, dropOperation: .on))
            #expect(await HiddenWindows.waitUntil(5) { shown() == path(bills) })
            #expect(FileManager.default.fileExists(atPath: water.path))
            #expect(!FileManager.default.fileExists(atPath: trips.appendingPathComponent("water.pdf").path))

            // The sidebar's rows take nothing from elsewhere either (a tag's row would tag the files); what is
            // dragged within the dialog they take as in a window.
            let sidebar = try #require(dialog.browser.sidebar as? SidebarViewController)
            let outline = sidebar.outlineView
            let red = try #require((0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? SidebarNode }.first { $0.item?.title == "Red" })
            #expect(sidebar.outlineView(outline, validateDrop: file, proposedItem: red, proposedChildIndex: NSOutlineViewDropOnItemIndex) == [])
            // (The drag begins in the list the dialog shows now: the one before has left the window.)
            #expect(await read(dialog))
            let within = FakeDraggingInfo(files: [water], sequence: 5)
            within.destinationWindow = dialog.window
            within.source = try #require(columns(dialog).panes.last).table
            #expect(sidebar.outlineView(outline, validateDrop: within, proposedItem: red, proposedChildIndex: NSOutlineViewDropOnItemIndex) == .generic)
            try HiddenWindows.checkNothingVisible()
        }

        /// The dialog opens no file and has no tabs: in its sidebar a favourite that is a file is shown in its
        /// folder, and a place's menu says Open, which opens the place in the dialog.
        @Test func theSidebarOpensNoFileAndNoTab() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig { scratch in
                let note = scratch.url.appendingPathComponent("Papers/note.txt", isDirectory: false)
                let trips = scratch.url.appendingPathComponent("Trips", isDirectory: true)
                return SidebarSnapshot(sections: [SidebarSection(kind: .favorites, title: "Favorites", items: [
                    SidebarItem(id: "favorite:1", title: "note.txt", kind: .file(note), url: note),
                    SidebarItem(id: "favorite:2", title: "Trips", kind: .folder(trips), url: trips),
                ])])
            }
            let papers = try rig.scratch.makeFolder("Papers")
            rig.scratch.makeFile("Papers/note.txt")
            let trips = try rig.scratch.makeFolder("Trips")
            let dialog = try await open(rig, on: trips)
            let sidebar = try #require(dialog.browser.sidebar as? SidebarViewController)
            let outline = sidebar.outlineView
            func sidebarRow(_ title: String) throws -> Int {
                try #require((0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? SidebarNode)?.item?.title == title })
            }
            func shown() -> String? { dialog.browser.location.folderURL.map(path) }

            // A click on the file: its folder is shown, and nothing is handed to another app.
            let rect = outline.rect(ofRow: try sidebarRow("note.txt"))
            HiddenWindows.click(outline, at: NSPoint(x: rect.midX, y: rect.midY))
            #expect(await HiddenWindows.waitUntil(5) { shown() == path(papers) })
            #expect(rig.world.workspace.opened.isEmpty)

            // A place's menu: Open, in the dialog itself.
            let menu = try #require(sidebar.menu(forRow: try sidebarRow("Trips")))
            #expect(titles(menu).first == "Open")
            let item = try #require(menu.items.first)
            #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
            #expect(await HiddenWindows.waitUntil(5) { shown() == path(trips) })
            #expect(!dialog.isFinished)
            try HiddenWindows.checkNothingVisible()
        }

        /// The Inspector stays with the windows: what is selected in the dialog is not shown in it.
        @Test func theInspectorStaysWithTheWindows() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            let papers = try rig.scratch.makeFolder("Papers")
            try rig.scratch.makeFolder("Papers/Bills")
            rig.world.info.toggleInspector(for: [], services: rig.world.services)
            #expect(rig.world.info.isInspecting)
            let before = rig.world.info.inspected.count
            let dialog = try await open(rig, on: papers)
            let pane = try #require(columns(dialog).panes.last)
            try click(pane, "Bills")
            #expect(pane.selectedItems.map(\.name) == ["Bills"])
            #expect(rig.world.info.inspected.count == before)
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

        /// What is said or listed once for the whole app is kept by the app, also when it is said in the dialog:
        /// the yes to changing Finder's sidebar, and the servers of Connect to Server.
        @Test func whatIsTheAppsIsKeptByTheApp() throws {
            let world = TestWorld()
            let own = FolderDialog.services(from: world.services)
            own.store.set(true, forKey: SidebarFavorites.consentKey)
            own.store.set(["smb://files.example"], forKey: ConnectToServerForm.recentsKey)
            own.store.set(220, forKey: "ADialogsOwnWidth")
            #expect(world.store.object(forKey: SidebarFavorites.consentKey) as? Bool == true)
            #expect(world.store.object(forKey: ConnectToServerForm.recentsKey) as? [String] == ["smb://files.example"])
            #expect(world.store.object(forKey: "ADialogsOwnWidth") == nil)
            #expect(own.store.object(forKey: "ADialogsOwnWidth") as? Int == 220)
            own.store.removeObject(forKey: SidebarFavorites.consentKey)
            #expect(world.store.object(forKey: SidebarFavorites.consentKey) == nil)
            #expect(own.store.object(forKey: SidebarFavorites.consentKey) == nil)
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
            // (And its size, which a test's window is given by the harness: the dialog's own.)
            #expect(unshown.window?.frame.size == FolderDialog.defaultSize)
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

            // Go > Recent Folders, chosen while the dialog has the keyboard, goes there in the dialog: the
            // window behind it stays where it is.
            manager.goToRecentFolder(bills, keyWindow: dialogWindow)
            #expect(dialog.browser.location == .folder(bills))
            #expect(controller.location == .folder(papers))
            #expect(await read(dialog))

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
            // With no dialog up, Recent Folders goes there in the window used last.
            manager.goToRecentFolder(taxes, keyWindow: window)
            #expect(controller.location == .folder(taxes))
            controller.close()
            try HiddenWindows.checkNothingVisible()
        }
    }
}
