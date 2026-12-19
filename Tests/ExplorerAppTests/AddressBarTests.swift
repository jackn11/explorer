import AppKit
import ExplorerCore
import ExplorerSystem
import Synchronization
import Testing
@testable import ExplorerApp

/// The address bar, driven in windows that can never be seen (see Support/HiddenWindows.swift): keys are
/// sent straight to the window, the suggestion list is a child window that follows it.
extension UITests {
    @Suite struct AddressBarTests {
        // MARK: Fixture

        /// A throwaway folder: "A Folder/sub", "another", ".hidden", "b.txt", "Tool.app".
        private final class Folder {
            let root: String

            init() throws {
                let fm = FileManager.default
                let made = (NSTemporaryDirectory() as NSString).appendingPathComponent("explorer-tests-\(UUID().uuidString)")
                for dir in ["A Folder/sub", "another", ".hidden", "Tool.app/Contents"] {
                    try fm.createDirectory(atPath: (made as NSString).appendingPathComponent(dir), withIntermediateDirectories: true)
                }
                fm.createFile(atPath: made + "/b.txt", contents: Data())
                fm.createFile(atPath: made + "/Tool.app/Contents/Info.plist", contents: Data())
                root = URL(fileURLWithPath: made).standardized.path
            }

            deinit { try? FileManager.default.removeItem(atPath: root) }
        }

        private final class Spy: AddressBarDelegate {
            var committed: [Paths.Destination] = []
            var places: [NamedPlace] = []
            var servers: [URL] = []
            var cancels = 0
            func addressBar(_ addressBar: AddressBarController, didCommit destination: Paths.Destination) { committed.append(destination) }
            func addressBar(_ addressBar: AddressBarController, didCommitPlace place: NamedPlace) { places.append(place) }
            func addressBar(_ addressBar: AddressBarController, didCommitServer url: URL) { servers.append(url) }
            func addressBarDidCancel(_ addressBar: AddressBarController) { cancels += 1 }
        }

        private struct Rig {
            let window: ExplorerWindow
            let bar: AddressBarController
            let spy: Spy
            let sounds: Counter
            /// Where the keyboard is when the bar is not being edited (the file view, in the app).
            let files: KeyboardHolder
        }

        private final class Counter: UserFeedback {
            var count = 0
            func errorSound() { count += 1 }
        }

        private func makeRig(showing content: AddressBarController.Content, _ placement: HiddenPlacement = .offDisplay) throws -> Rig {
            let window = ExplorerWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 120),
                                        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            let sounds = Counter()
            let bar = AddressBarController(feedback: sounds)
            let spy = Spy()
            bar.delegate = spy
            bar.content = content
            bar.view.frame = NSRect(x: 20, y: 70, width: 600, height: 28)
            window.contentView?.addSubview(bar.view)
            let files = KeyboardHolder(frame: NSRect(x: 20, y: 10, width: 600, height: 50))
            window.contentView?.addSubview(files)
            window.initialFirstResponder = files
            try HiddenWindows.show(window, placement)
            window.makeFirstResponder(files)
            return Rig(window: window, bar: bar, spy: spy, sounds: sounds, files: files)
        }

        private func waitUntil(_ timeout: TimeInterval = 3, _ condition: () -> Bool) async -> Bool {
            await HiddenWindows.waitUntil(timeout, condition)
        }

        private func editorText(_ rig: Rig) -> String? { rig.bar.field.currentEditor()?.string }

        private func returnKey(_ rig: Rig) { HiddenWindows.key("\r", keyCode: 36, in: rig.window) }
        private func tabKey(_ rig: Rig) { HiddenWindows.key("\t", keyCode: 48, in: rig.window) }
        private func escapeKey(_ rig: Rig) { HiddenWindows.key("\u{1b}", keyCode: 53, in: rig.window) }
        private func downKey(_ rig: Rig) {
            HiddenWindows.key(String(UnicodeScalar(NSDownArrowFunctionKey)!), keyCode: 125, modifiers: [.function, .numericPad], in: rig.window)
        }
        private func upKey(_ rig: Rig) {
            HiddenWindows.key(String(UnicodeScalar(NSUpArrowFunctionKey)!), keyCode: 126, modifiers: [.function, .numericPad], in: rig.window)
        }

        // MARK: Showing

        /// As the bar gets narrower a path loses whole folders from its start (".../Contents/Resources"),
        /// never letters, so the text stands still between two such steps.
        @Test func aPathTooLongForTheBarLosesWholeFoldersNotLetters() async throws {
            defer { HiddenWindows.closeAll() }
            let path = "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources"
            let rig = try makeRig(showing: .path(path))
            let field = rig.bar.field
            let font = try #require(field.font)
            var steps: [String] = []
            for width in stride(from: 600, through: 40, by: -3) {
                rig.bar.view.frame.size.width = CGFloat(width)
                rig.bar.view.layoutSubtreeIfNeeded()
                let shown = field.shownText
                // The field's value is the whole path at every width: that is what is copied and read out.
                #expect(field.stringValue == path)
                if shown != steps.last { steps.append(shown) }
                if shown != path {
                    #expect(shown.hasPrefix("…/") && path.hasSuffix(String(shown.dropFirst())), "\(shown) at \(width)")
                    #expect((shown as NSString).size(withAttributes: [.font: font]).width <= field.bounds.width, "\(shown) at \(width)")
                }
                // Drawing at every width goes through the cell and its stand-in copy.
                if let image = rig.bar.view.bitmapImageRepForCachingDisplay(in: rig.bar.view.bounds) {
                    rig.bar.view.cacheDisplay(in: rig.bar.view.bounds, to: image)
                }
            }
            // Whole path; then one folder fewer at a time; at the end, too narrow even for the last name,
            // the whole path again for AppKit to cut at its start.
            #expect(steps == [
                path,
                "…/Library/CoreServices/CoreTypes.bundle/Contents/Resources",
                "…/CoreServices/CoreTypes.bundle/Contents/Resources",
                "…/CoreTypes.bundle/Contents/Resources",
                "…/Contents/Resources",
                "…/Resources",
                path,
            ])
            #expect(field.lineBreakMode == .byTruncatingHead)

            // Wider again: the folders come back. While it is edited the field has the whole path.
            rig.bar.view.frame.size.width = 330
            rig.bar.view.layoutSubtreeIfNeeded()
            #expect(field.shownText == "…/CoreTypes.bundle/Contents/Resources")
            rig.bar.beginEditing()
            #expect(await waitUntil { field.currentEditor() != nil })
            #expect(field.shownText == path)
            #expect(editorText(rig) == path)
            escapeKey(rig)
            #expect(await waitUntil { field.currentEditor() == nil })
            #expect(field.shownText == "…/CoreTypes.bundle/Contents/Resources")
            // A place that is not a folder is a name, shown as it is.
            rig.bar.content = .place("Recents")
            #expect(field.shownText == "Recents")
        }

        @Test func showsTheFullPathWhenIdle() async throws {
            defer { HiddenWindows.closeAll() }
            let folder = try Folder()
            let rig = try makeRig(showing: .path(folder.root + "/A Folder/"))
            #expect(rig.bar.field.stringValue == folder.root + "/A Folder")
            #expect(!rig.bar.isEditing)
            rig.bar.content = .path("/")
            #expect(rig.bar.field.stringValue == "/")
            rig.bar.content = .place("Recents")
            #expect(rig.bar.field.stringValue == "Recents")
        }

        // MARK: Selecting

        @Test func selectingPutsTheInsertionPointAtTheEndOfTheFullPath() async throws {
            defer { HiddenWindows.closeAll() }
            let folder = try Folder()
            let rig = try makeRig(showing: .path(folder.root))
            rig.bar.beginEditing()
            #expect(rig.bar.isEditing)
            #expect(editorText(rig) == folder.root)
            #expect(rig.bar.field.currentEditor()?.selectedRange == NSRange(location: (folder.root as NSString).length, length: 0))
        }

        @Test func aClickAnywhereInTheFieldAlsoPutsTheInsertionPointAtTheEnd() async throws {
            defer { HiddenWindows.closeAll() }
            let folder = try Folder()
            let rig = try makeRig(showing: .path(folder.root))
            #expect(!rig.bar.isEditing)
            // A click near the left end of the field: editing must still start at the end of the path.
            HiddenWindows.click(rig.bar.field, at: NSPoint(x: 12, y: rig.bar.field.bounds.midY))
            #expect(rig.bar.isEditing)
            #expect(editorText(rig) == folder.root)
            #expect(rig.bar.field.currentEditor()?.selectedRange == NSRange(location: (folder.root as NSString).length, length: 0))
        }

        /// A bar that draws its own capsule is 28 points tall; in a toolbar, whose capsule it is to fill, 36.
        @Test func theBarIsAsTallAsTheCapsuleAroundIt() async throws {
            let view = AddressBarView()
            #expect(view.drawsCapsule)
            #expect(view.intrinsicContentSize.height == 28)
            view.drawsCapsule = false
            #expect(view.intrinsicContentSize.height == 36)
        }

        /// The one item selected in a place that is not a folder (Recents, a search) is shown by its whole
        /// path, as a folder is, with its icon. Selected for editing, the bar holds that path, and Return goes
        /// to the item in its folder; the menu of the icon lists the folders that enclose it.
        @Test func theItemSelectedInAPlaceThatIsNoFolderIsShownByItsPath() async throws {
            defer { HiddenWindows.closeAll() }
            let folder = try Folder()
            let rig = try makeRig(showing: .place("Recents"))
            #expect(rig.bar.field.stringValue == "Recents")
            #expect(rig.bar.view.icon == nil)
            #expect(rig.bar.enclosingFoldersMenu() == nil)
            rig.bar.content = .item(folder.root + "/b.txt", isFolder: false)
            #expect(rig.bar.field.stringValue == folder.root + "/b.txt")
            #expect(rig.bar.field.textColor == .labelColor)
            #expect(rig.bar.view.icon != nil)
            #expect(rig.bar.view.proxyIcon.url == URL(fileURLWithPath: folder.root + "/b.txt", isDirectory: false))
            #expect(AddressBarController.Content.item(folder.root + "/b.txt", isFolder: false).shownPath == folder.root + "/b.txt")
            #expect(AddressBarController.Content.place("Recents").shownPath == nil)
            // The folders that enclose it, its own first, down to the top of the disk.
            let menu = try #require(rig.bar.enclosingFoldersMenu())
            let parts = (folder.root as NSString).pathComponents
            #expect(menu.items.map(\.title) == Array(parts.reversed()))
            #expect(menu.items.first?.representedObject as? String == folder.root)
            // Without this macOS 27 leaves the folders' icons out of the menu.
            if #available(macOS 27.0, *) { #expect(menu.items.allSatisfy { $0.image != nil && $0.preferredImageVisibility == .visible }) }
            // Selected for editing: the whole path, the insertion point at its end. Return: there.
            rig.bar.beginEditing()
            #expect(editorText(rig) == folder.root + "/b.txt")
            #expect(rig.bar.field.currentEditor()?.selectedRange == NSRange(location: ((folder.root + "/b.txt") as NSString).length, length: 0))
            returnKey(rig)
            #expect(await waitUntil { rig.spy.committed.count == 1 })
            #expect(rig.spy.committed.last == .item(folder: folder.root, item: folder.root + "/b.txt"))
            // A folder selected there: its path, and a folder's icon and address.
            rig.bar.content = .item(folder.root + "/another", isFolder: true)
            #expect(rig.bar.field.stringValue == folder.root + "/another")
            #expect(rig.bar.view.proxyIcon.url == URL(fileURLWithPath: folder.root + "/another", isDirectory: true))
            // Nothing selected again: the place's name, as before.
            rig.bar.content = .place("Recents")
            #expect(rig.bar.field.stringValue == "Recents")
            #expect(rig.bar.field.textColor == .secondaryLabelColor)
            #expect(rig.bar.view.icon == nil)
            rig.bar.beginEditing()
            #expect(editorText(rig) == "")
        }

        @Test func aPlaceThatIsNotAFolderStartsEmpty() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig(showing: .place("Recents"))
            rig.bar.beginEditing()
            #expect(rig.bar.isEditing)
            #expect(editorText(rig) == "")
        }

        // MARK: Suggestions

        @Test func typingListsTheMatchingEntriesFoldersFirst() async throws {
            defer { HiddenWindows.closeAll() }
            let folder = try Folder()
            let rig = try makeRig(showing: .path(folder.root))
            rig.bar.beginEditing()
            HiddenWindows.type("/", into: rig.window)
            #expect(await waitUntil { rig.bar.suggestions.map(\.name) == ["A Folder", "another", "b.txt", "Tool.app"] })
            HiddenWindows.type("a", into: rig.window)
            #expect(await waitUntil { rig.bar.suggestions.map(\.name) == ["A Folder", "another"] })
            #expect(rig.bar.panel.isVisible)
            #expect(rig.bar.panel.parent === rig.window)
            // The list sits under the bar, at least as wide as it.
            let bar = rig.window.convertToScreen(rig.bar.view.convert(rig.bar.view.bounds, to: nil))
            #expect(rig.bar.panel.frame.maxY <= bar.minY)
            #expect(rig.bar.panel.frame.minX == bar.minX)
            #expect(rig.bar.panel.frame.width >= bar.width)
            try HiddenWindows.checkNothingVisible()
        }

        @Test func tabTakesTheFirstSuggestionAndListsThatFolder() async throws {
            defer { HiddenWindows.closeAll() }
            let folder = try Folder()
            let rig = try makeRig(showing: .path(folder.root))
            rig.bar.beginEditing()
            HiddenWindows.type("/a", into: rig.window)
            #expect(await waitUntil { rig.bar.suggestions.count == 2 })
            tabKey(rig)
            #expect(editorText(rig) == folder.root + "/A Folder/")
            #expect(await waitUntil { rig.bar.suggestions.map(\.name) == ["sub"] })
            #expect(rig.bar.isEditing)
            #expect(rig.sounds.count == 0)
        }

        @Test func tabWithNothingToCompleteOnlyMakesTheErrorSound() async throws {
            defer { HiddenWindows.closeAll() }
            let folder = try Folder()
            let rig = try makeRig(showing: .path(folder.root))
            rig.bar.beginEditing()
            HiddenWindows.type("/zzz", into: rig.window)
            await HiddenWindows.settle(0.3)
            tabKey(rig)
            #expect(editorText(rig) == folder.root + "/zzz")
            #expect(rig.sounds.count == 1)
            #expect(rig.bar.isEditing)
        }

        @Test func downAndUpMoveTheHighlightAndReturnGoesThere() async throws {
            defer { HiddenWindows.closeAll() }
            let folder = try Folder()
            let rig = try makeRig(showing: .path(folder.root))
            rig.bar.beginEditing()
            HiddenWindows.type("/a", into: rig.window)
            #expect(await waitUntil { rig.bar.suggestions.count == 2 })
            #expect(rig.bar.panel.highlightedRow == nil)
            downKey(rig)
            #expect(rig.bar.panel.highlightedRow == 0)
            // VoiceOver is told what is highlighted (the list itself never has the keyboard).
            #expect(rig.bar.lastAnnouncement == "A Folder, folder, 1 of 2")
            downKey(rig)
            #expect(rig.bar.panel.highlightedRow == 1)
            #expect(rig.bar.lastAnnouncement == "another, folder, 2 of 2")
            downKey(rig)
            #expect(rig.bar.panel.highlightedRow == 1)
            upKey(rig)
            #expect(rig.bar.panel.highlightedRow == 0)
            downKey(rig)
            returnKey(rig)
            #expect(await waitUntil { !rig.spy.committed.isEmpty })
            #expect(rig.spy.committed == [.folder(folder.root + "/another")])
            #expect(!rig.bar.isEditing)
            #expect(!rig.bar.panel.isVisible)
        }

        // MARK: Return and Esc

        @Test func returnOpensATypedFolderAndSelectsATypedFile() async throws {
            defer { HiddenWindows.closeAll() }
            let folder = try Folder()
            let rig = try makeRig(showing: .path(folder.root))
            rig.bar.beginEditing()
            HiddenWindows.type("/another", into: rig.window)
            returnKey(rig)
            #expect(await waitUntil { rig.spy.committed.count == 1 })
            #expect(rig.spy.committed.last == .folder(folder.root + "/another"))

            rig.bar.beginEditing()
            HiddenWindows.type("/b.txt", into: rig.window)
            returnKey(rig)
            #expect(await waitUntil { rig.spy.committed.count == 2 })
            #expect(rig.spy.committed.last == .item(folder: folder.root, item: folder.root + "/b.txt"))

            // An app typed without a trailing slash is selected, not entered.
            rig.bar.beginEditing()
            HiddenWindows.type("/Tool.app", into: rig.window)
            returnKey(rig)
            #expect(await waitUntil { rig.spy.committed.count == 3 })
            #expect(rig.spy.committed.last == .item(folder: folder.root, item: folder.root + "/Tool.app"))
        }

        @Test func relativeHomeAndQuotedPathsWork() async throws {
            defer { HiddenWindows.closeAll() }
            let folder = try Folder()
            let rig = try makeRig(showing: .path(folder.root))
            rig.bar.beginEditing(replacingTextWith: "A Folder/sub")
            returnKey(rig)
            #expect(await waitUntil { rig.spy.committed.count == 1 })
            #expect(rig.spy.committed.last == .folder(folder.root + "/A Folder/sub"))

            rig.bar.beginEditing(replacingTextWith: "~")
            returnKey(rig)
            #expect(await waitUntil { rig.spy.committed.count == 2 })
            #expect(rig.spy.committed.last == .folder(NSHomeDirectory()))

            rig.bar.beginEditing(replacingTextWith: "\"\(folder.root)/A Folder\"")
            returnKey(rig)
            #expect(await waitUntil { rig.spy.committed.count == 3 })
            #expect(rig.spy.committed.last == .folder(folder.root + "/A Folder"))
        }

        @Test func returnOnAPathThatDoesNotExistStaysInTheFieldAndShowsTheError() async throws {
            defer { HiddenWindows.closeAll() }
            let folder = try Folder()
            let rig = try makeRig(showing: .path(folder.root))
            rig.bar.beginEditing()
            HiddenWindows.type("/nope", into: rig.window)
            returnKey(rig)
            #expect(await waitUntil { rig.bar.isShowingError })
            #expect(rig.bar.isEditing)
            #expect(editorText(rig) == folder.root + "/nope")
            #expect(rig.spy.committed.isEmpty)
            #expect(rig.sounds.count == 1)
            #expect(await waitUntil { !rig.bar.isShowingError })
        }

        // MARK: Places by name

        /// A place's name typed as a word goes there, as in Windows' address bar: "Downloads", "Recents",
        /// and Windows' own "Recycle Bin" for the Trash; case and spaces do not matter.
        @Test func aPlacesNameTypedAsAWordGoesThere() async throws {
            defer { HiddenWindows.closeAll() }
            let folder = try Folder()
            let rig = try makeRig(showing: .path(folder.root))
            for (typed, place) in [("recents", NamedPlace.recents), ("Recycle Bin", .trash), ("downloads", .downloads), ("iCloud", .iCloudDrive)] {
                rig.bar.beginEditing(replacingTextWith: typed)
                returnKey(rig)
                #expect(await waitUntil { rig.spy.places.last == place && !rig.bar.isEditing }, "\(typed)")
            }
            #expect(rig.spy.committed.isEmpty)
            #expect(rig.sounds.count == 0)
            // A folder of that name in the folder shown wins over the place.
            try FileManager.default.createDirectory(atPath: folder.root + "/Music", withIntermediateDirectories: false)
            rig.bar.beginEditing(replacingTextWith: "Music")
            returnKey(rig)
            #expect(await waitUntil { rig.spy.committed.count == 1 })
            #expect(rig.spy.committed.last == .folder(folder.root + "/Music"))
            #expect(rig.spy.places.count == 4)
            // A word that names nothing is an error, as a path that does not exist.
            rig.bar.beginEditing(replacingTextWith: "Nowhere")
            returnKey(rig)
            #expect(await waitUntil { rig.bar.isShowingError })
            #expect(rig.sounds.count == 1)
        }

        /// A server's address goes to Connect to Server, as in Finder's Go to Folder.
        @Test func aServersAddressConnectsToTheServer() async throws {
            defer { HiddenWindows.closeAll() }
            let folder = try Folder()
            let rig = try makeRig(showing: .path(folder.root))
            rig.bar.beginEditing(replacingTextWith: "smb://nas.local/Share")
            returnKey(rig)
            #expect(await waitUntil { rig.spy.servers.count == 1 })
            #expect(rig.spy.servers.first?.absoluteString == "smb://nas.local/Share")
            #expect(!rig.bar.isEditing && rig.spy.committed.isEmpty)
        }

        /// Typing part of a place's name offers it after what the folder shown holds; a place that is a
        /// folder is taken with Tab as its path, so its contents come next.
        @Test func partOfAPlacesNameOffersIt() async throws {
            defer { HiddenWindows.closeAll() }
            let folder = try Folder()
            let rig = try makeRig(showing: .path(folder.root))
            rig.bar.placeFolder = { place in place == .downloads ? URL(fileURLWithPath: folder.root + "/A Folder", isDirectory: true) : nil }
            rig.bar.beginEditing(replacingTextWith: "")
            HiddenWindows.type("a", into: rig.window)
            // The folder's own entries first, then Applications and AirDrop.
            #expect(await waitUntil { rig.bar.suggestions.map(\.name) == ["A Folder", "another", "Applications", "AirDrop"] })
            #expect(rig.bar.suggestions[3].completion == "AirDrop")
            rig.bar.beginEditing(replacingTextWith: "Downl")
            #expect(await waitUntil { rig.bar.suggestions.map(\.name) == ["Downloads"] })
            tabKey(rig)
            #expect(await waitUntil { editorText(rig) == folder.root + "/A Folder/" })
            escapeKey(rig)
        }

        /// An empty field offers the folders opened last (Go > Recent Folders), as Windows' address bar
        /// lists its history.
        @Test func anEmptyFieldOffersTheFoldersOpenedLast() async throws {
            defer { HiddenWindows.closeAll() }
            let folder = try Folder()
            let rig = try makeRig(showing: .place("Recents"))
            rig.bar.recentFolders = { [URL(fileURLWithPath: folder.root + "/another"), URL(fileURLWithPath: folder.root)] }
            rig.bar.beginEditing()
            #expect(editorText(rig) == "")
            // Nothing pops up by itself; Down opens the list.
            await HiddenWindows.settle(0.2)
            #expect(rig.bar.suggestions.isEmpty)
            downKey(rig)
            #expect(await waitUntil { rig.bar.suggestions.map(\.name) == [folder.root + "/another", folder.root] })
            downKey(rig)
            returnKey(rig)
            #expect(await waitUntil { rig.spy.committed.count == 1 })
            #expect(rig.spy.committed.last == .folder(folder.root + "/another"))
        }

        @Test func escapeClosesTheListFirstThenGivesUp() async throws {
            defer { HiddenWindows.closeAll() }
            let folder = try Folder()
            let rig = try makeRig(showing: .path(folder.root))
            rig.bar.beginEditing()
            HiddenWindows.type("/a", into: rig.window)
            #expect(await waitUntil { rig.bar.panel.isVisible })
            escapeKey(rig)
            #expect(rig.bar.suggestions.isEmpty)
            #expect(!rig.bar.panel.isVisible)
            #expect(rig.bar.isEditing)
            #expect(rig.spy.cancels == 0)
            escapeKey(rig)
            #expect(!rig.bar.isEditing)
            #expect(rig.spy.cancels == 1)
            #expect(rig.bar.field.stringValue == folder.root)
            #expect(rig.spy.committed.isEmpty)
        }

        // MARK: Look

        /// What the bar's view paints itself (not its icon or its text), as pixels.
        private func ownDrawing(of view: AddressBarView) throws -> (painted: Int, red: Int, blue: Int) {
            let width = Int(view.bounds.width), height = Int(view.bounds.height)
            let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            view.draw(view.bounds)
            NSGraphicsContext.restoreGraphicsState()
            var painted = 0, red = 0, blue = 0
            for y in 0..<height {
                for x in 0..<width {
                    guard let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.05 else { continue }
                    painted += 1
                    if color.redComponent > color.blueComponent * 1.5 { red += 1 }
                    if color.blueComponent > color.redComponent * 1.5 { blue += 1 }
                }
            }
            return (painted, red, blue)
        }

        /// The bar draws no accent-coloured ring while it has the keyboard.
        @Test func noRingIsDrawnForHavingTheKeyboardOnlyTheRedOneForAPathThatDoesNotExist() throws {
            let view = AddressBarView(frame: NSRect(x: 0, y: 0, width: 300, height: 28))
            view.appearance = NSAppearance(named: .darkAqua)
            // In the toolbar the system draws the capsule; the bar itself then paints nothing at rest,
            // and nothing while it is being edited either.
            view.drawsCapsule = false
            #expect(try ownDrawing(of: view).painted == 0)
            view.isEditing = true
            #expect(try ownDrawing(of: view).painted == 0)
            // A typed path that does not exist: the red ring, for a moment.
            view.showsError = true
            let error = try ownDrawing(of: view)
            #expect(error.red > 100)
            #expect(error.blue == 0)

            // Outside a toolbar the bar draws its own capsule; editing adds nothing blue to it.
            view.showsError = false
            view.drawsCapsule = true
            let editing = try ownDrawing(of: view)
            view.isEditing = false
            let idle = try ownDrawing(of: view)
            #expect(editing.painted == idle.painted)
            #expect(editing.blue == 0)
        }

        /// Hands out a bitmap for the paths it knows and records every request. Reads nothing.
        private nonisolated final class CountingPathIcons: FileIconLoading, Sendable {
            private let requests = Mutex<[String]>([])
            let known: Set<String>

            init(known: Set<String>) { self.known = known }

            func icon(forFileAt url: URL, pixelSize: Int, dark: Bool) async -> CGImage? {
                requests.withLock { $0.append(url.path) }
                guard known.contains(url.path) else { return nil }
                return CGContext(data: nil, width: pixelSize, height: pixelSize, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
            }

            func count(of path: String) -> Int { requests.withLock { $0.filter { $0 == path }.count } }
        }

        /// The bar read each folder's icon from the disk on the main thread, at every change of place and
        /// for every suggestion at every key typed (found by reading, 2026-11-25): a folder on a server
        /// that has stopped answering would have held up the window. The plain folder shows at once and
        /// the folder's own icon when it has been read elsewhere; an icon read once is kept.
        @Test func theFoldersOwnIconIsReadOffTheMainThreadAndKept() async throws {
            let loader = CountingPathIcons(known: ["/fixtures/special"])
            let icons = PathIcons(loader: loader)
            let bar = AddressBarController(feedback: Counter(), icons: icons)
            bar.content = .path("/fixtures/special")
            // At once: an icon is there, the plain folder, and nothing has been waited for.
            let plain = try #require(bar.view.icon)
            #expect(!icons.hasOwnIcon(for: "/fixtures/special"))
            await bar.iconLoad?.value
            let own = try #require(bar.view.icon)
            #expect(own !== plain)
            #expect(own.size == NSSize(width: 16, height: 16))
            #expect(icons.hasOwnIcon(for: "/fixtures/special"))
            // A folder without an icon of its own keeps the plain one.
            bar.content = .path("/fixtures/plain")
            await bar.iconLoad?.value
            #expect(bar.view.icon != nil)
            #expect(bar.view.icon !== own)
            // Back: its own icon at once, and nothing is read again.
            bar.content = .path("/fixtures/special")
            #expect(bar.view.icon === own)
            #expect(bar.iconLoad == nil)
            #expect(loader.count(of: "/fixtures/special") == 1)
            // An icon that arrives after the place has changed is not put on the other place.
            let late = PathIcons(loader: CountingPathIcons(known: ["/fixtures/slow"]))
            let other = AddressBarController(feedback: Counter(), icons: late)
            other.content = .path("/fixtures/slow")
            let pending = other.iconLoad
            other.content = .place("Recents")
            await pending?.value
            #expect(other.view.icon == nil)
            // A place that is not a folder has none.
            bar.content = .place("Recents")
            #expect(bar.view.icon == nil)
            #expect(bar.iconLoad == nil)
        }

        @Test func theTextStartsClearOfTheRoundEndWithAndWithoutAnIcon() async throws {
            defer { HiddenWindows.closeAll() }
            // A place that is not a folder has no icon: the text starts 14 points in (half the bar's
            // height, where the round end has become straight).
            let place = try makeRig(showing: .place("Recents"))
            place.window.contentView?.layoutSubtreeIfNeeded()
            let barView = place.bar.view
            #expect(barView.icon == nil)
            // The field is two points wider on each side than its text.
            let textStart = barView.convert(place.bar.field.bounds, from: place.bar.field).minX + place.bar.field.alignmentRectInsets.left
            #expect(textStart == AddressBarView.textInset)
            #expect(AddressBarView.textInset >= barView.bounds.height / 2)
            // The same while it is being edited (the field is empty then, showing "Type a path").
            place.bar.beginEditing()
            #expect(place.bar.isEditing)
            place.window.contentView?.layoutSubtreeIfNeeded()
            #expect(barView.convert(place.bar.field.bounds, from: place.bar.field).minX + place.bar.field.alignmentRectInsets.left == AddressBarView.textInset)

            // A folder: the icon first, then the text.
            let folder = try Folder()
            let path = try makeRig(showing: .path(folder.root))
            path.window.contentView?.layoutSubtreeIfNeeded()
            let pathView = path.bar.view
            #expect(pathView.icon != nil)
            #expect(pathView.proxyIcon.frame.minX == AddressBarView.iconInset)
            let afterIcon = pathView.convert(path.bar.field.bounds, from: path.bar.field).minX + path.bar.field.alignmentRectInsets.left
            #expect(afterIcon == AddressBarView.iconInset + 16 + AddressBarView.iconGap)
            // The text ends short of the right edge as well.
            let fieldEnd = pathView.convert(path.bar.field.bounds, from: path.bar.field).maxX - path.bar.field.alignmentRectInsets.right
            #expect(fieldEnd == pathView.bounds.maxX - AddressBarView.trailingInset)
        }

        // MARK: Pictures

        @Test(.enabled(if: HiddenWindows.picturesPossible)) func pictureOfTheBarAndItsSuggestions() async throws {
            defer { HiddenWindows.closeAll() }
            let folder = try Folder()
            let rig = try makeRig(showing: .path(folder.root), .belowDesktop)
            try HiddenWindows.saveSnapshot(rig.window, named: "address-bar-idle")
            rig.bar.beginEditing()
            HiddenWindows.type("/", into: rig.window)
            #expect(await waitUntil { rig.bar.panel.isVisible })
            downKey(rig)
            try HiddenWindows.checkNothingVisible()
            try HiddenWindows.saveSnapshot(rig.window, named: "address-bar-editing")
            try HiddenWindows.saveSnapshot(rig.bar.panel, named: "address-bar-suggestions")
        }
    }
}
