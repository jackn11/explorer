import AppKit
import ExplorerCore
import ExplorerSystem
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import ExplorerApp

/// The icon provider: its cache with loaders that count, and once with the real loaders on files in a
/// scratch folder. Inside the serialized UI suite because one test changes the test process's own
/// appearance for a moment (nothing of it can be seen: the process shows no window).
extension UITests {
    @Suite struct SystemIconsTests {
        /// A PNG drawn here: a red field with a blue box.
        static func drawPNG(width: Int, height: Int) throws -> Data {
            let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                    bytesPerRow: 0, bitsPerPixel: 0))
            let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            NSColor.systemRed.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            NSColor.systemBlue.setFill()
            NSRect(x: width / 8, y: height / 8, width: width / 3, height: height / 3).fill()
            NSGraphicsContext.restoreGraphicsState()
            return try #require(rep.representation(using: .png, properties: [:]))
        }

        private nonisolated static func bitmap(_ side: Int) -> CGImage? {
            CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }

        /// Hands out a bitmap of the size asked for and records every request. Reads nothing.
        private nonisolated final class CountingIcons: FileIconLoading, Sendable {
            private let requests = Mutex<[(path: String, pixels: Int, dark: Bool)]>([])

            func icon(forFileAt url: URL, pixelSize: Int, dark: Bool) async -> CGImage? {
                requests.withLock { $0.append((url.path, pixelSize, dark)) }
                return url.lastPathComponent == "unreadable" ? nil : SystemIconsTests.bitmap(pixelSize)
            }

            var count: Int { requests.withLock { $0.count } }
            var darkFlags: [Bool] { requests.withLock { $0.map(\.dark) } }
            var pixelSizes: [Int] { requests.withLock { $0.map(\.pixels) } }
        }

        /// The same for thumbnails; a file named "none" has no thumbnail, one named "slow" waits to be
        /// cancelled.
        private nonisolated final class CountingThumbnails: ThumbnailLoading, Sendable {
            private let requests = Mutex<[String]>([])

            func thumbnail(forFileAt url: URL, size: CGSize, scale: CGFloat) async -> CGImage? {
                requests.withLock { $0.append(url.lastPathComponent) }
                switch url.lastPathComponent {
                case "none":
                    return nil
                case "slow":
                    while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
                    return nil
                default:
                    return SystemIconsTests.bitmap(Int(size.width * scale))
                }
            }

            var count: Int { requests.withLock { $0.count } }
        }

        private struct Rig {
            let icons: SystemIcons
            let loader: CountingIcons
            let thumbnails: CountingThumbnails
            let folderIcons: CountingThumbnails
            let center: NotificationCenter
        }

        /// `folders`: whether there is a renderer of folder icons (as in the app) or none.
        private func makeRig(folders: Bool = false) -> Rig {
            let loader = CountingIcons()
            let thumbnails = CountingThumbnails()
            let folderIcons = CountingThumbnails()
            let center = NotificationCenter()
            let icons = SystemIcons(loader: loader, thumbnails: thumbnails, folderIcons: folders ? folderIcons : nil,
                                    notifications: center, watchesMemoryPressure: false)
            return Rig(icons: icons, loader: loader, thumbnails: thumbnails, folderIcons: folderIcons, center: center)
        }

        private let morning = Date(timeIntervalSinceReferenceDate: 800_000_000)
        private let evening = Date(timeIntervalSinceReferenceDate: 800_040_000)

        // MARK: The cache

        @Test func aSecondRequestDoesNotLoadAgain() async throws {
            let rig = makeRig()
            let item = FileItem.fixture("/tmp/explorer-fixture/report.pdf", modified: morning)
            #expect(rig.icons.cachedIcon(for: item, pointSize: 16, scale: 2) == nil)
            let first = try #require(await rig.icons.icon(for: item, pointSize: 16, scale: 2))
            #expect(rig.loader.count == 1)
            // The size is in points; the picture has the pixels of the screen it is for.
            #expect(first.size == NSSize(width: 16, height: 16))
            #expect(first.representations.first?.pixelsWide == 32)
            #expect(rig.loader.pixelSizes == [32])

            let second = try #require(await rig.icons.icon(for: item, pointSize: 16, scale: 2))
            #expect(second === first)
            #expect(rig.icons.cachedIcon(for: item, pointSize: 16, scale: 2) === first)
            #expect(rig.loader.count == 1)

            // Another size is another picture.
            _ = await rig.icons.icon(for: item, pointSize: 32, scale: 2)
            _ = await rig.icons.icon(for: item, pointSize: 16, scale: 1)
            #expect(rig.loader.count == 3)
            #expect(rig.loader.pixelSizes == [32, 64, 16])
            #expect(rig.icons.cachedIcon(for: item, pointSize: 16, scale: 2) === first)
            // Another file is another picture.
            _ = await rig.icons.icon(for: FileItem.fixture("/tmp/explorer-fixture/other.pdf", modified: morning), pointSize: 16, scale: 2)
            #expect(rig.loader.count == 4)
        }

        @Test func anIconThatCannotBeReadIsNilAndIsAskedForAgain() async throws {
            let rig = makeRig()
            let item = FileItem.fixture("/tmp/explorer-fixture/unreadable", modified: morning)
            #expect(await rig.icons.icon(for: item, pointSize: 16, scale: 2) == nil)
            #expect(await rig.icons.icon(for: item, pointSize: 16, scale: 2) == nil)
            #expect(rig.loader.count == 2)
            // A size of nothing is not asked for at all.
            #expect(await rig.icons.icon(for: item, pointSize: 0, scale: 2) == nil)
            #expect(rig.loader.count == 2)
        }

        @Test func anEntryIsDroppedWhenTheFilesModificationDateChanges() async throws {
            let rig = makeRig()
            let before = FileItem.fixture("/tmp/explorer-fixture/report.pdf", modified: morning)
            let after = FileItem.fixture("/tmp/explorer-fixture/report.pdf", modified: evening)
            let old = try #require(await rig.icons.icon(for: before, pointSize: 16, scale: 2))
            #expect(rig.icons.cachedIcon(for: before, pointSize: 16, scale: 2) === old)

            // The file changed: what was loaded for the old date is not the file's icon any more.
            #expect(rig.icons.cachedIcon(for: after, pointSize: 16, scale: 2) == nil)
            let new = try #require(await rig.icons.icon(for: after, pointSize: 16, scale: 2))
            #expect(rig.loader.count == 2)
            #expect(new !== old)
            #expect(rig.icons.cachedIcon(for: after, pointSize: 16, scale: 2) === new)
            // The old entry is gone, not kept beside the new one.
            #expect(rig.icons.cachedIcon(for: before, pointSize: 16, scale: 2) == nil)
        }

        @Test func aFileIsKnownByItsIdentityWhenItHasOne() async throws {
            let rig = makeRig()
            let item = FileItem.fixture("/tmp/explorer-fixture/a/report.pdf", modified: morning, file: 77)
            let first = try #require(await rig.icons.icon(for: item, pointSize: 16, scale: 2))
            // Moved to another folder: the same file, the same icon, nothing is read.
            let moved = FileItem.fixture("/tmp/explorer-fixture/b/report.pdf", modified: morning, file: 77)
            #expect(await rig.icons.icon(for: moved, pointSize: 16, scale: 2) === first)
            #expect(rig.loader.count == 1)
            // Renamed to another extension: the icon follows the extension, so it is read again.
            let renamed = FileItem.fixture("/tmp/explorer-fixture/b/report.txt", modified: morning, file: 77)
            #expect(await rig.icons.icon(for: renamed, pointSize: 16, scale: 2) !== first)
            #expect(rig.loader.count == 2)
            // Another file at the first one's old path is another file.
            let other = FileItem.fixture("/tmp/explorer-fixture/a/report.pdf", modified: morning, file: 78)
            _ = await rig.icons.icon(for: other, pointSize: 16, scale: 2)
            #expect(rig.loader.count == 3)
        }

        @Test func theCacheIsEmptiedOnMemoryPressure() async throws {
            let rig = makeRig()
            let item = FileItem.fixture("/tmp/explorer-fixture/report.pdf", modified: morning)
            _ = await rig.icons.icon(for: item, pointSize: 16, scale: 2)
            _ = await rig.icons.thumbnail(for: item, pointSize: CGSize(width: 64, height: 64), scale: 2)
            #expect(rig.icons.cachedIcon(for: item, pointSize: 16, scale: 2) != nil)
            #expect(rig.icons.emptyCount == 0)

            // What the memory-pressure monitor posts when macOS runs short of memory.
            rig.center.post(name: MemoryPressureMonitor.didReceiveWarning, object: nil)
            #expect(rig.icons.emptyCount == 1)
            #expect(rig.icons.cachedIcon(for: item, pointSize: 16, scale: 2) == nil)
            _ = await rig.icons.icon(for: item, pointSize: 16, scale: 2)
            _ = await rig.icons.thumbnail(for: item, pointSize: CGSize(width: 64, height: 64), scale: 2)
            #expect(rig.loader.count == 2)
            #expect(rig.thumbnails.count == 2)
        }

        @Test func theCacheIsEmptiedWhenTheAppearanceChangesAndIconsAreDrawnForTheNewOne() async throws {
            let rig = makeRig()
            let item = FileItem.fixture("/tmp/explorer-fixture/Tool.app", modified: morning)
            let app = NSApplication.shared
            let wasDark = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            _ = await rig.icons.icon(for: item, pointSize: 16, scale: 2)
            #expect(rig.loader.darkFlags == [wasDark])

            // The test process's own appearance, for a moment; it shows no window that could be seen.
            let previous = app.appearance
            app.appearance = NSAppearance(named: wasDark ? .aqua : .darkAqua)
            let emptied = rig.icons.emptyCount
            let cached = rig.icons.cachedIcon(for: item, pointSize: 16, scale: 2)
            _ = await rig.icons.icon(for: item, pointSize: 16, scale: 2)
            app.appearance = previous
            #expect(emptied == 1)
            #expect(cached == nil)
            #expect(rig.loader.darkFlags == [wasDark, !wasDark])
            // Changing back empties it again.
            #expect(rig.icons.emptyCount == 2)
            #expect(app.appearance == previous)
        }

        // MARK: Thumbnails

        @Test func thumbnailsAreCachedAndAFileWithoutOneIsNotAskedAboutAgain() async throws {
            let rig = makeRig()
            let picture = FileItem.fixture("/tmp/explorer-fixture/picture.png", modified: morning)
            let size = CGSize(width: 64, height: 64)
            let first = try #require(await rig.icons.thumbnail(for: picture, pointSize: size, scale: 2))
            #expect(first.size == NSSize(width: 64, height: 64))
            #expect(first.representations.first?.pixelsWide == 128)
            #expect(await rig.icons.thumbnail(for: picture, pointSize: size, scale: 2) === first)
            #expect(rig.thumbnails.count == 1)

            let none = FileItem.fixture("/tmp/explorer-fixture/none", modified: morning)
            #expect(await rig.icons.thumbnail(for: none, pointSize: size, scale: 2) == nil)
            #expect(await rig.icons.thumbnail(for: none, pointSize: size, scale: 2) == nil)
            #expect(rig.thumbnails.count == 2)
            // Until the file changes.
            let changed = FileItem.fixture("/tmp/explorer-fixture/none", modified: evening)
            #expect(await rig.icons.thumbnail(for: changed, pointSize: size, scale: 2) == nil)
            #expect(rig.thumbnails.count == 3)
            // A thumbnail is not an icon: asking for the icon still reads the icon.
            #expect(rig.icons.cachedIcon(for: picture, pointSize: 64, scale: 2) == nil)
        }

        @Test func aCancelledThumbnailRequestIsNotRememberedAsNoThumbnail() async throws {
            let rig = makeRig()
            let slow = FileItem.fixture("/tmp/explorer-fixture/slow", modified: morning)
            let size = CGSize(width: 64, height: 64)
            let icons = rig.icons
            let task = Task { await icons.thumbnail(for: slow, pointSize: size, scale: 2) }
            #expect(await HiddenWindows.waitUntil { rig.thumbnails.count == 1 })
            task.cancel()
            #expect(await task.value == nil)
            // The scrolled-away row comes back: the file is asked about again.
            let again = Task { await icons.thumbnail(for: slow, pointSize: size, scale: 2) }
            #expect(await HiddenWindows.waitUntil { rig.thumbnails.count == 2 })
            again.cancel()
            _ = await again.value
        }

        // MARK: Type icons

        @Test func aFolderWithATypeOfItsOwnIsDrawnAsAPlainFolder() async throws {
            // A framework is a folder (it can be browsed) whose type is not "folder". The system's icon for
            // it is a brick; Finder draws a folder (seen in a Finder window on /System/Library/Frameworks).
            let rig = makeRig()
            var framework = FileItem.fixture("/tmp/explorer-fixture/Thing.framework", isDirectory: true, modified: morning)
            framework.contentType = .framework
            #expect(SystemIcons.isDrawnAsPlainFolder(framework))
            #expect(SystemIcons.iconType(for: framework) == .folder)
            // Its own icon is not asked for, so the folder picture stays.
            #expect(await rig.icons.icon(for: framework, pointSize: 22, scale: 2) == nil)
            #expect(rig.loader.count == 0)
            // An ordinary folder (which may have a picture of its own), a package and a volume are asked.
            var folder = FileItem.fixture("/tmp/explorer-fixture/Folder", isDirectory: true, modified: morning)
            folder.contentType = .folder
            var bundle = FileItem.fixture("/tmp/explorer-fixture/Thing.bundle", isDirectory: true, modified: morning)
            bundle.isPackage = true
            bundle.contentType = .bundle
            var volume = FileItem.fixture("/Volumes/Nothing", isDirectory: true, modified: morning)
            volume.isVolume = true
            volume.contentType = .volume
            for item in [folder, bundle, volume, FileItem.fixture("/tmp/explorer-fixture/Plain", isDirectory: true, modified: morning)] {
                #expect(!SystemIcons.isDrawnAsPlainFolder(item))
            }
            #expect(await rig.icons.icon(for: folder, pointSize: 22, scale: 2) != nil)
            #expect(rig.loader.count == 1)
        }

        @Test func aFoldersIconComesFromTheRendererThatKnowsWhatIsInside() async throws {
            // Finder's folders have a sheet of paper in them when they hold anything, at every size; the
            // workspace's icon for a folder is the empty one whatever it holds. The renderer that knows is
            // asked for ordinary folders, and only for those.
            let rig = makeRig(folders: true)
            var folder = FileItem.fixture("/tmp/explorer-fixture/Folder", isDirectory: true, modified: morning)
            folder.contentType = .folder
            #expect(SystemIcons.isDrawnWithItsContents(folder))
            let icon = try #require(await rig.icons.icon(for: folder, pointSize: 22, scale: 2))
            #expect(icon.size == NSSize(width: 22, height: 22))
            #expect(rig.folderIcons.count == 1)
            #expect(rig.loader.count == 0)
            // Kept like any other icon: the second time nothing is asked.
            #expect(await rig.icons.icon(for: folder, pointSize: 22, scale: 2) != nil)
            #expect(rig.folderIcons.count == 1)
            // No answer from that renderer: the workspace's icon stands in.
            var other = FileItem.fixture("/tmp/explorer-fixture/none", isDirectory: true, modified: morning)
            other.contentType = .folder
            #expect(await rig.icons.icon(for: other, pointSize: 22, scale: 2) != nil)
            #expect(rig.folderIcons.count == 2)
            #expect(rig.loader.count == 1)
            // A file, a disk, a package and a folder with a type of its own are not its business.
            var file = FileItem.fixture("/tmp/explorer-fixture/notes.txt", modified: morning)
            file.contentType = .plainText
            var volume = FileItem.fixture("/Volumes/Nothing", isDirectory: true, modified: morning)
            volume.isVolume = true
            volume.contentType = .volume
            var bundle = FileItem.fixture("/tmp/explorer-fixture/Thing.bundle", isDirectory: true, modified: morning)
            bundle.isPackage = true
            bundle.contentType = .bundle
            var framework = FileItem.fixture("/tmp/explorer-fixture/Thing.framework", isDirectory: true, modified: morning)
            framework.contentType = .framework
            for item in [file, volume, bundle, framework] {
                #expect(!SystemIcons.isDrawnWithItsContents(item))
                _ = await rig.icons.icon(for: item, pointSize: 22, scale: 2)
            }
            #expect(rig.folderIcons.count == 2)
            #expect(rig.loader.count == 4)
        }

        @Test func aFileOfNoKnownKindIsDrawnAsThePageWithAQuestionMark() async throws {
            // A file the system knows only as "data" (no extension, nothing telling inside). Finder draws
            // the icon of the type "item", a page with a question mark (seen in a Finder window on such a
            // file in /System/Library/Fonts); the system's icon for the file itself is a blank page.
            let rig = makeRig()
            var unknown = FileItem.fixture("/tmp/explorer-fixture/SomethingOrOther", modified: morning)
            unknown.contentType = .data
            #expect(SystemIcons.isDrawnAsUnknown(unknown))
            #expect(SystemIcons.iconType(for: unknown) == .item)
            // Neither its own icon nor a picture of its contents is asked for, so the type's icon stays.
            #expect(await rig.icons.icon(for: unknown, pointSize: 22, scale: 2) == nil)
            #expect(await rig.icons.thumbnail(for: unknown, pointSize: NSSize(width: 64, height: 64), scale: 2) == nil)
            #expect(rig.loader.count == 0)
            // A file of a known type, one whose type was not read, and a folder are drawn as before.
            var text = FileItem.fixture("/tmp/explorer-fixture/notes.txt", modified: morning)
            text.contentType = .plainText
            let unread = FileItem.fixture("/tmp/explorer-fixture/unread", modified: morning)
            var folder = FileItem.fixture("/tmp/explorer-fixture/Folder", isDirectory: true, modified: morning)
            folder.contentType = .folder
            for item in [text, unread, folder] {
                #expect(!SystemIcons.isDrawnAsUnknown(item))
            }
            #expect(SystemIcons.iconType(for: text) == .plainText)
            #expect(SystemIcons.iconType(for: unread) == .data)
            #expect(await rig.icons.icon(for: text, pointSize: 22, scale: 2) != nil)
            #expect(rig.loader.count == 1)
        }

        @Test func theTypeIconIsDecidedByTheItemsTypeAlone() async throws {
            let rig = makeRig()
            let folder = FileItem.fixture("/tmp/explorer-fixture/Folder", isDirectory: true)
            var pdf = FileItem.fixture("/tmp/explorer-fixture/a.pdf")
            pdf.contentType = .pdf
            var otherPDF = FileItem.fixture("/nowhere/at/all/b.pdf")
            otherPDF.contentType = .pdf
            var text = FileItem.fixture("/tmp/explorer-fixture/a.txt")
            text.contentType = .plainText
            var app = FileItem.fixture("/tmp/explorer-fixture/Tool.app", isDirectory: true)
            app.isPackage = true
            app.isApplication = true
            var volume = FileItem.fixture("/Volumes/Nothing", isDirectory: true)
            volume.isVolume = true

            #expect(SystemIcons.iconType(for: folder) == .folder)
            #expect(SystemIcons.iconType(for: pdf) == .pdf)
            #expect(SystemIcons.iconType(for: app) == .applicationBundle)
            #expect(SystemIcons.iconType(for: volume) == .volume)
            #expect(SystemIcons.iconType(for: FileItem.fixture("/tmp/explorer-fixture/unknown")) == .data)

            // One image per type, whatever the file and wherever it is: the files here do not exist, so
            // nothing about them could have been read.
            let first = rig.icons.typeIcon(for: pdf)
            #expect(rig.icons.typeIcon(for: otherPDF) === first)
            #expect(rig.icons.typeIcon(for: text) !== first)
            #expect(rig.icons.typeIcon(for: folder) !== first)
            #expect(first.size.width > 0)
            // The file's own icon was never asked for.
            #expect(rig.loader.count == 0)

            // Answered at once: ten thousand rows cost a few milliseconds.
            let start = ContinuousClock.now
            for _ in 0..<10_000 {
                _ = rig.icons.typeIcon(for: pdf)
            }
            let elapsed = ContinuousClock.now - start
            print("SystemIcons: 10,000 type icons in \(elapsed)")
            #expect(elapsed < .seconds(1))
        }

        // MARK: The real loaders

        @Test func theRealLoadersGiveAFilesIconAndAThumbnailOfAPicture() async throws {
            let scratch = try ScratchFolder()
            let picture = try scratch.file("picture.png", try Self.drawPNG(width: 400, height: 300))
            let blob = try scratch.file("blob.explorerunknown", Data([1, 2, 3]))
            let icons = SystemIcons(notifications: NotificationCenter(), watchesMemoryPressure: false)
            let item = FileItem(url: picture, name: "picture.png", displayName: "picture.png", modified: morning, contentType: .png)

            let icon = try #require(await icons.icon(for: item, pointSize: 16, scale: 2))
            #expect(icon.size == NSSize(width: 16, height: 16))
            #expect(icon.representations.first?.pixelsWide == 32)
            #expect(icons.cachedIcon(for: item, pointSize: 16, scale: 2) === icon)

            let thumbnail = try #require(await icons.thumbnail(for: item, pointSize: CGSize(width: 64, height: 64), scale: 2))
            // Drawn as an icon, as Finder draws it (the picture in a thin frame): no larger than asked.
            #expect(thumbnail.size.width > 30 && thumbnail.size.width <= 64)
            #expect(thumbnail.size.height > 20 && thumbnail.size.height <= 64)
            #expect((thumbnail.representations.first?.pixelsWide ?? 0) <= 128)

            let unknown = FileItem(url: blob, name: "blob.explorerunknown", displayName: "blob.explorerunknown", modified: morning)
            #expect(await icons.thumbnail(for: unknown, pointSize: CGSize(width: 64, height: 64), scale: 2) == nil)
            #expect(await icons.icon(for: unknown, pointSize: 16, scale: 2) != nil)
            // A file that is not there has no icon of its own.
            let missing = FileItem.fixture(scratch.url.appendingPathComponent("nothing-here.txt").path)
            #expect(await icons.icon(for: missing, pointSize: 16, scale: 2) == nil)
        }
    }
}
