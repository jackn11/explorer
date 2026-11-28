import Foundation
import Testing
@testable import ExplorerCore

/// Holds what a client of a source would: every event, and the items those events add up to. It also notes
/// every breach of the contract in `ItemSource.swift` it can see (an item added twice, one removed or
/// updated that was never delivered).
@MainActor final class SourceLog {
    let source: DirectorySource
    private(set) var events: [ItemSourceEvent] = []
    /// The items delivered and not removed, by their exact URL.
    private(set) var items: [URL: FileItem] = [:]
    private(set) var problems: [String] = []

    init(_ url: URL, eventNames: DirectorySource.EventNames = .asReported) {
        source = DirectorySource(url: url, eventNames: eventNames)
    }

    func start() {
        source.start { [weak self] event in self?.record(event) }
    }

    private func record(_ event: ItemSourceEvent) {
        if events.isEmpty, kind(event) != "reset" { problems.append("first event is not .reset") }
        events.append(event)
        switch event {
        case .reset, .failed:
            items = [:]
        case .added(let added):
            if added.isEmpty { problems.append("empty .added") }
            for item in added {
                if items[item.url] != nil { problems.append("added twice: \(item.name)") }
                items[item.url] = item
            }
        case .removed(let urls):
            if urls.isEmpty { problems.append("empty .removed") }
            for url in urls where items.removeValue(forKey: url) == nil {
                problems.append("removed what was never delivered: \(url.lastPathComponent)")
            }
        case .updated(let updated):
            if updated.isEmpty { problems.append("empty .updated") }
            for item in updated {
                if items[item.url] == nil { problems.append("updated what was never delivered: \(item.name)") }
                if items[item.url] == item { problems.append("updated without a change: \(item.name)") }
                items[item.url] = item
            }
        case .finishedInitialLoad, .relocated:
            break
        }
    }

    func kind(_ event: ItemSourceEvent) -> String {
        switch event {
        case .reset: return "reset"
        case .added: return "added"
        case .removed: return "removed"
        case .updated: return "updated"
        case .finishedInitialLoad: return "finished"
        case .failed: return "failed"
        case .relocated: return "relocated"
        }
    }

    /// The kinds of the events from `mark` on, with runs of the same kind folded into one.
    func kinds(from mark: Int = 0) -> [String] {
        var folded: [String] = []
        for event in events.dropFirst(mark) where folded.last != kind(event) { folded.append(kind(event)) }
        return folded
    }

    var names: Set<String> { Set(items.values.map(\.name)) }

    func item(named name: String) -> FileItem? {
        items.values.first { $0.name == name }
    }

    /// True once the listing that is current (the one after the last `.reset`) has been read to its end.
    var isLoaded: Bool {
        guard let last = events.lastIndex(where: { kind($0) == "reset" }) else { return false }
        return events[last...].contains { kind($0) == "finished" }
    }

    var failures: [ListingFailure] {
        events.compactMap { if case .failed(let failure) = $0 { failure } else { nil } }
    }

    var relocations: [URL] {
        events.compactMap { if case .relocated(let url) = $0 { url } else { nil } }
    }

    func count(of wanted: String, from mark: Int) -> Int {
        events.dropFirst(mark).filter { kind($0) == wanted }.count
    }
}

@MainActor @Suite struct DirectorySourceTests {
    /// A source on `url`, started, with its first listing read to the end and the folder quiet.
    private func loaded(_ url: URL, eventNames: DirectorySource.EventNames = .asReported) async -> SourceLog {
        let log = SourceLog(url, eventNames: eventNames)
        log.start()
        #expect(await waitUntil { log.isLoaded })
        // Let the events about how the fixture was made pass (the stream can deliver what happened just
        // before it started; they change nothing, and must not be taken for the test's own).
        await wait(seconds: 0.5)
        return log
    }

    @Test func theFirstReadDeliversTheFolder() async throws {
        let fixture = try ListingFixture()
        try fixture.file("plain.txt", "abc")
        try fixture.file(".hidden", "x")
        try fixture.folder("Folder")
        try fixture.file("Folder/inside.txt", "x")
        try fixture.application("Tool.app")
        try fixture.symbolicLink("link", to: "Folder")
        let log = await loaded(fixture.root)
        defer { log.source.stop() }

        #expect(log.kinds() == ["reset", "added", "finished"])
        #expect(log.names == ["plain.txt", ".hidden", "Folder", "Tool.app", "link"])     // hidden included, nothing below
        #expect(log.names == (try fixture.names()))
        #expect(log.problems.isEmpty, "\(log.problems)")
        for item in log.items.values {
            #expect(item.url.deletingLastPathComponent().path == fixture.path)
            #expect(try FileItemReader.read(item.url) == item)
        }
        #expect(log.source.url == fixture.root)
    }

    @Test func eachChangeOnDiskBecomesTheRightEvent() async throws {
        let fixture = try ListingFixture()
        try fixture.file("keep.txt", "abc")
        try fixture.file("old.txt", "abc")
        let log = await loaded(fixture.root)
        defer { log.source.stop() }
        let kept = try #require(log.item(named: "keep.txt"))

        // Created.
        var mark = log.events.count
        try fixture.file("new.txt", "hello")
        #expect(await waitUntil { log.item(named: "new.txt") != nil })
        #expect(log.kinds(from: mark) == ["added"])
        let created = try #require(log.item(named: "new.txt"))
        #expect(created == (try FileItemReader.read(fixture.url("new.txt"))))
        #expect(created.size == 5)

        // Written in place: an update, with the new size, under the same URL.
        await wait(seconds: 0.4)
        mark = log.events.count
        try fixture.append(" world", to: "new.txt")
        #expect(await waitUntil { log.item(named: "new.txt")?.size == 11 })
        #expect(log.kinds(from: mark) == ["updated"])
        #expect(log.item(named: "new.txt")?.url == created.url)

        // Tags.
        await wait(seconds: 0.4)
        mark = log.events.count
        try fixture.setTags(["Purple", "Other"], on: "new.txt")
        #expect(await waitUntil { log.item(named: "new.txt")?.tags == ["Purple", "Other"] })
        #expect(log.kinds(from: mark) == ["updated"])

        // Locked.
        await wait(seconds: 0.4)
        try fixture.setLocked(true, "new.txt")
        #expect(await waitUntil { log.item(named: "new.txt")?.isLocked == true })
        try fixture.setLocked(false, "new.txt")
        #expect(await waitUntil { log.item(named: "new.txt")?.isLocked == false })

        // Renamed: the old URL goes, the new item comes, in that order.
        await wait(seconds: 0.4)
        mark = log.events.count
        try fixture.rename("old.txt", to: "renamed.txt")
        #expect(await waitUntil { log.names.contains("renamed.txt") && !log.names.contains("old.txt") })
        #expect(log.kinds(from: mark) == ["removed", "added"])

        // Deleted.
        await wait(seconds: 0.4)
        mark = log.events.count
        try fixture.remove("renamed.txt")
        #expect(await waitUntil { !log.names.contains("renamed.txt") })
        #expect(log.kinds(from: mark) == ["removed"])

        // A folder created, then replaced by a file of the same name: another item, not an update.
        await wait(seconds: 0.4)
        try fixture.folder("thing")
        #expect(await waitUntil { log.item(named: "thing")?.isDirectory == true })
        let asFolder = try #require(log.item(named: "thing"))
        #expect(asFolder.url.hasDirectoryPath)
        await wait(seconds: 0.4)
        mark = log.events.count
        try fixture.remove("thing")
        try fixture.file("thing", "now a file")
        #expect(await waitUntil { log.item(named: "thing")?.isDirectory == false })
        #expect(log.kinds(from: mark).contains("removed") && log.kinds(from: mark).contains("added"))
        #expect(!log.kinds(from: mark).contains("updated"))

        await wait(seconds: 1.0)
        #expect(log.names == (try fixture.names()))
        // What was not touched was never mentioned again.
        #expect(log.item(named: "keep.txt") == kept)
        #expect(log.problems.isEmpty, "\(log.problems)")
        #expect(log.failures.isEmpty)
    }

    @Test func aFileSavedOverItselfIsAnUpdate() async throws {
        let fixture = try ListingFixture()
        try fixture.file("document.txt", "first")
        let log = await loaded(fixture.root)
        defer { log.source.stop() }
        let before = try #require(log.item(named: "document.txt"))

        // A safe save: written under a temporary name next to the file, then renamed over it.
        try Data("second, longer".utf8).write(to: URL(fileURLWithPath: fixture.path("document.txt")), options: .atomic)
        #expect(await waitUntil { log.item(named: "document.txt")?.size == 14 })
        let after = try #require(log.item(named: "document.txt"))
        #expect(after.url == before.url)
        #expect(after.identity != before.identity)       // it is another file now, under the same name
        await wait(seconds: 1.0)
        #expect(log.names == ["document.txt"])           // the temporary file is not left in the list
        #expect(log.problems.isEmpty, "\(log.problems)")
    }

    @Test func aRenameThatOnlyChangesCase() async throws {
        let fixture = try ListingFixture()
        try fixture.file("name.txt", "x")
        let log = await loaded(fixture.root)
        defer { log.source.stop() }

        try fixture.rename("name.txt", to: "NAME.txt")
        #expect(await waitUntil { log.names == ["NAME.txt"] })
        await wait(seconds: 1.0)
        #expect(log.names == ["NAME.txt"])
        #expect(log.items.count == 1)
        #expect(log.problems.isEmpty, "\(log.problems)")
    }

    @Test func aBurstOfCreatesIsGatheredIntoAFewEvents() async throws {
        let fixture = try ListingFixture()
        try fixture.file("before.txt", "x")
        let log = await loaded(fixture.root)
        defer { log.source.stop() }
        let mark = log.events.count

        let start = ContinuousClock.now
        try fixture.emptyFiles(500, prefix: "burst ")
        let creating = milliseconds(since: start)
        #expect(await waitUntil { log.items.count == 501 })
        let arrived = milliseconds(since: start)
        // Wait out the check that follows a quiet folder, then look again.
        await wait(seconds: 1.5)

        let added = log.count(of: "added", from: mark)
        print("burst: 500 files created in \(Int(creating)) ms were all listed \(Int(arrived)) ms after the first, in \(added) .added events")
        #expect(log.names == (try fixture.names()))
        #expect(log.items.count == 501)
        #expect(added >= 1 && added <= 12)
        #expect(log.kinds(from: mark) == ["added"])
        #expect(log.problems.isEmpty, "\(log.problems)")
    }

    @Test func aBurstOfEverythingEndsWithExactlyWhatIsOnDisk() async throws {
        let fixture = try ListingFixture()
        try fixture.emptyFiles(300, prefix: "old ")
        let log = await loaded(fixture.root)
        defer { log.source.stop() }

        for index in 0..<300 {
            switch index % 3 {
            case 0: try fixture.remove("old \(index)")
            case 1: try fixture.rename("old \(index)", to: "moved \(index)")
            default: try fixture.append("data", to: "old \(index)")
            }
            if index % 2 == 0 { try fixture.file("new \(index)", "x") }
        }
        let expected = try fixture.names()
        #expect(expected.count == 350)
        #expect(await waitUntil { log.names == expected && log.items.values.filter { $0.name.hasPrefix("old ") }.allSatisfy { $0.size == 4 } })
        await wait(seconds: 1.5)
        #expect(log.names == expected)
        #expect(log.items.count == expected.count)
        for item in log.items.values {
            #expect(try FileItemReader.read(item.url) == item, "\(item.name)")
        }
        #expect(log.problems.isEmpty, "\(log.problems)")
    }

    @Test func changesWhileTheFolderIsBeingReadAreNotLost() async throws {
        let fixture = try ListingFixture()
        try fixture.emptyFiles(3000)
        let log = SourceLog(fixture.root)
        log.start()
        defer { log.source.stop() }
        // Change things while the first read is under way (it takes a few hundred milliseconds).
        #expect(await waitUntil { log.events.count >= 2 })
        for index in 0..<200 {
            try fixture.file("during \(index)", "x")
            try fixture.remove("file \(index)")
            try fixture.append("grown", to: "file \(2999 - index)")
            if index % 20 == 0 { await Task.yield() }
        }
        let expected = try fixture.names()
        #expect(expected.count == 3000)
        #expect(await waitUntil(timeout: 20) {
            log.isLoaded && log.names == expected
                && (2800..<3000).allSatisfy { log.item(named: "file \($0)")?.size == 5 }
        })
        await wait(seconds: 1.5)
        #expect(log.names == expected)
        #expect(log.items.count == 3000)
        #expect(log.kinds().prefix(2) == ["reset", "added"])
        #expect(log.count(of: "finished", from: 0) == 1)
        #expect(log.problems.isEmpty, "\(log.problems.prefix(5))")
    }

    @Test func aBusySubfolderProducesNoEventsAtAll() async throws {
        let fixture = try ListingFixture()
        try fixture.file("top.txt", "x")
        try fixture.folder("sub/deep")
        let log = await loaded(fixture.root)
        defer { log.source.stop() }
        let mark = log.events.count
        let before = log.items
        let lostBefore = await log.source.watcherStatistics()?.lostEvents ?? 0

        try fixture.emptyFiles(3000, in: "sub")
        try fixture.emptyFiles(500, in: "sub/deep")
        for index in 0..<200 { try fixture.remove("sub/file \(index)") }
        await wait(seconds: 2.0)

        let statistics = try #require(await log.source.watcherStatistics())
        let since = Array(log.events.dropFirst(mark))
        if statistics.lostEvents == lostBefore {
            // The system named every change, all of them below `sub`: nothing at all is reported.
            #expect(since.isEmpty, "\(log.kinds(from: mark))")
            #expect(log.items == before)
            #expect(statistics.events >= 3700)       // the stream did deliver them; the filter kept them out
        } else {
            // The exception is the system's doing. When the Mac is busy it loses single events and says
            // that everything below a path may have changed. The source then has to look: at `sub` itself
            // (a change of its own may be among what was lost), or at the whole folder. Either way all it
            // can find is that `sub` has a new date. Nothing about the files below is ever reported.
            for event in since {
                guard case .updated(let items) = event, items.map(\.name) == ["sub"] else {
                    Issue.record("a busy subfolder produced \(log.kind(event))")
                    continue
                }
            }
        }
        #expect(log.names == before.values.reduce(into: Set<String>()) { $0.insert($1.name) })
        #expect(log.item(named: "top.txt") == before.values.first { $0.name == "top.txt" })
        #expect(log.problems.isEmpty, "\(log.problems)")
    }

    @Test func deletingTheFolderFailsAndPuttingItBackStartsOver() async throws {
        let fixture = try ListingFixture()
        let url = try fixture.folder("Watched")
        try fixture.file("Watched/a.txt", "x")
        let log = await loaded(url)
        defer { log.source.stop() }
        #expect(log.names == ["a.txt"])

        var mark = log.events.count
        try fixture.remove("Watched")
        #expect(await waitUntil { !log.failures.isEmpty })
        #expect(log.failures == [.notFound(url)])
        // Its contents went first; whether that was still reported before the folder itself went is a
        // matter of timing. Nothing else may be.
        #expect(log.kinds(from: mark).last == "failed")
        #expect(Set(log.kinds(from: mark)).isSubset(of: ["removed", "failed"]))
        #expect(log.items.isEmpty)

        mark = log.events.count
        try fixture.folder("Watched")
        try fixture.file("Watched/b.txt", "x")
        #expect(await waitUntil { log.isLoaded && log.names == ["b.txt"] })
        #expect(log.kinds(from: mark).first == "reset")
        #expect(log.kinds(from: mark).contains("finished"))
        #expect(log.failures.count == 1)
        #expect(log.problems.isEmpty, "\(log.problems)")
    }

    @Test func renamingTheFolderRelocatesAndListsAgainFromTheNewPlace() async throws {
        let fixture = try ListingFixture()
        let url = try fixture.folder("Watched")
        try fixture.file("Watched/a.txt", "x")
        try fixture.folder("Watched/Inner")
        let log = await loaded(url)
        defer { log.source.stop() }
        let old = log.items

        let mark = log.events.count
        try fixture.rename("Watched", to: "Renamed")
        let renamed = fixture.url("Renamed", isDirectory: true)
        #expect(await waitUntil { log.relocations == [renamed] && log.isLoaded })
        #expect(log.kinds(from: mark) == ["relocated", "reset", "added", "finished"])
        #expect(log.names == ["a.txt", "Inner"])
        // Every item has a new URL, under the new path.
        for item in log.items.values {
            #expect(item.url.deletingLastPathComponent().path == fixture.path("Renamed"))
            #expect(old[item.url] == nil)
        }
        #expect(log.failures.isEmpty)

        // The folder is still followed in its new place.
        try fixture.file("Renamed/b.txt", "x")
        #expect(await waitUntil { log.names == ["a.txt", "Inner", "b.txt"] })
        #expect(log.item(named: "b.txt")?.url.path == fixture.path("Renamed/b.txt"))
        #expect(log.problems.isEmpty, "\(log.problems)")
    }

    @Test func aFolderReachedThroughALinkIsListedWhereItReallyIs() async throws {
        let fixture = try ListingFixture()
        try fixture.file("a.txt", "x")
        // The temporary directory's own spelling goes through /var, a symbolic link.
        let log = SourceLog(URL(fileURLWithPath: fixture.givenPath, isDirectory: true))
        log.start()
        defer { log.source.stop() }
        #expect(await waitUntil { log.isLoaded })

        #expect(log.kinds() == ["reset", "relocated", "reset", "added", "finished"])
        #expect(log.relocations == [fixture.root])
        #expect(log.item(named: "a.txt")?.url.path == fixture.path("a.txt"))
        #expect(log.problems.isEmpty, "\(log.problems)")
    }

    @Test func aFolderThatIsNotThereFailsAndIsListedWhenItAppears() async throws {
        let fixture = try ListingFixture()
        let url = fixture.url("Later", isDirectory: true)
        let log = SourceLog(url)
        log.start()
        defer { log.source.stop() }
        #expect(await waitUntil { !log.failures.isEmpty })
        #expect(log.kinds() == ["reset", "failed"])
        #expect(log.failures == [.notFound(url)])

        await wait(seconds: 0.3)
        try fixture.folder("Later")
        try fixture.file("Later/a.txt", "x")
        #expect(await waitUntil { log.isLoaded && log.names == ["a.txt"] })
        #expect(log.kinds().starts(with: ["reset", "failed", "reset"]))
        #expect(log.problems.isEmpty, "\(log.problems)")
    }

    @Test func aFileIsNotAFolder() async throws {
        let fixture = try ListingFixture()
        let url = try fixture.file("file.txt", "x")
        let log = SourceLog(url)
        log.start()
        defer { log.source.stop() }
        #expect(await waitUntil { !log.failures.isEmpty })
        #expect(log.kinds() == ["reset", "failed"])
        #expect(log.failures == [.notAFolder(url)])
    }

    @Test func aFolderThatMayNotBeReadFailsUntilItMay() async throws {
        let fixture = try ListingFixture()
        let url = try fixture.folder("Closed")
        try fixture.file("Closed/a.txt", "x")
        #expect(chmod(fixture.path("Closed"), 0) == 0)
        defer { chmod(fixture.path("Closed"), 0o755) }
        let log = SourceLog(url)
        log.start()
        defer { log.source.stop() }
        #expect(await waitUntil { !log.failures.isEmpty })
        #expect(log.kinds() == ["reset", "failed"])
        #expect(log.failures == [.noPermission(url)])

        await wait(seconds: 0.3)
        #expect(chmod(fixture.path("Closed"), 0o755) == 0)
        #expect(await waitUntil { log.isLoaded && log.names == ["a.txt"] })
        #expect(log.kinds() == ["reset", "failed", "reset", "added", "finished"])
    }

    @Test func aFolderThatBecomesUnreadableFailsAndComesBack() async throws {
        let fixture = try ListingFixture()
        let url = try fixture.folder("Open")
        try fixture.file("Open/a.txt", "x")
        let log = await loaded(url)
        defer {
            chmod(fixture.path("Open"), 0o755)
            log.source.stop()
        }

        var mark = log.events.count
        #expect(chmod(fixture.path("Open"), 0) == 0)
        #expect(await waitUntil { !log.failures.isEmpty })
        #expect(log.failures == [.noPermission(url)])
        #expect(log.kinds(from: mark) == ["failed"])
        #expect(log.items.isEmpty)

        await wait(seconds: 0.4)
        mark = log.events.count
        #expect(chmod(fixture.path("Open"), 0o755) == 0)
        #expect(await waitUntil { log.isLoaded && log.names == ["a.txt"] })
        #expect(log.kinds(from: mark) == ["reset", "added", "finished"])
        #expect(log.failures.count == 1)
    }

    @Test func whereChangesAreNotNamedTheFolderIsReadAgain() async throws {
        // As on a network volume changed from another computer: the folder says that its entries changed,
        // nothing says which. Every such change must still be found, by reading the folder and comparing.
        let fixture = try ListingFixture()
        try fixture.file("keep.txt", "abc")
        try fixture.file("old.txt", "abc")
        let log = await loaded(fixture.root, eventNames: .notAvailable)
        defer { log.source.stop() }
        let kept = try #require(log.item(named: "keep.txt"))

        var mark = log.events.count
        try fixture.file("new.txt", "hello")
        #expect(await waitUntil { log.item(named: "new.txt")?.size == 5 })
        #expect(Set(log.kinds(from: mark)).isSubset(of: ["added", "updated"]))

        await wait(seconds: 0.4)
        mark = log.events.count
        try fixture.rename("old.txt", to: "renamed.txt")
        #expect(await waitUntil { log.names == ["keep.txt", "new.txt", "renamed.txt"] })
        #expect(log.kinds(from: mark) == ["removed", "added"])

        await wait(seconds: 0.4)
        mark = log.events.count
        try fixture.remove("renamed.txt")
        #expect(await waitUntil { log.names == ["keep.txt", "new.txt"] })
        #expect(log.kinds(from: mark) == ["removed"])

        // A save that replaces the file changes the folder's entries, so it is seen too.
        await wait(seconds: 0.4)
        try Data("replaced with more".utf8).write(to: URL(fileURLWithPath: fixture.path("keep.txt")), options: .atomic)
        #expect(await waitUntil { log.item(named: "keep.txt")?.size == 18 })
        #expect(log.item(named: "keep.txt")?.url == kept.url)

        await wait(seconds: 1.0)
        #expect(log.names == (try fixture.names()))
        #expect(log.problems.isEmpty, "\(log.problems)")
    }

    @Test func aChangeNoEventNamedIsFoundOnceTheFolderIsQuiet() async throws {
        // The safety net: the names are counted on but never come (as if the stream lost events without
        // saying so). Once the folder's entries have been quiet for a moment, its entry count is compared
        // with what is known, and a difference makes the source read the folder again.
        let fixture = try ListingFixture()
        try fixture.emptyFiles(20)
        let log = await loaded(fixture.root, eventNames: .lost)
        defer { log.source.stop() }

        var mark = log.events.count
        try fixture.file("unnamed.txt", "x")
        try fixture.file("another.txt", "x")
        #expect(await waitUntil { log.names.isSuperset(of: ["unnamed.txt", "another.txt"]) })
        #expect(log.kinds(from: mark) == ["added"])
        #expect(log.items.count == 22)

        await wait(seconds: 0.4)
        mark = log.events.count
        try fixture.remove("file 3")
        #expect(await waitUntil { !log.names.contains("file 3") })
        #expect(log.kinds(from: mark) == ["removed"])
        await wait(seconds: 1.0)
        #expect(log.names == (try fixture.names()))
        #expect(log.problems.isEmpty, "\(log.problems)")
    }

    /// Runs `/usr/bin/hdiutil` off the main actor and returns its exit status and what it printed.
    private nonisolated func hdiutil(_ arguments: [String]) async -> (status: Int32, output: String) {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            do {
                try process.run()
            } catch {
                return (-1, "\(error)")
            }
            let printed = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: printed, as: UTF8.self))
        }.value
    }

    @Test func ejectingTheVolumeFailsTheSourceAndIsNotHeldBackByIt() async throws {
        // A throwaway disk image inside the fixture folder, attached where nothing shows it (no Finder
        // window, not on the desktop, not under /Volumes).
        let fixture = try ListingFixture()
        let image = fixture.path("volume.dmg")
        let mount = fixture.path("mount")
        try fixture.folder("mount")
        var result = await hdiutil(["create", "-size", "4m", "-fs", "HFS+", "-volname", "Explorer Tests", "-quiet", image])
        try #require(result.status == 0, "hdiutil create: \(result.output)")
        result = await hdiutil(["attach", image, "-nobrowse", "-noautoopen", "-mountpoint", mount, "-quiet"])
        try #require(result.status == 0, "hdiutil attach: \(result.output)")
        var attached = true

        do {
            try fixture.folder("mount/Watched")
            try fixture.file("mount/Watched/on the volume.txt", "x")
            let url = fixture.url("mount/Watched", isDirectory: true)
            let log = await loaded(url)
            defer { log.source.stop() }
            #expect(log.names == ["on the volume.txt"])
            // Everything listed is inside the image.
            for item in log.items.values {
                #expect(item.url.path.hasPrefix(mount + "/"))
                #expect(item.identity?.volume != (try FileItemReader.read(fixture.root)).identity?.volume)
            }
            try fixture.file("mount/Watched/second.txt", "x")
            #expect(await waitUntil { log.names.contains("second.txt") })

            // Ejecting works while the folder is being watched: a watcher does not keep a volume busy.
            let mark = log.events.count
            result = await hdiutil(["detach", mount, "-quiet"])
            #expect(result.status == 0, "the volume could not be ejected while watched: \(result.output)")
            attached = result.status != 0
            #expect(await waitUntil { !log.failures.isEmpty })
            #expect(log.failures == [.notFound(url)])
            #expect(log.kinds(from: mark).last == "failed")
            #expect(log.items.isEmpty)
        } catch {
            if attached { _ = await hdiutil(["detach", mount, "-force", "-quiet"]) }
            throw error
        }
        if attached { _ = await hdiutil(["detach", mount, "-force", "-quiet"]) }
    }

    @Test func stopEndsDeliveryAtOnce() async throws {
        let fixture = try ListingFixture()
        try fixture.emptyFiles(50)
        let log = await loaded(fixture.root)
        let count = log.events.count
        log.source.stop()
        try fixture.file("after.txt", "x")
        try fixture.remove("file 1")
        await wait(seconds: 1.2)
        #expect(log.events.count == count)
        // Stopping twice is harmless.
        log.source.stop()
    }

    @Test func stopRightAfterStartDeliversNothing() async throws {
        let fixture = try ListingFixture()
        try fixture.emptyFiles(50)
        let log = SourceLog(fixture.root)
        log.start()
        log.source.stop()            // before the first event had a chance to arrive
        await wait(seconds: 1.0)
        #expect(log.events.isEmpty)
    }

    @Test func startingTwiceListsOnce() async throws {
        let fixture = try ListingFixture()
        try fixture.emptyFiles(10)
        let log = SourceLog(fixture.root)
        log.start()
        var second: [String] = []
        log.source.start { second.append(log.kind($0)) }
        defer { log.source.stop() }
        #expect(await waitUntil { log.isLoaded })
        await wait(seconds: 0.3)
        #expect(log.kinds() == ["reset", "added", "finished"])
        #expect(second.isEmpty)
    }

    @Test func aSourceThatIsLetGoStopsByItself() async throws {
        let fixture = try ListingFixture()
        try fixture.emptyFiles(10)
        var events = 0
        weak var released: DirectorySource?
        do {
            let source = DirectorySource(url: fixture.root)
            released = source
            source.start { _ in events += 1 }
            #expect(await waitUntil { events >= 3 })
        }
        #expect(await waitUntil { released == nil })
        let count = events
        try fixture.file("after.txt", "x")
        await wait(seconds: 1.0)
        #expect(events == count)
    }
}
