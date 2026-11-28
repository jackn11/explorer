import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

/// The preview pane in a window that can never be seen, on files made in a scratch folder. The real
/// Quick Look preview view is used (it lives inside our hidden window), except where calls are counted.
extension UITests {
    @Suite struct PreviewTests {
        /// Counts what the preview does with its preview view.
        private final class RecordingSurface: PreviewSurface {
            let view = NSView()
            private(set) var itemsSet: [URL?] = []
            private(set) var closeCount = 0

            var item: URL? {
                didSet { itemsSet.append(item) }
            }

            private(set) var refreshCount = 0
            func refresh() { refreshCount += 1 }
            func close() { closeCount += 1 }
        }

        /// Answers when the test says so, to show that a late answer for an earlier selection is dropped.
        private nonisolated final class HeldReader: PreviewDetailsReading, @unchecked Sendable {
            // `@unchecked Sendable`: `waiting` is read and written under `lock`.
            private let lock = NSLock()
            private var waiting: [String: CheckedContinuation<PreviewDetails, Never>] = [:]

            func details(of url: URL) async -> PreviewDetails {
                await withCheckedContinuation { continuation in
                    lock.withLock { waiting[url.lastPathComponent] = continuation }
                }
            }

            func totalSize(ofFilesAmong urls: [URL]) async -> Int64? { nil }

            var asked: [String] { lock.withLock { waiting.keys.sorted() } }

            func answer(_ name: String, _ details: PreviewDetails) {
                lock.withLock { waiting.removeValue(forKey: name) }?.resume(returning: details)
            }
        }

        private struct Rig {
            let world: TestWorld
            let preview: PreviewViewController
            let window: ExplorerWindow
        }

        private func makeRig(_ preview: (TestWorld) -> PreviewViewController = { PreviewViewController(services: $0.services) }) throws -> Rig {
            let world = TestWorld()
            let preview = preview(world)
            let window = try hostOffDisplay(preview, size: NSSize(width: 260, height: 480))
            return Rig(world: world, preview: preview, window: window)
        }

        /// An item as a listing would hand it over: the name and what the test says it knows.
        private func item(_ url: URL, isDirectory: Bool = false, size: Int64? = nil, kind: String? = nil, tags: [String] = []) -> FileItem {
            FileItem(url: url, name: url.lastPathComponent, displayName: url.lastPathComponent, isDirectory: isDirectory,
                     size: size, kind: kind, tags: tags)
        }

        private func values(_ url: URL) throws -> URLResourceValues {
            try url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .localizedTypeDescriptionKey, .fileSizeKey])
        }

        /// What Spotlight says about when the file was last opened, asked through the system's `mdls` tool.
        private func lastUsedDate(of url: URL) throws -> Date? {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/mdls")
            process.arguments = ["-raw", "-name", "kMDItemLastUsedDate", url.path]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = Pipe()
            try process.run()
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
            return formatter.date(from: text.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        private func ownWindows() -> Int {
            let pid = ProcessInfo.processInfo.processIdentifier
            return HiddenWindows.serverWindows().filter { $0.pid == pid }.count
        }

        // MARK: One item

        @Test func aTextFileShowsItsPreviewAndItsDetails() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let file = try scratch.file("note.txt", Data("twelve bytes".utf8))
            try (file as NSURL).setResourceValue(["Red", "Zeta"], forKey: .tagNamesKey)
            let rig = try makeRig()
            let windows = ownWindows()

            // The listing knew only the name: everything else is read from the disk.
            rig.preview.show([item(file)])
            #expect(rig.preview.mode == .single(file))
            #expect(rig.preview.nameText == "note.txt")
            #expect(rig.preview.previewedURL == file)
            #expect(rig.preview.showsDetails)
            #expect(!rig.preview.showsEmptyState && !rig.preview.showsSummary)

            await rig.preview.waitForDetails()
            let onDisk = try values(file)
            let kind = try #require(onDisk.localizedTypeDescription)
            #expect(rig.preview.kindText == "\(kind) - 12 bytes")
            #expect(rig.preview.createdText == PreviewViewController.dateText(onDisk.creationDate))
            #expect(rig.preview.modifiedText == PreviewViewController.dateText(onDisk.contentModificationDate))
            #expect(rig.preview.createdText != PreviewViewController.unknown)
            // The date last opened is Spotlight's to say; `mdls` asks it by another route.
            #expect(rig.preview.lastOpenedText == PreviewViewController.dateText(try lastUsedDate(of: file)))
            // Its tags, each with the colour Finder's tag list gives the name.
            #expect(rig.preview.shownTags.map(\.name) == ["Red", "Zeta"])
            #expect(rig.preview.shownTags.map(\.labelNumber) == [6, 0])

            // The preview view sits inside our window: no other window came up for it.
            await HiddenWindows.settle(0.3)
            #expect(ownWindows() == windows)
            try HiddenWindows.checkNothingVisible()
        }

        @Test func aPictureShowsItsPreviewAndItsDetails() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let png = try SystemIconsTests.drawPNG(width: 120, height: 80)
            let file = try scratch.file("picture.png", png)
            let rig = try makeRig()

            // The listing knew kind and size already; they show at once, before anything is read.
            rig.preview.show([item(file, size: 1, kind: "Picture")])
            #expect(rig.preview.kindText == "Picture - 1 byte")
            #expect(rig.preview.previewedURL == file)
            #expect(rig.preview.createdText == PreviewViewController.unknown)

            await rig.preview.waitForDetails()
            let onDisk = try values(file)
            let kind = try #require(onDisk.localizedTypeDescription)
            #expect(rig.preview.kindText == "\(kind) - \(PreviewViewController.sizeText(Int64(png.count)))")
            #expect(rig.preview.createdText == PreviewViewController.dateText(onDisk.creationDate))
            #expect(rig.preview.modifiedText == PreviewViewController.dateText(onDisk.contentModificationDate))
            #expect(rig.preview.shownTags.isEmpty)
            #expect(rig.preview.nameText == "picture.png")
            await HiddenWindows.settle(0.3)
            try HiddenWindows.checkNothingVisible()
        }

        @Test func aFolderShowsItsKindWithoutASize() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let folder = try scratch.folder("Papers")
            let rig = try makeRig()
            rig.preview.show([item(folder, isDirectory: true)])
            await rig.preview.waitForDetails()
            #expect(rig.preview.kindText == (try values(folder).localizedTypeDescription))
            #expect(rig.preview.nameText == "Papers")
        }

        @Test func aFileThatIsOnlyInTheCloudIsNotHandedToThePreviewView() async throws {
            defer { HiddenWindows.closeAll() }
            let surface = RecordingSurface()
            let rig = try makeRig { PreviewViewController(services: $0.services, reader: FilePreviewDetails(), makeSurface: { surface }) }
            var remote = item(URL(fileURLWithPath: "/tmp/explorer-fixture/remote.mov"), size: 2_000_000_000, kind: "Movie")
            remote.cloud = CloudState(download: .notDownloaded)
            var local = item(URL(fileURLWithPath: "/tmp/explorer-fixture/local.mov"), kind: "Movie")
            local.cloud = CloudState(download: .current)

            // Previewing would read the file, and reading it would fetch it: its icon stands in instead.
            rig.preview.show([remote])
            #expect(rig.preview.mode == .single(remote.url))
            #expect(surface.itemsSet.isEmpty)
            #expect(rig.preview.showsPlaceholderIcon)
            #expect(rig.preview.nameText == "remote.mov")
            #expect(rig.preview.kindText == "Movie - \(PreviewViewController.sizeText(2_000_000_000))")
            #expect(rig.world.icons.typeIconRequests == 1)

            rig.preview.show([local])
            #expect(surface.itemsSet == [local.url])
            #expect(!rig.preview.showsPlaceholderIcon)
            #expect(!surface.view.isHidden)
            rig.preview.show([remote])
            #expect(surface.itemsSet == [local.url, nil])
            #expect(surface.view.isHidden)
            #expect(rig.preview.showsPlaceholderIcon)
        }

        /// A file that is only in iCloud shows the picture the system keeps of it (the one its row shows),
        /// filling the preview's box; its kind's icon stands there until the picture has been read.
        @Test func aFileOnlyInTheCloudShowsThePictureTheSystemKeepsOfIt() async throws {
            defer { HiddenWindows.closeAll() }
            let surface = RecordingSurface()
            let rig = try makeRig { PreviewViewController(services: $0.services, reader: FilePreviewDetails(), makeSurface: { surface }) }
            let url = URL(fileURLWithPath: "/tmp/explorer-fixture/scan.pdf")
            var remote = item(url, size: 3_000_000, kind: "PDF document")
            remote.cloud = CloudState(download: .notDownloaded)
            let picture = NSImage(size: NSSize(width: 300, height: 400))
            rig.world.icons.thumbnails[url] = picture
            rig.preview.show([remote])
            #expect(rig.preview.showsPlaceholderIcon)
            #expect(await HiddenWindows.waitUntil(3) { rig.preview.placeholderImage === picture })
            #expect(rig.world.icons.thumbnailRequests == [url])
            // The file itself was never handed to the preview view (that would fetch it).
            #expect(surface.itemsSet.isEmpty)
            // A file with no picture keeps its kind's icon.
            var other = item(URL(fileURLWithPath: "/tmp/explorer-fixture/other.bin"), kind: "Document")
            other.cloud = CloudState(download: .notDownloaded)
            rig.preview.show([other])
            await HiddenWindows.settle(0.2)
            #expect(rig.preview.placeholderImage === rig.world.icons.blank)
        }

        // MARK: Finder's layout

        /// Finder's gallery pane: "_AppIntents_App-" over "Kit.framework" (2026-11-26). Names with spaces
        /// still break at a space. (Skipped where the system has no hyphenation for the Mac's language.)
        @Test(.enabled(if: CFStringIsHyphenationAvailableForLocale(Locale.current as CFLocale)))
        func aLongOneWordNameIsBrokenWithAHyphenAsFindersIs() {
            let (first, rest) = PreviewContentView.twoLines(of: "_AppIntents_AppKit.framework", width: 170)
            #expect(first == "_AppIntents_App-")
            #expect(rest == "Kit.framework")
            let spaced = PreviewContentView.twoLines(of: "A very long name that does not fit on one line", width: 170)
            #expect(!spaced.first.hasSuffix("-"))
        }

        /// The picture's box against the numbers read from a Finder window at each size (2026-11-25): the
        /// pane's height and its content's width, and the room the box takes (the name stands 26 under it).
        @Test func thePicturesBoxFollowsFindersNumbers() {
            let measured: [(pane: CGFloat, width: CGFloat, box: CGFloat)] = [
                (252, 440, 188), (300, 440, 188), (300, 279, 188), (420, 440, 191.5), (520, 440, 239.5), (520, 219, 239.5),
                (700, 440, 326), (700, 339, 326), (700, 279, 326), (700, 219, 288.5), (1000, 440, 470), (1000, 399, 470),
                (1000, 339, 438.5), (1000, 279, 363.5), (1000, 219, 288.5), (1000, 540, 470), (1000, 560, 470), (1050, 560, 494),
                (1050, 219, 288.5),
            ]
            for size in measured {
                #expect(PreviewMetrics.boxHeight(paneHeight: size.pane, contentWidth: size.width, scale: 2) == size.box, "pane \(size.pane), width \(size.width)")
            }
            // What the column shows is 21 points narrower than the column, never wider than 560, and in the
            // middle of a wider column.
            #expect(PreviewMetrics.content(in: 461) == (10, 440))
            #expect(PreviewMetrics.content(in: 240) == (10, 219))
            #expect(PreviewMetrics.content(in: 561) == (10, 540))
            #expect(PreviewMetrics.content(in: 761) == (100, 560))
        }

        /// Where a part of the preview stands in its pane, measured from the pane's top left as Finder's
        /// window was read.
        private func place(_ part: NSView, in preview: PreviewViewController) -> NSRect {
            let frame = part.convert(part.bounds, to: preview.view)
            return NSRect(x: frame.minX, y: preview.view.bounds.height - frame.maxY, width: frame.width, height: frame.height)
        }

        /// Every label that is set by frame is wide enough for its words: the headings "Information" and
        /// "Tags", the captions of the lines, the toggle's words and the words under the actions. (In an
        /// earlier version the headings were as wide as their words alone, without the room a label keeps at its sides,
        /// and the last letter of each was cut at its edge: seen in the pictures compared with Finder's.)
        @Test func noLabelIsNarrowerThanItsWordsNeed() async throws {
            defer { HiddenWindows.closeAll() }
            let reader = HeldReader()
            let world = TestWorld()
            let preview = PreviewViewController(services: world.services, reader: reader, makeSurface: { RecordingSurface() })
            let window = try hostOffDisplay(preview, size: NSSize(width: 461, height: 700))
            var file = item(URL(fileURLWithPath: "/tmp/explorer-fixture/Report.pdf"), size: 3610, kind: "PDF document")
            file.contentType = .pdf
            preview.show([file])
            #expect(await HiddenWindows.waitUntil { reader.asked == ["Report.pdf"] })
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            let captions = ["Keywords", "Title", "Authors", "Description", "Version", "Pages", "Resolution", "Security", "Content Creator",
                            "Encoding software", "Color profile", "F number", "Credit", "Focal length", "Where from"]
            let full: [PreviewDetails.Line] = captions.map { .init(caption: $0, text: "x") }
            reader.answer("Report.pdf", PreviewDetails(kind: "PDF document", size: 3610, created: date, modified: date, tags: [], brief: [], full: full))
            await preview.waitForDetails()
            preview.showMoreButton.performClick(nil)
            let content = preview.content
            /// What a label's cell asks for: its words and the room at their sides.
            func needed(_ label: NSTextField) -> CGFloat { label.cell?.cellSize.width ?? .infinity }
            for width in [461.0, 240.0, 900.0] {
                window.setContentSize(NSSize(width: width, height: 700))
                window.layoutIfNeeded()
                #expect(content.informationLabel.frame.width >= needed(content.informationLabel), "Information at \(width)")
                #expect(content.tagsLabel.frame.width >= needed(content.tagsLabel), "Tags at \(width)")
                #expect(content.toggleLabel.frame.width >= needed(content.toggleLabel), "the toggle at \(width)")
                #expect(content.rows.count == captions.count + 2)
                for row in content.rows {
                    #expect(row.captionLabel.frame.width >= needed(row.captionLabel), "\(row.captionLabel.stringValue) at \(width)")
                    // The caption still ends before the value starts.
                    #expect(row.captionLabel.frame.maxX <= row.valueLabel.frame.minX, "\(row.captionLabel.stringValue) at \(width)")
                }
                #expect(!preview.actionsBar.buttons.isEmpty)
                for button in preview.actionsBar.buttons {
                    #expect(button.label.frame.width >= needed(button.label), "\(button.title) at \(width)")
                }
            }
        }

        /// A name too long for one line, where Finder puts it (measured on Finder's pixels, 2026-11-26): the
        /// lines 21.5 apart, the last half a point higher than a name on one line; cut on its second line in
        /// View > Show Preview Options: the lines of the kind previewed are offered; one that is switched
        /// off is left out of the Information of every file of that kind, stays on offer, and comes back
        /// when it is switched on again.
        @Test func aLineSwitchedOffInPreviewOptionsIsLeftOutForItsKindOfFile() async throws {
            defer { HiddenWindows.closeAll() }
            let reader = HeldReader()
            let world = TestWorld()
            let preview = PreviewViewController(services: world.services, reader: reader, makeSurface: { RecordingSurface() })
            _ = try hostOffDisplay(preview, size: NSSize(width: 461, height: 700))
            var file = item(URL(fileURLWithPath: "/tmp/explorer-fixture/Report.pdf"), size: 3610, kind: "PDF document")
            file.contentType = .pdf
            #expect(preview.previewOptions?.kind == nil)
            preview.show([file])
            #expect(await HiddenWindows.waitUntil { reader.asked == ["Report.pdf"] })
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            let full: [PreviewDetails.Line] = ["Title", "Authors", "Pages"].map { .init(caption: $0, text: "x") }
            reader.answer("Report.pdf", PreviewDetails(kind: "PDF document", size: 3610, created: date, modified: date, tags: [], brief: [full[2]], full: full))
            await preview.waitForDetails()
            #expect(preview.previewOptions?.kind == "PDF document")
            #expect(preview.previewOptions?.captions == ["Title", "Authors", "Pages"])
            preview.showMoreButton.performClick(nil)
            #expect(preview.informationCaptions.suffix(3) == ["Title", "Authors", "Pages"])
            world.settings.update { $0.previewHiddenLines["PDF document"] = ["Authors", "Pages"] }
            #expect(preview.informationCaptions.contains("Title"))
            #expect(!preview.informationCaptions.contains("Authors") && !preview.informationCaptions.contains("Pages"))
            // Still on offer, to be switched on again.
            #expect(preview.previewOptions?.captions == ["Title", "Authors", "Pages"])
            // Another kind's choices do not count here.
            world.settings.update { $0.previewHiddenLines = ["PNG image": ["Title"]] }
            #expect(preview.informationCaptions.suffix(3) == ["Title", "Authors", "Pages"])
            // Nothing selected: nothing to choose for.
            preview.show([])
            #expect(preview.previewOptions?.kind == nil)
        }

        /// a narrow column, 2 points higher still. The first line holds the words Finder's does.
        @Test func aLongNameTakesTwoLinesWhereFindersDo() async throws {
            defer { HiddenWindows.closeAll() }
            let reader = HeldReader()
            let world = TestWorld()
            let preview = PreviewViewController(services: world.services, reader: reader, makeSurface: { RecordingSurface() })
            let window = try hostOffDisplay(preview, size: NSSize(width: 461, height: 700))
            let name = "A very long name that does not fit on one line of the preview column, second version (final).txt"
            preview.show([item(URL(fileURLWithPath: "/tmp/explorer-fixture/" + name), size: 4, kind: "Plain Text Document")])
            #expect(await HiddenWindows.waitUntil { reader.asked == [name] })
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            reader.answer(name, PreviewDetails(kind: "Plain Text Document", size: 4, created: date, modified: date, tags: [], brief: [], full: []))
            await preview.waitForDetails()
            window.layoutIfNeeded()
            let content = preview.content
            #expect(!content.nameFirstLine.isHidden)
            #expect(content.nameFirstLine.stringValue == "A very long name that does not fit on one line of the preview")
            #expect(content.nameLabel.stringValue == "column, second version (final).txt")
            // (A name on one line stands at 363 in this column: `theColumnIsSetOutToFindersNumbers`.)
            #expect(place(content.nameLabel, in: preview).minY == 362.5)
            #expect(place(content.nameFirstLine, in: preview).minY == 341)
            // A narrow column: cut on its second line (a name on one line stands at 325.5 there).
            window.setContentSize(NSSize(width: 240, height: 700))
            window.layoutIfNeeded()
            #expect(place(content.nameLabel, in: preview).minY == 323)
            #expect(place(content.nameFirstLine, in: preview).minY == 301.5)
            // (Cut as Finder cuts it, the letters squeezed a little first.)
            #expect(content.nameLabel.allowsDefaultTighteningForTruncation)
        }

        /// The whole column against Finder's numbers for the made-up PDF in a column 461 points wide and
        /// 700 high: the box, the name 26 under it, kind, "Information", the lines 23 apart, "Tags", and
        /// the actions in the middle of slots 76 wide, 15 under the top of their row of 70.
        @Test func theColumnIsSetOutToFindersNumbers() async throws {
            defer { HiddenWindows.closeAll() }
            let reader = HeldReader()
            let world = TestWorld()
            let preview = PreviewViewController(services: world.services, reader: reader, makeSurface: { RecordingSurface() })
            let window = try hostOffDisplay(preview, size: NSSize(width: 461, height: 700))
            var file = item(URL(fileURLWithPath: "/tmp/explorer-fixture/Report.pdf"), size: 3610, kind: "PDF document")
            file.contentType = .pdf
            preview.show([file])
            #expect(await HiddenWindows.waitUntil { reader.asked == ["Report.pdf"] })
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            let full: [PreviewDetails.Line] = ["Keywords", "Title", "Authors", "Description", "Version", "Pages", "Resolution", "Security",
                                              "Content Creator", "Encoding software"].map { .init(caption: $0, text: "x") }
            reader.answer("Report.pdf", PreviewDetails(kind: "PDF document", size: 3610, created: date, modified: date, tags: [], brief: [], full: full))
            await preview.waitForDetails()
            window.layoutIfNeeded()
            let content = preview.content
            func near(_ a: NSRect, _ b: NSRect) -> Bool {
                abs(a.minX - b.minX) < 0.01 && abs(a.minY - b.minY) < 0.01 && abs(a.width - b.width) < 0.01 && abs(a.height - b.height) < 0.01
            }
            // "Show More" offered: the two dates only. (Finder's window: the same numbers less the toolbar's 52.)
            #expect(near(place(content.box, in: preview), NSRect(x: 10, y: 10, width: 440, height: 326)))
            // (A label stands a point lower and a point further left than Finder's frame for it, so that its
            // words fall where Finder's do: see `PreviewContentView.arrange`.)
            #expect(place(content.nameLabel, in: preview).origin == NSPoint(x: 8, y: 363))
            #expect(place(content.kindLabel, in: preview).origin == NSPoint(x: 8, y: 385))
            #expect(place(content.informationLabel, in: preview).origin == NSPoint(x: 8, y: 409))
            #expect(place(content.toggleLabel, in: preview).maxX == 452)
            #expect(preview.informationCaptions == ["Created", "Modified"])
            #expect(near(place(content.rows[0], in: preview), NSRect(x: 10, y: 430, width: 440, height: 22)))
            #expect(near(place(content.rows[1], in: preview), NSRect(x: 10, y: 453, width: 440, height: 22)))
            #expect(place(content.tagsLabel, in: preview).minY == 487)
            #expect(near(place(content.tags, in: preview), NSRect(x: 10, y: 509, width: 440, height: 33)))
            // A PDF's actions: Markup and More…, as Finder's.
            #expect(preview.actionTitles == ["Markup", "More…"])
            #expect(near(place(preview.actionsBar.buttons[0], in: preview), NSRect(x: 169.5, y: 645, width: 46, height: 41)))
            #expect(near(place(preview.actionsBar.buttons[1], in: preview), NSRect(x: 247.5, y: 645, width: 42, height: 41)))
            // Everything fits: nothing to scroll, and no line over the actions.
            #expect(preview.contentHeight <= preview.visibleHeight)
            #expect(preview.actionsBar.line.isHidden)

            // "Show Less" offered: the system's whole list. The picture stays as it is and the column scrolls.
            #expect(preview.showMoreButton.title == "Show More")
            preview.showMoreButton.performClick(nil)
            window.layoutIfNeeded()
            #expect(preview.showMoreButton.title == "Show Less")
            #expect(preview.informationCaptions == ["Created", "Modified"] + full.map(\.caption))
            #expect(near(place(content.box, in: preview), NSRect(x: 10, y: 10, width: 440, height: 326)))
            #expect(near(place(content.rows[11], in: preview), NSRect(x: 10, y: 683, width: 440, height: 22)))
            #expect(place(content.tagsLabel, in: preview).minY == 716)
            #expect(preview.contentHeight > preview.visibleHeight)
            #expect(!preview.actionsBar.line.isHidden)
            preview.showMoreButton.performClick(nil)
            window.layoutIfNeeded()
            #expect(preview.informationCaptions == ["Created", "Modified"])

            // A narrow column: the box is as high as its width allows, the rest follows.
            window.setContentSize(NSSize(width: 240, height: 700))
            window.layoutIfNeeded()
            #expect(near(place(content.box, in: preview), NSRect(x: 10, y: 10, width: 219, height: 289)))
            #expect(place(content.nameLabel, in: preview).minY == 325.5)
            // A very wide one: what it shows is 560 wide, in the middle.
            window.setContentSize(NSSize(width: 761, height: 700))
            window.layoutIfNeeded()
            #expect(near(place(content.box, in: preview), NSRect(x: 100, y: 10, width: 560, height: 326)))
            #expect(near(place(preview.actionsBar.buttons[0], in: preview), NSRect(x: 319.5, y: 645, width: 46, height: 41)))
        }

        /// Nothing in the preview holds a window open: with the system's own preview of a PDF in it (which
        /// would like to be as high as a page), the window can still be made as low as Finder's lowest, and
        /// what no longer fits is scrolled to. (Seen in the app, 2026-11-25: the window could not be made
        /// lower than the preview liked.)
        @Test func aLowWindowScrollsThePreviewInsteadOfBeingHeldOpen() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let file = try scratch.file("Report.pdf", try Self.makePDF(pages: 2))
            let rig = try makeRig()
            rig.window.setContentSize(NSSize(width: 461, height: 700))
            var shown = item(file)
            shown.contentType = .pdf
            rig.preview.show([shown])
            await rig.preview.waitForDetails()
            await HiddenWindows.settle(0.5)
            rig.window.layoutIfNeeded()
            #expect(rig.preview.previewedURL == file)
            // What the pane asks of its window: the row of actions, and no more.
            #expect(rig.preview.view.fittingSize.height <= PreviewMetrics.barHeight + 1)
            rig.window.setContentSize(NSSize(width: 461, height: 252))
            rig.window.layoutIfNeeded()
            await HiddenWindows.settle(0.2)
            #expect(rig.window.contentLayoutRect.height == 252)
            #expect(rig.preview.view.frame.height == 252)
            // The picture keeps Finder's least height, and the rest is below the edge, to scroll to.
            #expect(rig.preview.previewBox.height == 188)
            #expect(rig.preview.contentHeight > rig.preview.visibleHeight)
            #expect(!rig.preview.actionsBar.line.isHidden)
            try HiddenWindows.checkNothingVisible()
        }

        /// A PDF of plain pages, made here.
        static func makePDF(pages: Int) throws -> Data {
            let data = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: 595, height: 842)
            let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
            let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
            for _ in 0..<pages {
                context.beginPDFPage(nil)
                context.setFillColor(CGColor(gray: 0.3, alpha: 1))
                context.fill(CGRect(x: 60, y: 700, width: 300, height: 8))
                context.endPDFPage()
            }
            context.closePDF()
            return data as Data
        }

        /// The lines are the ones the listing or the reader gives: the short list while "Show More" is
        /// offered, the full one while "Show Less" is; the toggle is there only when they differ; a line too
        /// long for its room goes on to further lines and the lines after it move down.
        @Test func showMoreAndShowLessSwitchBetweenTheTwoLists() async throws {
            defer { HiddenWindows.closeAll() }
            let reader = HeldReader()
            let world = TestWorld()
            let preview = PreviewViewController(services: world.services, reader: reader, makeSurface: { RecordingSurface() })
            let window = try hostOffDisplay(preview, size: NSSize(width: 240, height: 700))
            let photo = item(URL(fileURLWithPath: "/tmp/explorer-fixture/photo.png"), size: 618_000, kind: "PNG image")
            preview.show([photo])
            #expect(await HiddenWindows.waitUntil { reader.asked == ["photo.png"] })
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            let long = "Reference Writer Version 1.0 (Build 1A100) PDF Context"
            reader.answer("photo.png", PreviewDetails(
                kind: "PNG image", size: 618_000, created: date, modified: date, lastOpened: date, tags: [],
                brief: [.init(caption: "Dimensions", text: "1600\u{200A}×\u{200A}1200")],
                full: [.init(caption: "Content created", date: date), .init(caption: "Dimensions", text: "1600\u{200A}×\u{200A}1200"),
                       .init(caption: "Encoding software", text: long), .init(caption: "Color profile", text: "sRGB")]))
            await preview.waitForDetails()
            window.layoutIfNeeded()
            // The date last opened is a line of both lists (a reader that gives only the date gets it first).
            #expect(preview.informationCaptions == ["Created", "Modified", "Last opened", "Dimensions"])
            #expect(preview.informationValues.last == "1600\u{200A}×\u{200A}1200")
            #expect(preview.showMoreButton.title == "Show More" && !preview.showMoreButton.isHidden)
            preview.showMoreButton.performClick(nil)
            window.layoutIfNeeded()
            #expect(preview.informationCaptions == ["Created", "Modified", "Last opened", "Content created", "Dimensions", "Encoding software", "Color profile"])
            #expect(preview.showMoreButton.title == "Show Less")
            // The long value is on three lines, as in Finder's narrow column: its line is 50 high, not 22.
            let rows = preview.content.rows
            #expect(rows[5].frame.height == 50)
            #expect(rows[6].frame.minY == rows[5].frame.maxY + 1)
            #expect(rows[4].frame.height == 22)
            preview.showMoreButton.performClick(nil)
            #expect(preview.informationCaptions == ["Created", "Modified", "Last opened", "Dimensions"])

            // A file with nothing more to show has no toggle.
            let note = item(URL(fileURLWithPath: "/tmp/explorer-fixture/note.txt"), size: 12, kind: "Plain Text Document")
            preview.show([note])
            #expect(await HiddenWindows.waitUntil { reader.asked == ["note.txt"] })
            reader.answer("note.txt", PreviewDetails(kind: "Plain Text Document", size: 12, created: date, modified: date, tags: []))
            await preview.waitForDetails()
            #expect(preview.informationCaptions == ["Created", "Modified"])
            #expect(preview.showMoreButton.isHidden)
        }

        // MARK: The row of actions

        /// Finder's actions for each kind of file, in its order: the first two as buttons, the others
        /// under "More…", which always ends with "Customize…".
        @Test func theActionsAreFindersForEachKindOfFile() async throws {
            defer { HiddenWindows.closeAll() }
            let surface = RecordingSurface()
            let rig = try makeRig { PreviewViewController(services: $0.services, reader: FilePreviewDetails(), makeSurface: { surface }) }
            var picture = item(URL(fileURLWithPath: "/tmp/explorer-fixture/photo.jpg"), kind: "JPEG image")
            picture.contentType = .jpeg
            rig.preview.show([picture])
            #expect(rig.preview.actionTitles == ["Rotate Left", "Markup", "More…"])
            #expect(rig.preview.moreMenu().items.map(\.title) == ["Create PDF", "Convert Image", "Remove Background", "", "Customize…"])
            var pdf = item(URL(fileURLWithPath: "/tmp/explorer-fixture/paper.pdf"), kind: "PDF document")
            pdf.contentType = .pdf
            rig.preview.show([pdf])
            // (Add Password is under More…: Finder's row for a PDF is Markup and More….)
            #expect(rig.preview.actionTitles == ["Markup", "More…"])
            #expect(rig.preview.moreMenu().items.map(\.title) == ["Add Password", "", "Customize…"])
            var movie = item(URL(fileURLWithPath: "/tmp/explorer-fixture/clip.mov"), kind: "QuickTime movie")
            movie.contentType = .quickTimeMovie
            rig.preview.show([movie])
            #expect(rig.preview.actionTitles == ["Rotate Left", "Trim", "More…"])
            var text = item(URL(fileURLWithPath: "/tmp/explorer-fixture/note.txt"), kind: "Plain Text Document")
            text.contentType = .plainText
            rig.preview.show([text])
            #expect(rig.preview.actionTitles == ["More…"])
            // A picture that is not on this Mac yet has the same actions, as in Finder, and a cloud beside its
            // name that fetches it. An action chosen for it fetches it first and follows when it is here.
            picture.cloud = CloudState(download: .notDownloaded)
            rig.preview.show([picture])
            #expect(rig.preview.actionTitles == ["Rotate Left", "Markup", "More…"])
            #expect(!rig.preview.content.downloadButton.isHidden)
            rig.preview.content.downloadButton.performClick(nil)
            #expect(rig.world.workspace.downloadsStarted == [picture.url])
            rig.preview.actionsBar.buttons[1].performClick(nil)
            #expect(rig.world.workspace.downloadsStarted == [picture.url, picture.url])
            #expect(rig.world.workspace.markedUp.isEmpty)
            await rig.preview.actionTask?.value
            #expect(rig.world.workspace.markedUp == [picture.url])
            // One that never arrives: the alert sound, and nothing is opened.
            rig.world.workspace.downloadsArrive = false
            rig.preview.actionsBar.buttons[1].performClick(nil)
            await rig.preview.actionTask?.value
            #expect(rig.world.workspace.markedUp == [picture.url])
            #expect(rig.world.feedback.errorSounds == 1)
            rig.world.workspace.downloadsArrive = true

            // Markup asks the system's editor for the file; "More…" opens its menu; "Customize…" leads to
            // the system's settings for these actions.
            rig.preview.show([pdf])
            rig.preview.actionsBar.buttons[0].performClick(nil)
            #expect(rig.world.workspace.markedUp == [picture.url, pdf.url])
            rig.preview.actionsBar.buttons[1].performClick(nil)
            #expect(rig.world.windows.poppedMenus.count == 1)
            let customize = try #require(rig.world.windows.poppedMenus.first?.items.last)
            _ = customize.target?.perform(customize.action, with: customize)
            #expect(rig.world.workspace.quickActionSettingsOpened == 1)
            // An editor that cannot take the file: the alert sound, nothing else.
            rig.world.workspace.markupAccepts = false
            rig.preview.actionsBar.buttons[0].performClick(nil)
            #expect(rig.world.feedback.errorSounds == 2)
        }

        /// While Option is held, Rotate Left is Rotate Right, as in Finder's row, and turns the other way.
        @Test func withOptionHeldRotateLeftIsRotateRight() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let file = try scratch.file("wide.png", try SystemIconsTests.drawPNG(width: 120, height: 80))
            let surface = RecordingSurface()
            let rig = try makeRig { PreviewViewController(services: $0.services, reader: FilePreviewDetails(), makeSurface: { surface }) }
            var picture = item(file, kind: "PNG image")
            picture.contentType = .png
            rig.preview.show([picture])
            #expect(rig.preview.actionTitles == ["Rotate Left", "Markup", "More…"])
            rig.preview.optionKeyChanged(true)
            #expect(rig.preview.actionTitles == ["Rotate Right", "Markup", "More…"])
            rig.preview.actionsBar.buttons[0].performClick(nil)
            #expect(await HiddenWindows.waitUntil(5) { rig.world.operations.undoManager.undoActionName == "Rotate Right" })
            await rig.world.operations.idle()
            rig.preview.optionKeyChanged(false)
            #expect(rig.preview.actionTitles == ["Rotate Left", "Markup", "More…"])
        }

        /// Rotate Left turns the picture in its file, and Create PDF makes a PDF of it beside it; both are
        /// on the undo list under Finder's names.
        @Test func rotateLeftTurnsThePictureAndCreatePDFMakesOne() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let file = try scratch.file("wide.png", try SystemIconsTests.drawPNG(width: 120, height: 80))
            let surface = RecordingSurface()
            let rig = try makeRig { PreviewViewController(services: $0.services, reader: FilePreviewDetails(), makeSurface: { surface }) }
            var picture = item(file, kind: "PNG image")
            picture.contentType = .png
            rig.preview.show([picture])
            #expect(rig.preview.actionTitles == ["Rotate Left", "Markup", "More…"])
            func size() -> [Int] {
                guard let rep = NSImageRep(contentsOf: file) else { return [] }
                return [rep.pixelsWide, rep.pixelsHigh]
            }
            #expect(size() == [120, 80])
            rig.preview.actionsBar.buttons[0].performClick(nil)
            #expect(await HiddenWindows.waitUntil(5) { size() == [80, 120] })
            await rig.world.operations.idle()
            #expect(rig.world.operations.undoManager.undoActionName == "Rotate Left")
            // The listing hands the changed file over again (another date of change): its picture is drawn again.
            await rig.preview.waitForDetails()
            let before = surface.refreshCount
            var turned = picture
            turned.modified = Date(timeIntervalSinceNow: 5)
            rig.preview.show([turned])
            #expect(surface.refreshCount == before + 1)
            rig.world.operations.undoManager.undo()
            #expect(await HiddenWindows.waitUntil(5) { size() == [120, 80] })

            let create = try #require(rig.preview.moreMenu().items.first)
            #expect(create.title == "Create PDF")
            _ = create.target?.perform(create.action, with: create)
            let made = scratch.url.appendingPathComponent("wide.pdf")
            #expect(await HiddenWindows.waitUntil(5) { FileManager.default.fileExists(atPath: made.path) })
            await rig.world.operations.idle()
            #expect(rig.world.operations.undoManager.undoActionName == "Create PDF")
            #expect(rig.world.feedback.errorSounds == 0)
        }

        /// Two fingers moved sideways over the preview are handed on (in column view: to the columns
        /// beside it); up and down stays with the preview's own scrolling.
        @Test func aSidewaysScrollOverThePreviewIsHandedOn() async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try makeRig()
            rig.preview.show([item(URL(fileURLWithPath: "/tmp/explorer-fixture/note.txt"), kind: "Plain Text Document")])
            var handed = 0
            rig.preview.onSidewaysScroll = { _ in handed += 1 }
            let sideways = try #require(ViewEvents.scroll(deltaX: -60, deltaY: 4))
            rig.preview.scrollView.scrollWheel(with: sideways)
            #expect(handed == 1 && rig.preview.scrollView.eventsHandedOn == 1)
            let downwards = try #require(ViewEvents.scroll(deltaX: 3, deltaY: -80))
            rig.preview.scrollView.scrollWheel(with: downwards)
            #expect(handed == 1)
            // With nowhere to hand them, sideways events are the scroll view's own again.
            rig.preview.onSidewaysScroll = nil
            rig.preview.scrollView.scrollWheel(with: sideways)
            #expect(rig.preview.scrollView.eventsHandedOn == 1)
        }

        // MARK: Tags

        /// The tags stand under "Tags" as tablets in their colours; a click makes them a field, and what
        /// the field holds when it is left becomes the file's tags (one step on the undo list).
        @Test func theTagsAreShownAndCanBeChangedUnderTags() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let file = try scratch.file("note.txt", Data("words".utf8))
            try (file as NSURL).setResourceValue(["Red", "Reference"], forKey: .tagNamesKey)
            let rig = try makeRig()
            rig.preview.show([item(file)])
            await rig.preview.waitForDetails()
            rig.window.layoutIfNeeded()
            let tags = rig.preview.content.tags
            #expect(tags.shown == [.init(name: "Red", labelNumber: 6), .init(name: "Reference", labelNumber: 0)])
            // Finder's tablets: 14 points high, 2 apart, the first a point in from the edge.
            let frames = tags.tabletFrames()
            #expect(frames.count == 2)
            #expect(frames[0].minX == 1 && frames[0].height == 14 && frames[1].minX == frames[0].maxX + 2)
            // As wide as Finder's: 29 points for "Red", 62 for "Reference".
            #expect(frames.map(\.width) == [29, 62])
            #expect(!tags.isEditing && tags.field.isHidden)

            tags.beginEditing()
            #expect(tags.isEditing && !tags.field.isHidden)
            tags.field.objectValue = ["Red", "Blue"]
            tags.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: tags.field))
            #expect(!tags.isEditing)
            #expect(await HiddenWindows.waitUntil(5) { (try? file.resourceValues(forKeys: [.tagNamesKey]).tagNames) == ["Red", "Blue"] })
            await rig.world.operations.idle()
            #expect(rig.preview.shownTags.map(\.name) == ["Red", "Blue"])
            #expect(rig.world.operations.undoManager.canUndo)
        }

        @Test func lateDetailsOfAnEarlierSelectionAreDropped() async throws {
            defer { HiddenWindows.closeAll() }
            let reader = HeldReader()
            let rig = try makeRig { PreviewViewController(services: $0.services, reader: reader, makeSurface: { RecordingSurface() }) }
            let first = item(URL(fileURLWithPath: "/tmp/explorer-fixture/first.txt"), kind: "First kind")
            let second = item(URL(fileURLWithPath: "/tmp/explorer-fixture/second.txt"), kind: "Second kind")
            rig.preview.show([first])
            #expect(await HiddenWindows.waitUntil { reader.asked == ["first.txt"] })
            rig.preview.show([second])
            #expect(await HiddenWindows.waitUntil { reader.asked == ["first.txt", "second.txt"] })

            reader.answer("first.txt", PreviewDetails(kind: "Late kind", size: 5))
            await HiddenWindows.settle(0.1)
            #expect(rig.preview.nameText == "second.txt")
            #expect(rig.preview.kindText == "Second kind")

            let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
            reader.answer("second.txt", PreviewDetails(kind: "Read kind", size: 2048, created: date, modified: date, lastOpened: date, tags: ["Blue"]))
            await rig.preview.waitForDetails()
            #expect(rig.preview.kindText == "Read kind - \(PreviewViewController.sizeText(2048))")
            #expect(rig.preview.lastOpenedText == PreviewViewController.dateText(date))
            #expect(rig.preview.shownTags.map(\.name) == ["Blue"])
            #expect(rig.preview.shownTags.map(\.labelNumber) == [4])
        }

        // MARK: Several items, and none

        @Test func severalItemsShowACountAndTheTotalSizeOfTheFiles() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let one = try scratch.file("one.bin", Data(count: 1500))
            let two = try scratch.file("two.bin", Data(count: 2600))
            let folder = try scratch.folder("Folder")
            try Data(count: 9000).write(to: folder.appendingPathComponent("inside.bin"))
            let rig = try makeRig()

            // First one item, so there is a preview to take away.
            rig.preview.show([item(one)])
            #expect(rig.preview.previewedURL == one)

            // Sizes the listing does not know: the total is read from the disk.
            rig.preview.show([item(one), item(two), item(folder, isDirectory: true)])
            #expect(rig.preview.mode == .summary(count: 3))
            #expect(rig.preview.summaryTitleText == "3 items")
            #expect(rig.preview.showsSummary)
            #expect(!rig.preview.showsDetails && !rig.preview.showsEmptyState)
            // No preview view for several items.
            #expect(rig.preview.previewedURL == nil)
            await rig.preview.waitForDetails()
            // The two files; what is inside the folder does not count.
            #expect(rig.preview.summarySizeText == PreviewViewController.sizeText(4100))

            // Sizes the listing knows show at once, and are not read again; one it does not know is read
            // and added.
            rig.preview.show([item(one, size: 1500), item(two, size: 2600)])
            #expect(rig.preview.summaryTitleText == "2 items")
            #expect(rig.preview.summarySizeText == PreviewViewController.sizeText(4100))
            rig.preview.show([item(one, size: 500), item(two)])
            #expect(rig.preview.summarySizeText == PreviewViewController.sizeText(500))
            await rig.preview.waitForDetails()
            #expect(rig.preview.summarySizeText == PreviewViewController.sizeText(3100))

            // Only folders: no size to speak of.
            rig.preview.show([item(folder, isDirectory: true), item(scratch.url, isDirectory: true)])
            await rig.preview.waitForDetails()
            #expect(rig.preview.summaryTitleText == "2 items")
            #expect(rig.preview.summarySizeText == PreviewViewController.unknown)
            try HiddenWindows.checkNothingVisible()
        }

        @Test func nothingSelectedShowsTheEmptyState() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let file = try scratch.file("note.txt", Data("hello".utf8))
            let rig = try makeRig()
            // Before anything was shown.
            #expect(rig.preview.mode == .empty)
            #expect(rig.preview.showsEmptyState)
            #expect(!rig.preview.showsDetails && !rig.preview.showsSummary)
            #expect(rig.preview.previewedURL == nil)

            rig.preview.show([item(file)])
            #expect(!rig.preview.showsEmptyState)
            rig.preview.show([])
            #expect(rig.preview.mode == .empty)
            #expect(rig.preview.showsEmptyState)
            #expect(!rig.preview.showsDetails && !rig.preview.showsSummary)
            // The preview view shows nothing while there is nothing to show.
            #expect(rig.preview.previewedURL == nil)
        }

        // MARK: Closing

        @Test func closeClosesThePreviewViewOnceAndALaterShowDoesNothing() async throws {
            defer { HiddenWindows.closeAll() }
            let surface = RecordingSurface()
            let rig = try makeRig { PreviewViewController(services: $0.services, reader: FilePreviewDetails(), makeSurface: { surface }) }
            let first = item(URL(fileURLWithPath: "/tmp/explorer-fixture/first.txt"))
            let second = item(URL(fileURLWithPath: "/tmp/explorer-fixture/second.txt"))
            rig.preview.show([first])
            #expect(surface.itemsSet == [first.url])
            // The same item again is not set again; several items take the preview away.
            rig.preview.show([first])
            rig.preview.show([first, second])
            #expect(surface.itemsSet == [first.url, nil])
            rig.preview.show([second])
            #expect(surface.itemsSet == [first.url, nil, second.url])

            rig.preview.close()
            #expect(surface.closeCount == 1)
            #expect(surface.itemsSet.last == .some(nil))
            let before = surface.itemsSet.count
            rig.preview.close()
            #expect(surface.closeCount == 1)

            // The preview view is never used again.
            rig.preview.show([first])
            rig.preview.show([])
            rig.preview.show([first, second])
            #expect(surface.itemsSet.count == before)
            #expect(rig.preview.mode == .single(second.url))
            #expect(rig.preview.nameText == "second.txt")
        }

        @Test func closingBeforeAnythingWasShownMakesNoPreviewView() async throws {
            defer { HiddenWindows.closeAll() }
            var made = 0
            let rig = try makeRig { world in
                PreviewViewController(services: world.services, reader: FilePreviewDetails(), makeSurface: { made += 1; return RecordingSurface() })
            }
            rig.preview.show([])
            rig.preview.close()
            rig.preview.show([item(URL(fileURLWithPath: "/tmp/explorer-fixture/first.txt"))])
            #expect(made == 0)
        }

        @Test func theRealPreviewViewTakesNothingAfterItWasClosed() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let file = try scratch.file("note.txt", Data("hello".utf8))
            let rig = try makeRig()
            rig.preview.show([item(file)])
            #expect(rig.preview.previewedURL == file)
            rig.preview.close()
            #expect(rig.preview.previewedURL == nil)
            rig.preview.close()
            rig.preview.show([item(file)])
            #expect(rig.preview.previewedURL == nil)
            await HiddenWindows.settle(0.2)
            try HiddenWindows.checkNothingVisible()
        }

        // MARK: Pictures

        @Test(.enabled(if: HiddenWindows.picturesPossible)) func picturesOfThePreview() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try ScratchFolder()
            let picture = try scratch.file("picture.png", try SystemIconsTests.drawPNG(width: 600, height: 400))
            let note = try scratch.file("note.txt", Data("A short note.\nWith two lines.".utf8))
            try (picture as NSURL).setResourceValue(["Red", "Zeta"], forKey: .tagNamesKey)
            let world = TestWorld()
            let preview = PreviewViewController(services: world.services)
            let window = try hostOffDisplay(preview, size: NSSize(width: 280, height: 520), placement: .belowDesktop)
            try HiddenWindows.saveSnapshot(window, named: "preview-empty")

            preview.show([item(picture)])
            await preview.waitForDetails()
            // The preview view draws its picture a moment after it is given the file.
            await HiddenWindows.settle(1.5)
            try HiddenWindows.checkNothingVisible()
            try HiddenWindows.saveSnapshot(window, named: "preview-picture")

            preview.show([item(note)])
            await preview.waitForDetails()
            await HiddenWindows.settle(1.5)
            try HiddenWindows.saveSnapshot(window, named: "preview-text")

            preview.show([item(picture), item(note)])
            await preview.waitForDetails()
            try HiddenWindows.saveSnapshot(window, named: "preview-summary")
        }

        // MARK: Words

        /// Finder's preview column writes a date on one line beside its caption, in the longest form that
        /// fits there (seen in a Finder window, 2026-11-25).
        @Test func aDateLineTakesTheLongestFormThatFitsBesideItsCaption() async throws {
            defer { HiddenWindows.closeAll() }
            let font = NSFont.systemFont(ofSize: 12)
            let date = Date(timeIntervalSince1970: 1_700_000_000)      // November 2023: never "Today"
            let wide = PreviewInfoRow.text(for: date, width: 400, font: font)
            let narrow = PreviewInfoRow.text(for: date, width: 120, font: font)
            let tiny = PreviewInfoRow.text(for: date, width: 10, font: font)
            func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
            #expect(width(wide) <= 400 && width(narrow) <= 120)
            #expect(wide.count > narrow.count && narrow.count > tiny.count)
            #expect(!tiny.isEmpty)
            #expect(PreviewInfoRow.text(for: nil, width: 400, font: font) == "--")
            // A line lays itself out: the caption at the left, the date at the right, both on the one line.
            let row = PreviewInfoRow(caption: "Modified")
            row.frame = NSRect(x: 0, y: 0, width: 226, height: PreviewMetrics.rowHeight)
            row.date = date
            row.layoutSubtreeIfNeeded()
            // (As in Finder's lines: the caption's label starts a point before the line's edge and the
            // value's ends a point after it.)
            #expect(row.captionLabel.frame.minX == -2)
            #expect(row.valueLabel.frame.maxX == 228)
            #expect(row.height(forWidth: 226) == PreviewMetrics.rowHeight)
            #expect(row.valueLabel.alignment == .right)
            #expect(row.captionLabel.frame.maxX <= row.valueLabel.frame.minX)
            let shownWidth = (row.shownText as NSString).size(withAttributes: [.font: PreviewInfoRow.font]).width
            #expect(shownWidth <= row.valueLabel.frame.width)
            // A wider line has room for more of the date.
            let before = row.shownText
            row.frame.size.width = 420
            row.layoutSubtreeIfNeeded()
            row.layout()
            #expect(row.shownText.count >= before.count)
            row.date = nil
            #expect(row.shownText == "--")
        }

        @Test func valuesAreWrittenTheWayFinderWritesThem() async throws {
            #expect(PreviewViewController.kindText(kind: "PDF document", size: 1_200_000) == "PDF document - 1.2 MB")
            #expect(PreviewViewController.kindText(kind: "Folder", size: nil) == "Folder")
            #expect(PreviewViewController.kindText(kind: nil, size: 12) == "12 bytes")
            #expect(PreviewViewController.kindText(kind: nil, size: nil) == "--")
            #expect(PreviewViewController.dateText(nil) == "--")
            #expect(PreviewViewController.sizeText(nil) == "--")
            #expect(PreviewViewController.sizeText(0) == "Zero KB")
            // A whole date and the time of day, as in Finder's preview.
            let formatter = DateFormatter()
            formatter.dateStyle = .full
            formatter.timeStyle = .short
            let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
            #expect(PreviewViewController.dateText(date) == formatter.string(from: date))
        }
    }
}
