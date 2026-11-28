import AppKit
import ExplorerCore
import Testing
import UniformTypeIdentifiers
@testable import ExplorerApp

extension UITests {
    /// Get Info: Explorer's own window, where Finder's used to be opened. The windows here are never put on a
    /// screen.
    @Suite struct InfoWindowTests {
        typealias Section = InfoWindowController.Section

        private func open(_ url: URL, in world: TestWorld) async -> InfoWindowController {
            let controller = InfoWindowController(url: url, services: world.services)
            #expect(await HiddenWindows.waitUntil(8) { controller.isLoaded })
            return controller
        }

        private func ended(_ field: NSTextField) -> Notification {
            Notification(name: NSControl.textDidEndEditingNotification, object: field)
        }

        private func mode(of url: URL) -> mode_t {
            var info = stat()
            return lstat(url.path, &info) == 0 ? info.st_mode & 0o777 : 0
        }

        @Test func aFilesWindowSaysWhatFindersDoesWhereFindersDoes() async throws {
            let scratch = try BrowserScratch()
            let file = scratch.makeFile("Report.txt", contents: "hello")
            let world = TestWorld()
            let controller = await open(file, in: world)
            defer { controller.window?.close() }
            let window = try #require(controller.window)
            #expect(window.title == "Report.txt Info")
            #expect(window.representedURL == file)
            #expect(controller.nameLabel.stringValue == "Report.txt")
            #expect(controller.sizeLabel.stringValue == "5 bytes")
            #expect(!controller.modifiedLabel.stringValue.isEmpty)

            // General's lines, in Finder's order and with Finder's captions.
            #expect(controller.generalRows.captionsShown == ["Kind:", "Size:", "Where:", "Created:", "Modified:"])
            let size = try #require(controller.generalRows.value(forCaption: "Size"))
            #expect(size.hasPrefix("5 bytes (") && size.hasSuffix(" on disk)"))
            let place = try #require(controller.generalRows.value(forCaption: "Where"))
            #expect(place.hasSuffix(" ▸ " + scratch.url.lastPathComponent))
            #expect(controller.generalRows.value(forCaption: "Kind") != "--")

            // Finder's measures: a window 265 points wide, the icon and the first heading where Finder's are,
            // the values after the widest caption ("Modified:"), the checkboxes 17 points before them.
            #expect(window.contentRect(forFrameRect: window.frame).width == 265)
            #expect(controller.iconView.frame == NSRect(x: 11, y: 11, width: 32, height: 32))
            #expect(controller.headings[.general]?.title.stringValue == "General:")
            #expect(controller.headings[.general]?.disclosure.frame == NSRect(x: 6, y: 91, width: 15, height: 15))
            let linesTop = controller.generalRows.frame.minY
            #expect(linesTop == 112, "the lines start at \(linesTop)")
            #expect(controller.generalRows.valueX == 71, "the values start at \(controller.generalRows.valueX)")
            #expect(controller.stationeryBox.frame.minX == 55)
            #expect(controller.lockedBox.frame.minY == controller.stationeryBox.frame.minY + 20)
            let more = try #require(controller.headings[.more]?.disclosure.frame.minY)
            #expect(more == controller.lockedBox.frame.minY + 26)

            // A file has all seven sections; General and Preview are open, as in a Finder left as it came.
            #expect(controller.sections == Section.allCases)
            #expect(controller.openSections == [.general, .preview])
            #expect(controller.page.lines.count == 7)
            #expect(controller.page.lines.first == 91 - 3.5)
            // The page ends 18 points under its last heading while that is folded, and the window is as high.
            let last = try #require(controller.headings[.sharing]?.disclosure.frame.minY)
            #expect(controller.pageHeight == last + 18)
            #expect(window.contentRect(forFrameRect: window.frame).height == controller.pageHeight)

            // Who may do what: the owner first, then the group, then everyone.
            #expect(controller.details.parties.count == 3)
            #expect(controller.details.parties.first?.name.hasSuffix(" (Me)") == true)
            #expect(controller.details.parties.first?.access == .readWrite)
            #expect(controller.details.parties.last?.name == "everyone")
            #expect(controller.accessLabel.stringValue == "You can read and write")
            #expect(controller.lockedBox.isEnabled && controller.stationeryBox.isEnabled)
            #expect(world.workspace.opened.isEmpty)
        }

        @Test func aFolderIsAddedUpAndHasNoOpenWith() async throws {
            let scratch = try BrowserScratch()
            let folder = try scratch.makeFolder("Album")
            for name in ["a.txt", "b.txt", "c.txt"] {
                FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data(repeating: 120, count: 10))
            }
            let inner = folder.appendingPathComponent("More", isDirectory: true)
            try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: inner.appendingPathComponent("d.txt").path, contents: Data(repeating: 120, count: 10))
            let world = TestWorld()
            let controller = await open(folder, in: world)
            defer { controller.window?.close() }
            #expect(await HiddenWindows.waitUntil(8) { controller.details.itemCount != nil })
            // Three files, a folder and the file in it.
            #expect(controller.details.itemCount == 5)
            #expect(controller.details.size == 40)
            let size = try #require(controller.generalRows.value(forCaption: "Size"))
            #expect(size.hasPrefix("40 bytes (") && size.hasSuffix(" on disk) for 5 items"))
            #expect(controller.sizeLabel.stringValue == "40 bytes")
            // No "Open with" and no "Stationery pad" for a folder.
            #expect(!controller.sections.contains(.opensWith))
            #expect(controller.headings[.opensWith]?.disclosure.isHidden == true)
            #expect(controller.page.lines.count == 6)
            #expect(controller.stationeryBox.isHidden && !controller.lockedBox.isHidden)
        }

        @Test func theNameFieldRenamesTheItem() async throws {
            let scratch = try BrowserScratch()
            let file = scratch.makeFile("Draft.txt")
            scratch.makeFile("Taken.txt")
            let world = TestWorld()
            let controller = await open(file, in: world)
            defer { controller.window?.close() }
            #expect(controller.nameField.isHidden)
            controller.toggle(.name)
            #expect(controller.openSections.contains(.name))
            #expect(!controller.nameField.isHidden && !controller.hideExtensionBox.isHidden)
            #expect(controller.nameField.stringValue == "Draft.txt")
            controller.nameField.stringValue = "Final.txt"
            controller.controlTextDidEndEditing(ended(controller.nameField))
            #expect(await HiddenWindows.waitUntil(8) { controller.url.lastPathComponent == "Final.txt" && controller.details.name == "Final.txt" })
            #expect(FileManager.default.fileExists(atPath: scratch.url.appendingPathComponent("Final.txt").path))
            #expect(!FileManager.default.fileExists(atPath: file.path))
            #expect(controller.window?.title == "Final.txt Info")
            #expect(controller.nameLabel.stringValue == "Final.txt")
            // A name that is taken: Finder's message, and the field says the item's name again.
            controller.nameField.stringValue = "Taken.txt"
            controller.controlTextDidEndEditing(ended(controller.nameField))
            #expect(await HiddenWindows.waitUntil(8) { world.windows.asked.count == 1 })
            #expect(world.windows.asked.last?.messageText.contains("already taken") == true)
            #expect(await HiddenWindows.waitUntil(8) { controller.nameField.stringValue == "Final.txt" })
            #expect(controller.url.lastPathComponent == "Final.txt")

            // Another extension: Finder's question. "Keep .txt" changes nothing; "Use .md" renames.
            world.windows.answers = [.alertFirstButtonReturn, .alertSecondButtonReturn]
            controller.nameField.stringValue = "Final.md"
            controller.controlTextDidEndEditing(ended(controller.nameField))
            #expect(await HiddenWindows.waitUntil(8) { world.windows.asked.count == 2 })
            #expect(world.windows.asked.last?.messageText.contains("change the extension from “.txt” to “.md”") == true)
            #expect(await HiddenWindows.waitUntil(8) { controller.nameField.stringValue == "Final.txt" })
            #expect(FileManager.default.fileExists(atPath: scratch.url.appendingPathComponent("Final.txt").path))
            controller.nameField.stringValue = "Final.md"
            controller.controlTextDidEndEditing(ended(controller.nameField))
            #expect(await HiddenWindows.waitUntil(8) { controller.url.lastPathComponent == "Final.md" && controller.details.name == "Final.md" })
            #expect(FileManager.default.fileExists(atPath: scratch.url.appendingPathComponent("Final.md").path))
            // An empty name is no name: nothing is asked and nothing changes.
            controller.nameField.stringValue = "   "
            controller.controlTextDidEndEditing(ended(controller.nameField))
            await HiddenWindows.settle(0.3)
            #expect(controller.nameField.stringValue == "Final.md")
            #expect(world.windows.asked.count == 3)
        }

        @Test func theWindowFollowsAnItemRenamedElsewhere() async throws {
            let scratch = try BrowserScratch()
            let file = scratch.makeFile("Before.txt")
            let world = TestWorld()
            let controller = await open(file, in: world)
            defer { controller.window?.close() }
            // Renamed by something else (a file view, another app): read again, as when the window comes
            // forward, the window is about the item where it is now.
            try FileManager.default.moveItem(at: file, to: scratch.url.appendingPathComponent("After.txt"))
            controller.refresh()
            #expect(await HiddenWindows.waitUntil(8) { controller.url.lastPathComponent == "After.txt" && controller.details.name == "After.txt" })
            #expect(controller.window?.title == "After.txt Info")
            #expect(controller.nameLabel.stringValue == "After.txt")
            #expect(controller.generalRows.value(forCaption: "Kind") != "--")
        }

        @Test func theCheckboxesLockTheItemMakeItStationeryAndHideItsExtension() async throws {
            let scratch = try BrowserScratch()
            let file = scratch.makeFile("Letter.txt")
            // (A locked file could not be cleared away with its folder.)
            defer { InfoReader.setLocked(false, file) }
            let world = TestWorld()
            let controller = await open(file, in: world)
            defer { controller.window?.close() }
            controller.stationeryBox.state = .on
            controller.stationeryChanged(nil)
            #expect(await HiddenWindows.waitUntil(8) { controller.details.isStationery })
            #expect(InfoReader.isStationery(file))
            #expect(controller.stationeryBox.state == .on)
            controller.stationeryBox.state = .off
            controller.stationeryChanged(nil)
            #expect(await HiddenWindows.waitUntil(8) { !controller.details.isStationery })
            // Nothing is left of Finder's notes once the last of them is cleared.
            #expect(getxattr(file.path, InfoReader.finderInfoAttribute, nil, 0, 0, 0) < 0)

            controller.hideExtensionBox.state = .on
            controller.hideExtensionChanged(nil)
            #expect(await HiddenWindows.waitUntil(8) { controller.details.hidesExtension })
            #expect((try? URL(fileURLWithPath: file.path).resourceValues(forKeys: [.hasHiddenExtensionKey]))?.hasHiddenExtension == true)

            controller.lockedBox.state = .on
            controller.lockedChanged(nil)
            #expect(await HiddenWindows.waitUntil(8) { controller.details.isLocked })
            #expect((try? URL(fileURLWithPath: file.path).resourceValues(forKeys: [.isUserImmutableKey]))?.isUserImmutable == true)
            // A locked item's name is not changed here; unlocking it stays possible.
            #expect(!controller.nameField.isEditable && !controller.stationeryBox.isEnabled && !controller.hideExtensionBox.isEnabled)
            #expect(controller.lockedBox.isEnabled)
            controller.lockedBox.state = .off
            controller.lockedChanged(nil)
            #expect(await HiddenWindows.waitUntil(8) { !controller.details.isLocked })
            #expect(controller.nameField.isEditable)
            #expect(world.feedback.errorSounds == 0)
        }

        @Test func aCommentIsKeptWithTheItemWhereSpotlightReadsIt() async throws {
            let scratch = try BrowserScratch()
            let file = scratch.makeFile("Invoice.txt")
            let world = TestWorld()
            let controller = await open(file, in: world)
            defer { controller.window?.close() }
            controller.toggle(.comments)
            #expect(!controller.commentField.isHidden)
            controller.commentField.stringValue = "For the accountant"
            controller.controlTextDidEndEditing(ended(controller.commentField))
            #expect(await HiddenWindows.waitUntil(8) { controller.details.comment == "For the accountant" })
            #expect(InfoReader.comment(of: file) == "For the accountant")
            // Another window on the item shows it.
            let second = await open(file, in: world)
            #expect(second.commentField.stringValue == "For the accountant")
            second.window?.close()
            // Emptied, the comment goes.
            controller.commentField.stringValue = ""
            controller.controlTextDidEndEditing(ended(controller.commentField))
            #expect(await HiddenWindows.waitUntil(8) { controller.details.comment.isEmpty })
            #expect(getxattr(file.path, InfoReader.commentAttribute, nil, 0, 0, 0) < 0)
        }

        @Test func tagsEditedInTheWindowAreTheItemsTags() async throws {
            let scratch = try BrowserScratch()
            let file = scratch.makeFile("Plan.txt")
            let world = TestWorld()
            let controller = await open(file, in: world)
            defer { controller.window?.close() }
            #expect(controller.tagsView.shown.isEmpty)
            // The field stands in Finder's frame, on the window's own ground.
            #expect(controller.page.tagsFrame == NSRect(x: 4, y: 51, width: 257, height: 33))
            #expect(!controller.tagsView.drawsGround)
            controller.tagsView.onChange?(["Red", "Work"])
            #expect(await HiddenWindows.waitUntil(8) {
                (try? URL(fileURLWithPath: file.path).resourceValues(forKeys: [.tagNamesKey]))?.tagNames == ["Red", "Work"]
            })
            #expect(controller.tagsView.shown.map(\.name) == ["Red", "Work"])
            #expect(world.feedback.errorSounds == 0)
        }

        @Test func theOwnerChoosesWhoMayDoWhat() async throws {
            let scratch = try BrowserScratch()
            let file = scratch.makeFile("Budget.txt")
            chmod(file.path, 0o644)
            let world = TestWorld()
            let controller = await open(file, in: world)
            defer { controller.window?.close() }
            controller.toggle(.sharing)
            #expect(controller.partiesView.parties.map(\.access) == [.readWrite, .readOnly, .readOnly])
            #expect(controller.partiesView.menus.count == 3 && controller.partiesView.menus.allSatisfy(\.isEnabled))
            // Nobody takes the owner's own way in away: that line has no "No Access".
            #expect(controller.partiesView.menus.first?.itemTitles == ["Read & Write", "Read only"])
            controller.partiesView.choose(.none, forParty: 2)
            #expect(await HiddenWindows.waitUntil(8) { controller.details.parties.last?.access == InfoDetails.Access.none })
            #expect(mode(of: file) == 0o640)
            controller.partiesView.choose(.readWrite, forParty: 1)
            #expect(await HiddenWindows.waitUntil(8) { controller.details.parties.dropFirst().first?.access == .readWrite })
            #expect(mode(of: file) == 0o660)

            // A folder that may be read may be opened; a drop box may be written into and opened, not read.
            let folder = try scratch.makeFolder("Shared")
            chmod(folder.path, 0o700)
            #expect(InfoReader.setAccess(.readOnly, forParty: 2, of: folder))
            #expect(mode(of: folder) == 0o705)
            #expect(InfoReader.setAccess(.writeOnly, forParty: 1, of: folder))
            #expect(mode(of: folder) == 0o735)
            #expect(InfoReader.setAccess(.none, forParty: 2, of: folder))
            #expect(mode(of: folder) == 0o730)
            #expect(InfoReader.parties(of: folder).map(\.access) == [.readWrite, .writeOnly, InfoDetails.Access.none])
            // A link's own privileges are not changed (the change would land on what it leads to).
            let link = try scratch.makeSymbolicLink("Link", to: file)
            #expect(!InfoReader.setAccess(.none, forParty: 2, of: link))
            #expect(mode(of: file) == 0o660)
        }

        @Test func openWithChangesTheApplicationForThisFileAndForAllLikeIt() async throws {
            let scratch = try BrowserScratch()
            let file = scratch.makeFile("Notes.txt")
            let world = TestWorld()
            let controller = await open(file, in: world)
            defer { controller.window?.close() }
            controller.toggle(.opensWith)
            // (TextEdit is on every Mac and opens plain text.)
            try #require(controller.appsButton.numberOfItems > 0)
            let chosen = try #require(controller.appsButton.lastItem?.representedObject as? URL)
            controller.appsButton.select(controller.appsButton.lastItem)
            controller.appChosen(nil)
            #expect(await HiddenWindows.waitUntil(8) { world.workspace.defaultsSet.count == 1 })
            #expect(world.workspace.defaultsSet.first?.application == chosen)
            #expect(world.workspace.defaultsSet.first?.file == file)

            // Change All…: Finder's question first. Cancel changes nothing.
            world.windows.answers = [.alertSecondButtonReturn, .alertFirstButtonReturn]
            controller.changeAll(nil)
            #expect(await HiddenWindows.waitUntil(8) { world.windows.asked.count == 1 })
            await HiddenWindows.settle(0.2)
            #expect(world.workspace.kindDefaultsSet.isEmpty)
            #expect(world.windows.asked.last?.messageText.contains("change all similar documents") == true)
            #expect(world.windows.asked.last?.informativeText.contains("“.txt”") == true)
            controller.changeAll(nil)
            #expect(await HiddenWindows.waitUntil(8) { world.workspace.kindDefaultsSet.count == 1 })
            #expect(world.workspace.kindDefaultsSet.first?.type == .plainText)
        }

        @Test func sectionsFoldAndTheNextWindowStartsTheSame() async throws {
            let scratch = try BrowserScratch()
            let file = scratch.makeFile("Minutes.txt")
            let world = TestWorld()
            let controller = await open(file, in: world)
            defer { controller.window?.close() }
            func pitch(_ a: Section, _ b: Section) -> CGFloat {
                (controller.headings[b]?.disclosure.frame.minY ?? 0) - (controller.headings[a]?.disclosure.frame.minY ?? 0)
            }
            // Folded sections stand 20 points apart, as Finder's do.
            #expect(pitch(.more, .name) == 20 && pitch(.name, .comments) == 20 && pitch(.comments, .opensWith) == 20)
            #expect(pitch(.opensWith, .preview) == 20)
            // An item without a picture of its contents shows its icon, 128 points, in the middle.
            #expect(controller.previewView.frame.size == NSSize(width: 128, height: 128))
            #expect(controller.previewView.frame.minX == 69)
            let underPreview = pitch(.preview, .sharing)
            #expect(underPreview == 161, "from Preview to the next heading: \(underPreview)")
            let before = controller.pageHeight
            controller.headings[.general]?.disclosure.performClick(nil)
            #expect(!controller.openSections.contains(.general))
            #expect(controller.generalRows.isHidden && controller.lockedBox.isHidden && controller.stationeryBox.isHidden)
            #expect(pitch(.general, .more) == 20)
            #expect(controller.pageHeight < before)
            #expect(controller.window.map { $0.contentRect(forFrameRect: $0.frame).height } == controller.pageHeight)
            #expect(world.store.object(forKey: InfoWindowController.openSectionsKey) as? [String] == ["Preview:"])
            let next = await open(file, in: world)
            #expect(next.openSections == [.preview])
            next.window?.close()
        }

        @Test func oneWindowForAnItemBroughtForwardWhenAskedForAgain() async throws {
            let scratch = try BrowserScratch()
            let a = scratch.makeFile("a.txt"), b = scratch.makeFile("b.txt")
            let world = TestWorld()
            world.windows.screenFrames = [CGRect(x: 0, y: 0, width: 1920, height: 1080)]
            let windows = InfoWindows()
            windows.showInfo(for: [a, b], services: world.services)
            #expect(windows.controllers.map(\.url) == [a, b])
            #expect(world.windows.shown.count == 2)
            // Side by side from the screen's top left, as Finder sets its Info windows.
            let first = try #require(windows.controllers.first?.window), second = try #require(windows.controllers.last?.window)
            #expect(first.frame.minX == 10 && first.frame.maxY == 1070)
            #expect(second.frame.minX == 285 && second.frame.maxY == 1070)
            // Read, a window keeps its top edge where it was put.
            #expect(await HiddenWindows.waitUntil(8) { windows.controllers.allSatisfy(\.isLoaded) })
            #expect(first.frame.maxY == 1070 && first.frame.minX == 10)
            // Asked for again, the item's window comes forward; no second one.
            windows.showInfo(for: [a], services: world.services)
            #expect(windows.controllers.count == 2)
            #expect(world.windows.shown.count == 3)
            #expect(world.windows.shown.last === first)
            first.close()
            #expect(windows.controllers.map(\.url) == [b])
            // Ten items get a window each; more than ten get one window for all of them, as in Finder.
            let many = (0..<14).map { scratch.makeFile("f\($0).txt") }
            windows.showInfo(for: many, services: world.services)
            #expect(windows.controllers.count == 1)
            #expect(windows.summaries.count == 1)
            windows.showInfo(for: Array(many.prefix(10)), services: world.services)
            #expect(windows.controllers.count == 11)
            for controller in windows.controllers { controller.window?.close() }
            for summary in windows.summaries { summary.window?.close() }
            #expect(windows.controllers.isEmpty)
            #expect(windows.summaries.isEmpty)
        }

        @Test func aFileUnderTwoNamesIsAddedUpOnceAndCountedTwice() throws {
            // Finder's Info window says 4,954,613 bytes for Calculator, which holds one 53-byte file under
            // two names: every name counted gives 4,954,666.
            let scratch = try BrowserScratch()
            let folder = try scratch.makeFolder("Linked")
            let first = folder.appendingPathComponent("first.bin")
            FileManager.default.createFile(atPath: first.path, contents: Data(repeating: 7, count: 100))
            try FileManager.default.linkItem(at: first, to: folder.appendingPathComponent("second.bin"))
            FileManager.default.createFile(atPath: folder.appendingPathComponent("other.bin").path, contents: Data(repeating: 7, count: 30))
            let measured = try #require(InfoReader.measure(folder, stop: { false }))
            #expect(measured.size == 130)
            #expect(measured.count == 3)
            // Told to stop, it says nothing rather than half a sum.
            #expect(InfoReader.measure(folder, stop: { true }) == nil)
        }

        @Test func aFontIsShownByItsLettersAndAPhotographByItself() throws {
            // Finder's strip for Helvetica is 233 points wide and 50 high.
            let strip = try #require(InfoReader.fontSpecimen(of: URL(fileURLWithPath: "/System/Library/Fonts/Helvetica.ttc"), width: 233, scale: 2))
            #expect(strip.width == 466)
            #expect(strip.height == 100)
            #expect(InfoReader.fontSpecimen(of: URL(fileURLWithPath: "/System/Library/CoreServices/SystemVersion.plist"), width: 233, scale: 2) == nil)
            let picture = try #require(InfoReader.picture(of: URL(fileURLWithPath: "/System/Library/Desktop Pictures/Mac Blue.heic"), longestSide: 256))
            #expect(max(picture.width, picture.height) == 256)
            #expect(InfoReader.picture(of: URL(fileURLWithPath: "/System/Library/CoreServices/SystemVersion.plist"), longestSide: 256) == nil)
        }

        @Test func theStartupDiskSaysWhatItsTwoVolumesUse() throws {
            // Finder shows the system's and the data's volumes as one disk and adds up what each uses.
            let whole = try #require(InfoReader.usedBytes(onVolume: URL(fileURLWithPath: "/")))
            let data = try #require(InfoReader.usedBytes(onVolume: URL(fileURLWithPath: "/System/Volumes/Data")))
            #expect(data > 0 && whole > data)
            // The two are less than everything used in their container, which holds other disks too (what
            // the capacity less the free room gives, which counts the container's other disks as well).
            let values = try URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
            let container = Int64(try #require(values.volumeTotalCapacity)) - Int64(try #require(values.volumeAvailableCapacity))
            #expect(whole <= container, "the startup disk uses \(whole) of the \(container) used in its container")
            let disk = InfoReader.read(URL(fileURLWithPath: "/"))
            let used = try #require(disk.volume.first { $0.caption == "Used" })
            guard case .text(let line) = used.value else {
                Issue.record("Used is not a line of words")
                return
            }
            #expect(line.hasSuffix(" on disk)") && line.contains(" bytes ("))
        }

        @Test func whatIsReadOfTheSystemsOwnItemsIsWhatFinderSays() async throws {
            // (Read in Finder's own Info windows, 2026-11-26.)
            #expect(InfoReader.place(of: URL(fileURLWithPath: "/System/Library/Fonts/Helvetica.ttc")) == "Macintosh HD ▸ System ▸ Library ▸ Fonts")
            let app = InfoReader.read(URL(fileURLWithPath: "/System/Applications/Calculator.app"))
            #expect(app.displayName == "Calculator" || app.displayName == "Calculator.app")
            #expect(app.kind?.hasPrefix("Application (") == true)
            #expect(app.isPackage && !app.isPlainFile && !app.canWrite && !app.ownedByUser)
            #expect(app.version != nil)
            #expect(InfoWindowController.generalLines(app).map(\.caption) == ["Kind", "Size", "Where", "Created", "Modified", "Version"])

            let disk = InfoReader.read(URL(fileURLWithPath: "/"))
            #expect(disk.isVolume)
            #expect(disk.volume.map(\.caption) == ["Format", "Capacity", "Available", "Used"])
            #expect(InfoWindowController.generalLines(disk).map(\.caption) == ["Kind", "Created", "Modified", "Version", "Format", "Capacity", "Available", "Used"])

            // The size's line, as Finder writes it.
            var details = InfoDetails()
            details.size = 2_338_064
            details.sizeOnDisk = 1_100_000
            #expect(InfoWindowController.sizeLine(details) == "2,338,064 bytes (1.1 MB on disk)")
            details.isDirectory = true
            details.itemCount = 373
            #expect(InfoWindowController.sizeLine(details) == "2,338,064 bytes (1.1 MB on disk) for 373 items")
            details.isPackage = true
            #expect(InfoWindowController.sizeLine(details) == "2,338,064 bytes (1.1 MB on disk)")
            details.size = nil
            #expect(InfoWindowController.sizeLine(details) == "Calculating…")
            #expect(InfoReader.bytes(1) == "1 byte")
        }
    }
}
