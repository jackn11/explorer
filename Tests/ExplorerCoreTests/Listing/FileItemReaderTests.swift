import Foundation
import Testing
import UniformTypeIdentifiers
@testable import ExplorerCore

@Suite struct FileItemReaderTests {
    @Test func plainFile() throws {
        let fixture = try ListingFixture()
        let url = try fixture.file("notes.txt", String(repeating: "x", count: 5000))
        let item = try FileItemReader.read(url)

        #expect(item.url == url)
        #expect(!item.url.hasDirectoryPath)
        #expect(item.name == "notes.txt")
        #expect(["notes.txt", "notes"].contains(item.displayName))    // "notes" if the extension is hidden
        #expect(!item.isDirectory && !item.isPackage && !item.isApplication && !item.isFolder)
        #expect(!item.isSymbolicLink && !item.isAliasFile && !item.isHidden && !item.isLocked && !item.isVolume)
        #expect(item.size == 5000)
        #expect((item.allocatedSize ?? 0) >= 5000)
        let created = try #require(item.created)
        let modified = try #require(item.modified)
        let added = try #require(item.added)
        for date in [created, modified, added] {
            #expect(abs(date.timeIntervalSinceNow) < 120)
        }
        #expect(item.lastOpened == nil)
        #expect(item.contentType == .plainText)
        #expect(item.kind?.isEmpty == false)
        #expect(item.tags.isEmpty)
        #expect(item.labelNumber == 0)
        #expect(item.cloud == nil)
        let identity = try #require(item.identity)
        #expect(identity.file != 0)
        #expect(!identity.volume.isEmpty)
    }

    @Test func emptyFileHasSizeZeroNotNone() throws {
        let fixture = try ListingFixture()
        let item = try FileItemReader.read(try fixture.file("empty"))
        #expect(item.size == 0)
        #expect(item.allocatedSize == 0)
    }

    @Test func folderHasNoSize() throws {
        let fixture = try ListingFixture()
        try fixture.folder("Things")
        try fixture.file("Things/inside.txt", "12345")
        // Asked for without the trailing slash: the item's URL gets it, as in a listing.
        let item = try FileItemReader.read(fixture.url("Things"))

        #expect(item.url == fixture.url("Things", isDirectory: true))
        #expect(item.url.hasDirectoryPath)
        #expect(item.name == "Things")
        #expect(item.displayName == "Things")
        #expect(item.isDirectory && !item.isPackage && item.isFolder)
        #expect(item.size == nil)
        #expect(item.allocatedSize == nil)
        #expect(item.contentType == .folder)
        #expect(item.identity != nil)
    }

    @Test func packageIsADirectoryThatIsNotAFolder() throws {
        let fixture = try ListingFixture()
        try fixture.application("Tool.app")
        let item = try FileItemReader.read(fixture.url("Tool.app", isDirectory: true))

        #expect(item.name == "Tool.app")
        #expect(["Tool", "Tool.app"].contains(item.displayName))      // "Tool" unless all extensions are shown
        print("the name shown for an application named Tool.app, with this Mac's settings: \(item.displayName)")
        #expect(item.isDirectory && item.isPackage && item.isApplication)
        #expect(!item.isFolder)
        #expect(item.url.hasDirectoryPath)
        #expect(item.contentType?.conforms(to: .applicationBundle) == true)
        // The file system has no size for a package (it is a directory); see FileItemReader.item.
        #expect(item.size == nil)
        #expect(item.allocatedSize == nil)
        // Straight from the system, so the comment in the reader stays true:
        let raw = try fixture.url("Tool.app", isDirectory: true).resourceValues(
            forKeys: [.fileSizeKey, .fileAllocatedSizeKey, .totalFileSizeKey, .totalFileAllocatedSizeKey])
        #expect(raw.fileSize == nil && raw.fileAllocatedSize == nil)
        #expect(raw.totalFileSize == nil && raw.totalFileAllocatedSize == nil)
    }

    @Test func symbolicLinksStayThemselves() throws {
        let fixture = try ListingFixture()
        try fixture.file("target.txt", String(repeating: "y", count: 300))
        try fixture.folder("Target Folder")
        try fixture.symbolicLink("to-file", to: "target.txt")
        try fixture.symbolicLink("to-folder", to: "Target Folder")
        try fixture.symbolicLink("to-nothing", to: "does-not-exist")

        let toFile = try FileItemReader.read(fixture.url("to-file"))
        #expect(toFile.name == "to-file")
        #expect(toFile.isSymbolicLink && toFile.isAliasFile)
        #expect(!toFile.isDirectory)
        #expect(toFile.size == Int64("target.txt".utf8.count))      // the link's own size: the path it holds
        #expect(toFile.contentType == .symbolicLink)

        let toFolder = try FileItemReader.read(fixture.url("to-folder"))
        #expect(toFolder.isSymbolicLink && toFolder.isAliasFile)
        #expect(!toFolder.isDirectory && !toFolder.isFolder)          // not resolved: it is a link, not a folder
        #expect(!toFolder.url.hasDirectoryPath)
        #expect(toFolder.size == Int64("Target Folder".utf8.count))

        let toNothing = try FileItemReader.read(fixture.url("to-nothing"))
        #expect(toNothing.isSymbolicLink)
        #expect(toNothing.name == "to-nothing")
    }

    /// Finder's column view browses into a link to a folder, with the folder's arrow (seen in
    /// /System/Library/Frameworks, 2026-11-26). Whether a link ends at a folder is asked separately: the
    /// reader and the listing never follow a link (one to a share that does not answer would hold them up).
    @Test func whetherALinkEndsAtAFolderIsAskedApart() throws {
        let fixture = try ListingFixture()
        try fixture.file("target.txt", "y")
        try fixture.folder("Target Folder")
        _ = try fixture.application("Target.app")
        try fixture.symbolicLink("to-file", to: "target.txt")
        try fixture.symbolicLink("to-folder", to: "Target Folder")
        try fixture.symbolicLink("to-app", to: "Target.app")
        try fixture.symbolicLink("to-link", to: "to-folder")
        try fixture.symbolicLink("to-nothing", to: "does-not-exist")
        #expect(FileItemReader.leadsToFolder(fixture.url("to-folder")))
        #expect(FileItemReader.leadsToFolder(fixture.url("to-link")))
        #expect(!FileItemReader.leadsToFolder(fixture.url("to-file")))
        #expect(!FileItemReader.leadsToFolder(fixture.url("to-app")))
        #expect(!FileItemReader.leadsToFolder(fixture.url("to-nothing")))
        // The items themselves say nothing of where a link ends, read alone or listed.
        #expect(try !FileItemReader.read(fixture.url("to-folder")).linksToFolder)
        var listed: [FileItem] = []
        #expect(DirectoryLister.list(fixture.root, isCancelled: { false }, onBatch: { listed += $0 }) == nil)
        #expect(listed.first { $0.name == "to-folder" }?.linksToFolder == false)
        #expect(listed.first { $0.name == "to-folder" }?.isFolder == false)
    }

    @Test func anAliasFileStaysItself() throws {
        let fixture = try ListingFixture()
        let target = try fixture.folder("Target")
        try fixture.file("Target/inside.txt", "x")
        // A Finder alias, made the way the system makes one: a bookmark written to a file.
        let bookmark = try target.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(bookmark, to: URL(fileURLWithPath: fixture.path("Target alias")))

        let item = try FileItemReader.read(fixture.url("Target alias"))
        #expect(item.name == "Target alias")
        #expect(item.isAliasFile)
        #expect(!item.isSymbolicLink)
        #expect(!item.isDirectory && !item.isFolder)          // not resolved: it is the alias, not its folder
        #expect(!item.url.hasDirectoryPath)
        #expect(item.contentType == .aliasFile)
        #expect((item.size ?? 0) > 0)
    }

    @Test func hiddenItems() throws {
        let fixture = try ListingFixture()
        try fixture.file(".dotfile", "x")
        try fixture.file("flagged", "x")
        try fixture.file("visible", "x")
        var flagged = URL(fileURLWithPath: fixture.path("flagged"))
        var values = URLResourceValues()
        values.isHidden = true
        try flagged.setResourceValues(values)

        #expect(try FileItemReader.read(fixture.url(".dotfile")).isHidden)
        #expect(try FileItemReader.read(fixture.url("flagged")).isHidden)
        #expect(try !FileItemReader.read(fixture.url("visible")).isHidden)
    }

    @Test func lockedFile() throws {
        let fixture = try ListingFixture()
        try fixture.file("locked.txt", "x")
        #expect(try !FileItemReader.read(fixture.url("locked.txt")).isLocked)
        try fixture.setLocked(true, "locked.txt")
        #expect(try FileItemReader.read(fixture.url("locked.txt")).isLocked)
        try fixture.setLocked(false, "locked.txt")
        #expect(try !FileItemReader.read(fixture.url("locked.txt")).isLocked)
    }

    @Test func tagsAndLabel() throws {
        let fixture = try ListingFixture()
        try fixture.file("tagged.txt", "x")
        try fixture.setTags(["Red", "A Custom Tag"], on: "tagged.txt")
        let item = try FileItemReader.read(fixture.url("tagged.txt"))
        #expect(item.tags == ["Red", "A Custom Tag"])
        #expect(item.labelNumber == 6)        // the system's label number for Red

        try fixture.setTags([], on: "tagged.txt")
        let cleared = try FileItemReader.read(fixture.url("tagged.txt"))
        #expect(cleared.tags.isEmpty)
        #expect(cleared.labelNumber == 0)
    }

    @Test func tagsSurviveBecauseTheCloudStateIsAskedSeparately() throws {
        let fixture = try ListingFixture()
        try fixture.file("tagged.txt", "x")
        try fixture.setTags(["Blue"], on: "tagged.txt")
        // The reader's two requests, as it makes them.
        let url = URL(fileURLWithPath: fixture.path("tagged.txt"))
        #expect(try url.resourceValues(forKeys: Set(FileItemReader.keys)).tagNames == ["Blue"])
        let cloud = try url.resourceValues(forKeys: Set(FileItemReader.cloudKeys))
        #expect(cloud.isUbiquitousItem != true)       // a temporary file is not in the cloud
        #expect(try FileItemReader.read(fixture.url("tagged.txt")).cloud == nil)
        #expect(Set(FileItemReader.keys).isDisjoint(with: FileItemReader.cloudKeys))
        // Why they are two: asked together, the tags are lost (macOS 27.0). Printed, not required, so a
        // system that fixes it fails nothing.
        let joined = try URL(fileURLWithPath: fixture.path("tagged.txt"))
            .resourceValues(forKeys: Set(FileItemReader.keys + FileItemReader.cloudKeys))
        print("tags when asked together with the cloud keys: \(joined.tagNames.map { "\($0)" } ?? "nil")")
    }

    @Test func cloudStateMapping() {
        func state(_ isUbiquitous: Bool?, _ status: URLUbiquitousItemDownloadingStatus? = nil, downloading: Bool? = nil,
                   uploading: Bool? = nil, uploaded: Bool? = nil, conflicts: Bool? = nil, shared: Bool? = nil) -> CloudState? {
            FileItemReader.cloudState(isUbiquitous: isUbiquitous, status: status, isDownloading: downloading, isUploading: uploading,
                                      isUploaded: uploaded, hasUnresolvedConflicts: conflicts, isShared: shared)
        }
        // Not synced: no state, whatever else is said.
        #expect(state(nil) == nil)
        #expect(state(false, .current, shared: true) == nil)
        // Synced.
        #expect(state(true, .notDownloaded) == CloudState(download: .notDownloaded))
        #expect(state(true, .downloaded) == CloudState(download: .downloaded))
        #expect(state(true, .current) == CloudState(download: .current))
        #expect(state(true) == CloudState(download: .current))
        #expect(state(true, .notDownloaded, downloading: true)
                == CloudState(download: .notDownloaded, isDownloading: true))
        #expect(state(true, .current, uploading: true, uploaded: false, conflicts: true, shared: true)
                == CloudState(download: .current, isUploading: true, isUploaded: false, hasUnresolvedConflicts: true, isShared: true))
    }

    /// Who shares a shared item: the user when the item is theirs, else its owner by name (no name where
    /// the system gives none).
    @Test func whoSharesAnItemIsTheUserOrItsOwnerByName() {
        var owner = PersonNameComponents()
        owner.givenName = "Adam"
        owner.familyName = "Lee"
        #expect(FileItemReader.sharer(role: .owner, owner: nil) == .me)
        #expect(FileItemReader.sharer(role: .owner, owner: owner) == .me)
        #expect(FileItemReader.sharer(role: .participant, owner: owner) == .other("Adam Lee"))
        #expect(FileItemReader.sharer(role: .participant, owner: nil) == .other(nil))
        #expect(FileItemReader.sharer(role: nil, owner: PersonNameComponents()) == .other(nil))
        // An item on this disk is not shared: nobody is asked, and it has no sharer.
        #expect(FileItemReader.sharerKeys.count == 2)
    }

    @Test func aColonOnDiskIsShownAsASlash() throws {
        let fixture = try ListingFixture()
        try fixture.file("a:b.txt", "x")
        let item = try FileItemReader.read(fixture.url("a:b.txt"))
        #expect(item.name == "a:b.txt")
        #expect(["a/b.txt", "a/b"].contains(item.displayName))
    }

    @Test func readIsFreshEvenThroughAURLThatHasCachedValues() throws {
        let fixture = try ListingFixture()
        let url = try fixture.file("growing.txt", "abc")
        #expect(try FileItemReader.read(url).size == 3)
        // Fill this very URL's cache the way a caller might, then change the file.
        #expect(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == 3)
        try fixture.append("defgh", to: "growing.txt")
        #expect(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == 3)    // the URL's cache is stale…
        #expect(try FileItemReader.read(url).size == 8)                           // …the reader is not
    }

    @Test func theItemsOwnURLCarriesNoCachedValues() throws {
        let fixture = try ListingFixture()
        let item = try FileItemReader.read(try fixture.file("growing.txt", "abc"))
        try fixture.append("defgh", to: "growing.txt")
        // Whoever asks the item's URL later gets what is on disk now, not what the reader saw.
        #expect(try item.url.resourceValues(forKeys: [.fileSizeKey]).fileSize == 8)
    }

    @Test func missingItemThrowsAndIsRecognizedAsMissing() throws {
        let fixture = try ListingFixture()
        #expect(throws: (any Error).self) { try FileItemReader.read(fixture.url("nope")) }
        do {
            _ = try FileItemReader.read(fixture.url("nope"))
        } catch {
            #expect(SystemError.meansMissing(error))
            #expect(ListingFailure(error: error, url: fixture.url("nope")) == .notFound(fixture.url("nope")))
        }
    }

    @Test func theKeysNeverIncludeTheEntryCount() throws {
        // On anything that is not a folder that key makes every value come back nil (macOS 27.0).
        #expect(!FileItemReader.keys.contains(.directoryEntryCountKey))
        #expect(Set(FileItemReader.keys).count == FileItemReader.keys.count)
        let fixture = try ListingFixture()
        let url = try fixture.file("plain.txt", "abc")
        // What the warning rests on, printed rather than required, so a system that fixes it fails nothing.
        let spoiled = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.nameKey, .fileSizeKey, .directoryEntryCountKey])
        print("asking a file for its entry count: name \(spoiled.name ?? "nil"), size \(spoiled.fileSize.map(String.init) ?? "nil")")
        // With the reader's own keys the same file answers in full.
        let whole = try URL(fileURLWithPath: url.path).resourceValues(forKeys: Set(FileItemReader.keys))
        #expect(whole.name == "plain.txt" && whole.fileSize == 3)
    }

    @Test func mappingAloneNeedsNoDisk() {
        let url = URL(fileURLWithPath: "/nowhere/at all/a:b.pdf")
        // Nothing read: the name comes from the URL, everything else is "no value".
        let bare = FileItemReader.item(url, values: URLResourceValues())
        #expect(bare.url == url)
        #expect(bare.name == "a:b.pdf")
        #expect(bare.displayName == "a/b.pdf")
        #expect(!bare.isDirectory && !bare.isHidden && !bare.isLocked)
        #expect(bare.size == nil && bare.allocatedSize == nil)
        #expect(bare.created == nil && bare.modified == nil && bare.added == nil)
        #expect(bare.contentType == nil && bare.kind == nil)
        #expect(bare.tags.isEmpty && bare.labelNumber == 0)
        #expect(bare.cloud == nil && bare.identity == nil)

        var values = URLResourceValues()
        values.name = "Report.pdf"
        values.isHidden = true
        values.isUserImmutable = true
        values.labelNumber = 4
        values.creationDate = Date(timeIntervalSince1970: 1_000)
        values.contentModificationDate = Date(timeIntervalSince1970: 2_000)
        let item = FileItemReader.item(url, values: values)
        #expect(item.name == "Report.pdf")
        #expect(item.displayName == "Report.pdf")
        #expect(item.isHidden && item.isLocked)
        #expect(item.labelNumber == 4)
        #expect(item.created == Date(timeIntervalSince1970: 1_000))
        #expect(item.modified == Date(timeIntervalSince1970: 2_000))
    }

    @Test func failuresFromErrorNumbers() {
        let url = URL(fileURLWithPath: "/x")
        #expect(ListingFailure(errno: ENOENT, url: url) == .notFound(url))
        #expect(ListingFailure(errno: ENOTDIR, url: url) == .notAFolder(url))
        #expect(ListingFailure(errno: EACCES, url: url) == .noPermission(url))
        #expect(ListingFailure(errno: EPERM, url: url) == .noPermission(url))
        #expect(ListingFailure(errno: EIO, url: url) == .other(String(cString: strerror(EIO))))
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
                              userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))])
        #expect(ListingFailure(error: wrapped, url: url) == .noPermission(url))
        #expect(ListingFailure(error: NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError), url: url) == .notFound(url))
        #expect(ListingFailure(error: NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError), url: url) == .noPermission(url))
    }
}
