import Foundation
import Testing
@testable import ExplorerCore

/// A listing reads a folder's items asking the system only for what the cheap facts do not tell
/// (`FileItemReader.FolderReader`). Every item must come out exactly as it does when it is read alone, with
/// everything asked for.
@Suite struct FolderReaderTests {
    /// What differs between two items, by the name of what it is.
    static func differences(_ listed: FileItem, _ alone: FileItem) -> [String] {
        var found: [String] = []
        if listed.url != alone.url { found.append("url") }
        if listed.name != alone.name { found.append("name") }
        if listed.displayName != alone.displayName { found.append("displayName") }
        if listed.kind != alone.kind { found.append("kind") }
        if listed.tags != alone.tags { found.append("tags") }
        if listed.cloud != alone.cloud { found.append("cloud") }
        if listed.contentType != alone.contentType { found.append("contentType") }
        if listed.labelNumber != alone.labelNumber { found.append("labelNumber") }
        if listed.identity != alone.identity { found.append("identity") }
        if found.isEmpty, listed != alone { found.append("something else") }
        return found
    }

    /// The items of `folder` as a listing reads them, and each of them read with everything asked for, as
    /// listings did before: the folder walked with every key fetched, and each item made by `item(reading:)`.
    static func both(_ folder: URL) -> [(listed: FileItem, alone: FileItem?)] {
        var listed: [FileItem] = []
        _ = DirectoryLister.list(folder, isCancelled: { false }, onBatch: { listed += $0 })
        var whole: [String: FileItem] = [:]
        if let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: FileItemReader.keys,
                                                       options: [.skipsSubdirectoryDescendants, .skipsPackageDescendants], errorHandler: nil) {
            for case let url as URL in walker {
                if let item = try? FileItemReader.item(reading: url) { whole[item.url.path] = item }
            }
        }
        return listed.map { ($0, whole[$0.url.path]) }
    }

    @Test func aListingReadsEveryItemAsItIsReadAlone() throws {
        let fixture = try ListingFixture()
        let root = fixture.root
        func file(_ name: String, _ text: String = "x") throws -> URL {
            let url = root.appendingPathComponent(name)
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        // Plain files of several kinds, the same kind under two extensions, and odd names.
        for name in ["notes.txt", "more.txt", "LOUD.TXT", "page.html", "page.htm", "data.json", "table.csv", "picture.png", "no extension",
                     "unknown.zzqq", "another.zzqq", "two.dots.tar.gz", ".hidden", "a:b.txt", "slash:in:name",
                     "caf\u{00E9}.txt", "nai\u{0308}ve.txt", "\u{1F600} smile.txt", "trailing space .txt", "a\u{00A0}b \u{00D7} c.txt", "\u{0141}\u{00F3}d\u{017A}.txt",
                     // Names the system shows otherwise than they are on disk: starting in Hebrew or Arabic, and a line break.
                     "\u{05E9}\u{05DC}\u{05D5}\u{05DD}.txt", "\u{0645}\u{0644}\u{0641}.txt", "report \u{05E9}\u{05DC}.txt", "two\nlines.txt", "tab\there.txt",
                     "\u{6587}\u{4EF6}.txt", "\u{0444}\u{0430}\u{0439}\u{043B}.txt"] {
            _ = try file(name)
        }
        // A file that hides its extension, and one with tags, and one with another attribute and no tags.
        var hides = try file("hides its extension.txt")
        var hidden = URLResourceValues()
        hidden.hasHiddenExtension = true
        try hides.setResourceValues(hidden)
        let tagged = try file("tagged.txt")
        try (tagged as NSURL).setResourceValue(["Red", "Work"], forKey: .tagNamesKey)
        let marked = try file("marked.txt")
        #expect(setxattr(marked.path, "com.example.note", "x", 1, 0, 0) == 0)
        // A locked file and an empty one.
        let locked = try file("locked.txt")
        #expect(chflags(locked.path, UInt32(UF_IMMUTABLE)) == 0)
        FileManager.default.createFile(atPath: root.appendingPathComponent("empty.pdf").path, contents: nil)
        // Folders: plain, one that asks for a localized name, a package, an app, and one with a tag.
        for name in ["Folder", "Other Folder", "Shown.localized", "Bundle.bundle", "Text.rtfd", "Thing.app/Contents/MacOS"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try (root.appendingPathComponent("Other Folder") as NSURL).setResourceValue(["Blue"], forKey: .tagNamesKey)
        // Links: to a file, to a folder, and to nothing.
        try FileManager.default.createSymbolicLink(atPath: fixture.path + "/link to notes", withDestinationPath: fixture.path + "/notes.txt")
        try FileManager.default.createSymbolicLink(atPath: fixture.path + "/link to folder", withDestinationPath: fixture.path + "/Folder")
        try FileManager.default.createSymbolicLink(atPath: fixture.path + "/link to nothing", withDestinationPath: fixture.path + "/gone")

        let read = Self.both(root)
        #expect(read.count == 42, "\(read.count) items")
        for (listed, alone) in read {
            let alone = try #require(alone, "\(listed.name) could not be read alone")
            #expect(listed == alone, "\(listed.name): \(Self.differences(listed, alone))")
        }
        // What the cases were for is there to be compared.
        func item(_ name: String) throws -> FileItem { try #require(read.first { $0.listed.name == name }?.listed, "no \(name)") }
        #expect(try item("tagged.txt").tags == ["Red", "Work"] && item("marked.txt").tags.isEmpty && item("Other Folder").tags == ["Blue"])
        #expect(try item("hides its extension.txt").displayName == "hides its extension")
        #expect(try item("a:b.txt").displayName == "a/b.txt" && item("slash:in:name").displayName == "slash/in/name")
        // The system's own doing, which a listing must not undo: marks around a name that starts in Hebrew, "?" for a line break.
        #expect(try item("\u{05E9}\u{05DC}\u{05D5}\u{05DD}.txt").displayName != "\u{05E9}\u{05DC}\u{05D5}\u{05DD}.txt")
        #expect(try item("two\nlines.txt").displayName == "two?lines.txt")
        #expect(FileItemReader.FolderReader.isShownAsItIs("Report 2024 (final) caf\u{00E9}.pdf"))
        #expect(!FileItemReader.FolderReader.isShownAsItIs("two\nlines.txt") && !FileItemReader.FolderReader.isShownAsItIs("\u{05E9}.txt"))
        #expect(!FileItemReader.FolderReader.isShownAsItIs("nai\u{0308}ve.txt") && !FileItemReader.FolderReader.isShownAsItIs("\u{1F600}.txt"))
        #expect(try item("notes.txt").kind != nil && item("notes.txt").kind == item("more.txt").kind)
        #expect(try item("unknown.zzqq").kind == item("another.zzqq").kind)
        #expect(try item("Folder").kind != nil && item("Thing.app").isApplication)
        #expect(try item("locked.txt").isLocked && item("link to notes").isSymbolicLink)
        #expect(read.allSatisfy { $0.listed.cloud == nil })
    }

    /// A bare program the system takes for an application is shown with ".app" after its name: asked of the
    /// system, like every application's name. (Found by comparing 400,000 items of a Mac's folders; it was the
    /// one item a listing showed otherwise than a read of everything did.)
    @Test func aBareProgramTakenForAnApplicationIsShownAsTheSystemShowsIt() throws {
        let folder = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/SafariSafeBrowsing.framework/Versions/A", isDirectory: true)
        let read = Self.both(folder)
        guard let found = read.first(where: { $0.listed.isApplication && !$0.listed.isDirectory }) else { return }
        #expect(found.listed == found.alone, "\(Self.differences(found.listed, found.alone ?? found.listed))")
        #expect(found.listed.displayName != found.listed.name)
    }

    /// The same over real folders of this Mac's system, which hold what no fixture has: apps under names of
    /// their own, system folders shown under localized names, and thousands of kinds.
    @Test func aListingReadsSystemFoldersAsTheyAreReadAlone() throws {
        var compared = 0
        for path in ["/Applications", "/System/Applications", "/System/Library/CoreServices", "/Library", "/usr/bin", "/System/Library/Fonts",
                     "/System/Library/PreferencePanes", "/Applications/Utilities", "/System/Applications/Utilities", "/", "/Users", "/Library/Application Support"] {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            guard FileManager.default.fileExists(atPath: path) else { continue }
            for (listed, alone) in Self.both(folder) {
                // An item that went away between the two reads says nothing.
                guard let alone else { continue }
                compared += 1
                #expect(listed == alone, "\(path): a \(listed.contentType?.identifier ?? "?") item: \(Self.differences(listed, alone))")
            }
        }
        #expect(compared > 1000, "only \(compared) items compared")
    }
}
