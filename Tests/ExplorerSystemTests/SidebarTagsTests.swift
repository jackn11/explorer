import Foundation
import Testing
@testable import ExplorerSystem

/// Archives shaped like Finder's tag list file, built here; the real file is never read by these tests.
enum TagArchive {
    /// One tag entry as Finder stores it. `label` nil: no colour. `showing` nil: the key is absent, as it
    /// is for tags whose sidebar box is ticked.
    static func item(_ name: String?, label: Any? = nil, showing: Bool? = nil, hidden: Bool = false, visibility: Int = 0) -> [String: Any] {
        var custom: [String: Any] = ["com.apple.LSSharedFileList.ItemIsHidden": hidden, "kLSSharedTagFileListItemPinned": false]
        if let label { custom["kLSSharedTagFileListItemLabel"] = label }
        if let showing { custom["kLSSharedTagFileListItemShowing"] = showing }
        var item: [String: Any] = [
            "Bookmark": Data("book-placeholder".utf8),
            "CustomItemProperties": custom,
            "uuid": UUID().uuidString,
            "visibility": visibility,
        ]
        if let name { item["Name"] = name }
        return item
    }

    static func data(_ items: [Any]) throws -> Data {
        let root: NSDictionary = ["items": items, "properties": ["Version": 4]]
        return try NSKeyedArchiver.archivedData(withRootObject: root, requiringSecureCoding: true)
    }

    static func write(_ items: [Any], to folder: URL) throws {
        try data(items).write(to: folder.appendingPathComponent(SidebarTags.fileName), options: .atomic)
    }
}

@Suite struct SidebarTagsTests {
    @Test func tagsWithAndWithoutColours() throws {
        let data = try TagArchive.data([
            TagArchive.item("Urgent", label: 6),
            TagArchive.item("Plain"),
            TagArchive.item("Calm", label: 4),
            TagArchive.item("Grey Area", label: 1),
            TagArchive.item("Citrus", label: 7),
        ])
        #expect(try SidebarTags.decode(data) == [
            SidebarTag(name: "Urgent", colorIndex: 6),
            SidebarTag(name: "Plain", colorIndex: 0),
            SidebarTag(name: "Calm", colorIndex: 4),
            SidebarTag(name: "Grey Area", colorIndex: 1),
            SidebarTag(name: "Citrus", colorIndex: 7),
        ])
    }

    @Test func hiddenTagsAreMarked() throws {
        let data = try TagArchive.data([
            TagArchive.item("Shown", label: 2),
            TagArchive.item("ExplicitlyShown", label: 2, showing: true),
            TagArchive.item("BoxUnticked", label: 3, showing: false),
            TagArchive.item("HiddenItem", hidden: true),
            TagArchive.item("HiddenEntry", visibility: 1),
        ])
        let tags = try SidebarTags.decode(data)
        #expect(tags.map(\.name) == ["Shown", "ExplicitlyShown", "BoxUnticked", "HiddenItem", "HiddenEntry"])
        #expect(tags.map(\.isVisible) == [true, true, false, false, false])
        #expect(tags[2].colorIndex == 3)
    }

    @Test func oddEntriesAreSkippedOrTamed() throws {
        let data = try TagArchive.data([
            TagArchive.item("Good", label: 5),
            TagArchive.item(nil, label: 5),                 // no name
            TagArchive.item("", label: 5),                  // empty name
            "not a dictionary",
            TagArchive.item("TooBig", label: 12),           // not a colour: no colour
            TagArchive.item("Negative", label: -1),
            TagArchive.item("Wordy", label: "red"),
            TagArchive.item("Good", label: 1),              // a second entry of the same name: the first counts
        ])
        #expect(try SidebarTags.decode(data) == [
            SidebarTag(name: "Good", colorIndex: 5),
            SidebarTag(name: "TooBig", colorIndex: 0),
            SidebarTag(name: "Negative", colorIndex: 0),
            SidebarTag(name: "Wordy", colorIndex: 0),
        ])
        #expect(try SidebarTags.decode(TagArchive.data([])) == [])
    }

    @Test func aMalformedFileIsRefused() throws {
        #expect(throws: SidebarTags.ReadFailure.malformed) { try SidebarTags.decode(Data("this is not an archive".utf8)) }
        #expect(throws: SidebarTags.ReadFailure.malformed) { try SidebarTags.decode(Data()) }
        // An archive of the wrong shape.
        let array = try NSKeyedArchiver.archivedData(withRootObject: ["a", "b"] as NSArray, requiringSecureCoding: true)
        #expect(throws: SidebarTags.ReadFailure.malformed) { try SidebarTags.decode(array) }
        let noItems = try NSKeyedArchiver.archivedData(withRootObject: ["properties": ["Version": 4]] as NSDictionary, requiringSecureCoding: true)
        #expect(throws: SidebarTags.ReadFailure.malformed) { try SidebarTags.decode(noItems) }
        let itemsNotAList = try NSKeyedArchiver.archivedData(withRootObject: ["items": "many"] as NSDictionary, requiringSecureCoding: true)
        #expect(throws: SidebarTags.ReadFailure.malformed) { try SidebarTags.decode(itemsNotAList) }
        // A plain property list that is not a keyed archive.
        let plist = try PropertyListSerialization.data(fromPropertyList: ["items": [["Name": "X"]]], format: .binary, options: 0)
        #expect(throws: SidebarTags.ReadFailure.malformed) { try SidebarTags.decode(plist) }
    }

    @Test func onlyPlainClassesAreDecoded() throws {
        // A well-formed archive that holds an object of a class the real file never uses.
        let root: NSDictionary = ["items": [["Name": "X", "Extra": NSURL(fileURLWithPath: "/tmp")] as NSDictionary]]
        let data = try NSKeyedArchiver.archivedData(withRootObject: root, requiringSecureCoding: true)
        #expect(throws: SidebarTags.ReadFailure.malformed) { try SidebarTags.decode(data) }
    }

    @Test func theStandardLabelsComeInFindersOrder() {
        let tags = SidebarTags.standardLabels(from: Sample.labels)
        #expect(tags.map(\.name) == ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"])
        #expect(tags.map(\.colorIndex) == [6, 7, 5, 2, 4, 3, 1])
        #expect(tags.allSatisfy { $0.isVisible })
        // The system's names are used as given (another language, say).
        let other = SidebarTags.standardLabels(from: ["Aucune", "Gris", "Vert", "Violet", "Bleu", "Jaune", "Rouge", "Orange"])
        #expect(other.map(\.name) == ["Rouge", "Orange", "Jaune", "Vert", "Bleu", "Violet", "Gris"])
        // Missing or empty names fall back to Finder's English ones.
        #expect(SidebarTags.standardLabels(from: []).map(\.name) == ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"])
        #expect(SidebarTags.standardLabels(from: ["", "", "Vert"]).map(\.name) == ["Red", "Orange", "Yellow", "Vert", "Blue", "Purple", "Gray"])
    }

    @Test func readingTheFileFromAFolder() throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        try TagArchive.write([TagArchive.item("One", label: 2), TagArchive.item("Two", showing: false)], to: folder.url)
        let expected = [SidebarTag(name: "One", colorIndex: 2), SidebarTag(name: "Two", colorIndex: 0, isVisible: false)]
        #expect(try SidebarTags.read(folder: folder.url) == expected)
        #expect(SidebarTags.load(folder: folder.url, labels: Sample.labels) == expected)
    }

    @Test func aMissingFolderOrFileGivesTheSevenStandardLabels() throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let standard = SidebarTags.standardLabels(from: Sample.labels)
        #expect(standard.count == 7)
        // The folder exists but holds no tag file.
        #expect(throws: SidebarTags.ReadFailure.unreadable) { try SidebarTags.read(folder: folder.url) }
        #expect(SidebarTags.load(folder: folder.url, labels: Sample.labels) == standard)
        // The folder itself is missing.
        let missing = folder.url.appendingPathComponent("no-such-folder", isDirectory: true)
        #expect(throws: SidebarTags.ReadFailure.unreadable) { try SidebarTags.read(folder: missing) }
        #expect(SidebarTags.load(folder: missing, labels: Sample.labels) == standard)
    }

    @Test func aDamagedFileGivesTheSevenStandardLabels() throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        try Data("damaged".utf8).write(to: folder.url.appendingPathComponent(SidebarTags.fileName))
        #expect(throws: SidebarTags.ReadFailure.malformed) { try SidebarTags.read(folder: folder.url) }
        #expect(SidebarTags.load(folder: folder.url, labels: Sample.labels) == SidebarTags.standardLabels(from: Sample.labels))
    }

    @Test func theFinderFolderIsTheSharedFileListFolder() {
        #expect(SidebarTags.finderFolder.lastPathComponent == "com.apple.sharedfilelist")
        #expect(SidebarTags.finderFolder.deletingLastPathComponent().lastPathComponent == "Application Support")
        #expect(SidebarTags.fileName == "com.apple.LSSharedFileList.ProjectsItems.sfl4")
    }
}

/// The watcher that tells the store the tag file changed.
@Suite struct FolderChangeWatcherTests {
    /// Counts calls from the watcher's queue.
    private final class Counter: @unchecked Sendable {
        // `@unchecked Sendable`: `value` is read and written under `lock`.
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    private func wait(for counter: Counter, toPass count: Int) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while counter.count <= count {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    /// A watcher on `list.sfl4` in a new folder, with the file already there and already being watched.
    private func watching(_ folder: TestFolder, _ counter: Counter) async throws -> FolderChangeWatcher {
        try Data("one".utf8).write(to: folder.url.appendingPathComponent("list.sfl4"))
        let url = folder.url
        let made = await offMain { FolderChangeWatcher(folder: url, fileName: "list.sfl4", onChange: { counter.increment() }) }
        return try #require(made)
    }

    @Test func reportsAFileReplacedByANewOne() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let counter = Counter()
        let watcher = try await watching(folder, counter)
        defer { watcher.cancel() }
        // The way the system's list service writes: a new file renamed over the old one.
        try Data("two".utf8).write(to: folder.url.appendingPathComponent("list.sfl4"), options: .atomic)
        #expect(await wait(for: counter, toPass: 0))
    }

    @Test func reportsAFileRewrittenInPlace() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let counter = Counter()
        let watcher = try await watching(folder, counter)
        defer { watcher.cancel() }
        // Nothing changes in the folder itself here: only the watch on the file can see this.
        let handle = try FileHandle(forWritingTo: folder.url.appendingPathComponent("list.sfl4"))
        try handle.write(contentsOf: Data("three".utf8))
        try handle.close()
        #expect(await wait(for: counter, toPass: 0))
    }

    @Test func reportsAFileThatAppears() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let counter = Counter()
        let url = folder.url
        let made = await offMain { FolderChangeWatcher(folder: url, fileName: "list.sfl4", onChange: { counter.increment() }) }
        let watcher = try #require(made)
        defer { watcher.cancel() }
        // Right away: everything from the moment the watcher exists counts.
        try Data("new".utf8).write(to: folder.url.appendingPathComponent("list.sfl4"))
        #expect(await wait(for: counter, toPass: 0))
        // The file that appeared is watched from then on.
        try? await Task.sleep(for: .milliseconds(100))
        let seen = counter.count
        let handle = try FileHandle(forWritingTo: folder.url.appendingPathComponent("list.sfl4"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("more".utf8))
        try handle.close()
        #expect(await wait(for: counter, toPass: seen))
    }

    @Test func otherFilesInTheFolderAreNotReported() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let counter = Counter()
        let watcher = try await watching(folder, counter)
        defer { watcher.cancel() }
        // Finder's folder holds other lists that change all day; they are not the tag list.
        try Data("recent".utf8).write(to: folder.url.appendingPathComponent("other.sfl4"), options: .atomic)
        try Data("recent again".utf8).write(to: folder.url.appendingPathComponent("other.sfl4"), options: .atomic)
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("other.sfl4"))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(counter.count == 0)
        // The watched file going away is reported.
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("list.sfl4"))
        #expect(await wait(for: counter, toPass: 0))
    }

    @Test func aFolderThatCannotBeOpenedGivesNoWatcher() throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let missing = folder.url.appendingPathComponent("absent", isDirectory: true)
        let watcher = FolderChangeWatcher(folder: missing, fileName: "x", onChange: {})
        #expect(watcher == nil)
    }

    @Test func nothingIsReportedAfterCancel() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let counter = Counter()
        let watcher = try await watching(folder, counter)
        watcher.cancel()
        try Data("late".utf8).write(to: folder.url.appendingPathComponent("list.sfl4"), options: .atomic)
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("list.sfl4"))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(counter.count == 0)
    }
}
