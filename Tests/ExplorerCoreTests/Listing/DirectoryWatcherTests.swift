import Foundation
import Testing
@testable import ExplorerCore

private extension DirectoryWatcher.Event {
    var isStarted: Bool {
        if case .started = self { return true }
        return false
    }

    var names: Set<String> {
        if case .changed(let names) = self { return names }
        return []
    }
}

private extension Sequence where Element == DirectoryWatcher.Event {
    /// Every child named by a `.changed` event.
    var changedNames: Set<String> {
        reduce(into: Set<String>()) { $0.formUnion($1.names) }
    }

    /// True when the watcher has said what it must about a change to `names`: it named them, or it said
    /// that the whole folder has to be read again. The second happens when the system loses events, which
    /// it does when the Mac is busy (seen once in some twenty runs of these tests alongside other work).
    func cover(_ names: Set<String>) -> Bool {
        changedNames.isSuperset(of: names) || contains(.rescan)
    }
}

@Suite struct DirectoryWatcherTests {
    private func watch(_ url: URL) -> (watcher: DirectoryWatcher, events: Collected<DirectoryWatcher.Event>) {
        let events = Collected<DirectoryWatcher.Event>()
        let watcher = DirectoryWatcher(url: url) { events.append($0) }
        watcher.start()
        return (watcher, events)
    }

    /// Starts watching `url` and waits until watching is in place and the events about how the fixture was
    /// made (the stream can still deliver what happened just before it started) have passed.
    private func watchQuietly(_ url: URL) async -> (watcher: DirectoryWatcher, events: Collected<DirectoryWatcher.Event>) {
        let (watcher, events) = watch(url)
        #expect(await events.wait { $0.contains(where: \.isStarted) })
        await wait(seconds: 0.5)
        return (watcher, events)
    }

    @Test func onlyDirectChildrenPassTheFilter() {
        func place(_ path: String, under folder: String) -> WatchedPath.Place {
            path.withCString { WatchedPath.place(of: $0, under: WatchedPath.bytes(of: folder)) }
        }
        #expect(place("/a/b", under: "/a/b") == .root)
        #expect(place("/a/b/", under: "/a/b") == .root)
        #expect(place("/a/b", under: "/a/b/") == .root)
        #expect(place("/a/b/c", under: "/a/b") == .child("c"))
        #expect(place("/a/b/name with spaces.txt", under: "/a/b") == .child("name with spaces.txt"))
        #expect(place("/a/b/.hidden", under: "/a/b") == .child(".hidden"))
        #expect(place("/a/b/c/", under: "/a/b") == .child("c"))          // a folder named with its slash
        #expect(place("/a/b/c/d", under: "/a/b") == .below)
        #expect(place("/a/b/c//", under: "/a/b") == .below)
        #expect(place("/a/b/c/d/e/f", under: "/a/b") == .below)
        #expect(place("/a", under: "/a/b") == .above)
        #expect(place("/a/", under: "/a/b") == .above)
        #expect(place("/", under: "/a/b") == .above)                     // what "events were dropped" may name
        #expect(place("/a/bc", under: "/a/b") == .outside)               // a sibling that starts the same
        #expect(place("/a/bc/d", under: "/a/b") == .outside)
        #expect(place("/a/b", under: "/a/bc") == .outside)               // and the other way round
        #expect(place("/x/y", under: "/a/b") == .outside)
        #expect(place("/x", under: "/a/b") == .outside)
        #expect(place("", under: "/a/b") == .above)                      // no path at all counts as "/"
        // The root folder: everything directly in it is a child, and nothing is above it.
        #expect(place("/", under: "/") == .root)
        #expect(place("/Applications", under: "/") == .child("Applications"))
        #expect(place("/Applications/Tool.app", under: "/") == .below)
        // Names keep their bytes.
        let composed = "caf\u{00E9}"
        if case .child(let name) = place("/a/" + composed, under: "/a") {
            #expect(Array(name.utf8) == Array(composed.utf8))
        } else {
            Issue.record("a child was not seen as one")
        }
        #expect(WatchedPath.bytes(of: "/") == [])
        #expect(WatchedPath.bytes(of: "/a/b/") == Array("/a/b".utf8))
    }

    @Test func startedReportsWhereTheFolderReallyIs() async throws {
        let fixture = try ListingFixture()
        // Asked for through /var, which is a symbolic link.
        let (watcher, events) = watch(URL(fileURLWithPath: fixture.givenPath, isDirectory: true))
        defer { watcher.stop() }
        #expect(await events.wait { !$0.isEmpty })
        let first = try #require(events.all.first)
        #expect(first == .started(url: fixture.root, namesAreComplete: true))
        guard case .started(let url, _) = first else { return }
        #expect(url.path == fixture.path)
        #expect(url.hasDirectoryPath)
    }

    /// Lets earlier events pass, makes a change, and waits for the watcher to name `names` for it.
    /// `entries` says whether the folder's own entry list must (true) or must not (false) be reported changed.
    private func expectNamed(_ names: Set<String>, entries: Bool, in events: Collected<DirectoryWatcher.Event>,
                             after change: () throws -> Void) async rethrows {
        await wait(seconds: 0.4)
        let mark = events.count
        try change()
        #expect(await events.wait { $0.dropFirst(mark).cover(names) }, "\(names.sorted())")
        if entries {
            #expect(await events.wait { $0.dropFirst(mark).contains(.entriesChanged) }, "\(names.sorted())")
        } else {
            #expect(!events.all.dropFirst(mark).contains(.entriesChanged), "\(names.sorted())")
        }
    }

    @Test func eachKindOfChangeNamesTheChild() async throws {
        let fixture = try ListingFixture()
        try fixture.file("old.txt", "abc")
        let (watcher, events) = await watchQuietly(fixture.root)
        defer { watcher.stop() }

        // Created.
        try await expectNamed(["new.txt"], entries: true, in: events) { try fixture.file("new.txt", "x") }
        // Written in place: only the event stream can see this.
        try await expectNamed(["old.txt"], entries: false, in: events) { try fixture.append("more", to: "old.txt") }
        // Tags (an extended attribute).
        try await expectNamed(["old.txt"], entries: false, in: events) { try fixture.setTags(["Green"], on: "old.txt") }
        // Locked (a file flag).
        try await expectNamed(["old.txt"], entries: false, in: events) { try fixture.setLocked(true, "old.txt") }
        try fixture.setLocked(false, "old.txt")
        // Renamed: both names.
        try await expectNamed(["old.txt", "renamed.txt"], entries: true, in: events) {
            try fixture.rename("old.txt", to: "renamed.txt")
        }
        // Removed.
        try await expectNamed(["renamed.txt"], entries: true, in: events) { try fixture.remove("renamed.txt") }
        // A new folder.
        try await expectNamed(["New Folder"], entries: true, in: events) { try fixture.folder("New Folder") }
        // Moved in from outside, and out again.
        try fixture.folder("New Folder/inner")
        try await expectNamed(["inner"], entries: true, in: events) { try fixture.rename("New Folder/inner", to: "inner") }
        try await expectNamed(["inner"], entries: true, in: events) { try fixture.rename("inner", to: "New Folder/inner") }
    }

    @Test func aNameKeepsItsBytes() async throws {
        let fixture = try ListingFixture()
        let (watcher, events) = await watchQuietly(fixture.root)
        defer { watcher.stop() }
        let composed = Array("caf".utf8) + [0xC3, 0xA9]
        try fixture.rawFile(named: composed)
        #expect(await events.wait { $0.changedNames.contains { Array($0.utf8) == composed } || $0.contains(.rescan) })
    }

    @Test func aBusyTreeBelowTheChildrenIsNotReported() async throws {
        let fixture = try ListingFixture()
        try fixture.folder("sub/deep")
        let (watcher, events) = await watchQuietly(fixture.root)
        defer { watcher.stop() }
        let mark = events.count
        let before = watcher.statistics

        let start = ContinuousClock.now
        try fixture.emptyFiles(4000, in: "sub")
        try fixture.emptyFiles(1000, in: "sub/deep")
        let creating = milliseconds(since: start)
        await wait(seconds: 1.5)

        let after = watcher.statistics
        let seen = after.events - before.events
        let lost = after.lostEvents - before.lostEvents
        let spent = Double(after.nanoseconds - before.nanoseconds)
        let passedOn = Array(events.all.dropFirst(mark))
        print("watching a busy tree: 5,000 files created two and three levels down in \(Int(creating)) ms; "
            + "the stream delivered \(seen) events in \(after.callbacks - before.callbacks) calls"
            + (lost > 0 ? " (\(lost) of them saying it had merged single events)" : "")
            + "; looking at them took "
            + String(format: "%.3f ms in all (%.0f ns each)", spent / 1e6, seen > 0 ? spent / Double(seen) : 0)
            + "; passed on: \(passedOn.count)")
        // Looking at an event that is dropped costs next to nothing (well under a microsecond here).
        #expect(spent / Double(max(seen, 1)) < 20_000)
        if lost == 0 {
            // The stream did deliver every one of the tree's events (so the silence is the filter's
            // doing), and none of them was passed on.
            #expect(seen >= 5000)
            #expect(after.directChildren == before.directChildren)
            #expect(passedOn.isEmpty)
        } else {
            // On a busy day the system merges single events into "everything below this path changed".
            // Below the subfolder that still is nobody's business here; all that may be passed on is the
            // subfolder itself, to be looked at (a change of its own may have been among what was merged).
            // Or it drops events altogether and says so for the watched folder itself (that is what a
            // slow reader gets): then the folder must be read again, and the watcher has to say that.
            #expect(seen > 0)
            #expect(passedOn.allSatisfy { $0 == .changed(["sub"]) || $0 == .rescan }, "\(passedOn)")
        }
    }

    @Test func renamingTheFolderReportsWhereItIsAndWatchingGoesOn() async throws {
        let fixture = try ListingFixture()
        try fixture.folder("Watched")
        let (watcher, events) = await watchQuietly(fixture.url("Watched", isDirectory: true))
        defer { watcher.stop() }

        try fixture.rename("Watched", to: "Renamed")
        let renamed = fixture.url("Renamed", isDirectory: true)
        #expect(await events.wait { $0.contains(.relocated(renamed)) })
        #expect(events.all.filter { $0 == .relocated(renamed) }.count == 1)

        // Still watched, under its new path.
        try fixture.file("Renamed/inside.txt", "x")
        #expect(await events.wait { $0.cover(["inside.txt"]) })

        // Moved into another folder (as into the Trash).
        try fixture.folder("Elsewhere")
        try fixture.rename("Renamed", to: "Elsewhere/Moved")
        let moved = fixture.url("Elsewhere/Moved", isDirectory: true)
        #expect(await events.wait { $0.contains(.relocated(moved)) })
        try fixture.file("Elsewhere/Moved/again.txt", "x")
        #expect(await events.wait { $0.cover(["again.txt"]) })
    }

    @Test func renamingAFolderAboveItReportsWhereItIs() async throws {
        let fixture = try ListingFixture()
        try fixture.folder("Outer/Inner")
        let (watcher, events) = await watchQuietly(fixture.url("Outer/Inner", isDirectory: true))
        defer { watcher.stop() }

        try fixture.rename("Outer", to: "Moved")
        let now = fixture.url("Moved/Inner", isDirectory: true)
        #expect(await events.wait { $0.contains(.relocated(now)) })
        try fixture.file("Moved/Inner/inside.txt", "x")
        #expect(await events.wait { $0.cover(["inside.txt"]) })
    }

    @Test func aDeletedFolderIsUnavailableUntilOneIsThereAgain() async throws {
        let fixture = try ListingFixture()
        let url = try fixture.folder("Watched")
        try fixture.file("Watched/a.txt", "x")
        let (watcher, events) = await watchQuietly(url)
        defer { watcher.stop() }

        try fixture.remove("Watched")
        #expect(await events.wait { $0.contains(.unavailable(.notFound(url))) })

        let mark = events.count
        try fixture.folder("Watched")
        #expect(await events.wait { $0.dropFirst(mark).contains(.started(url: url, namesAreComplete: true)) })
        try fixture.file("Watched/b.txt", "x")
        #expect(await events.wait { $0.dropFirst(mark).cover(["b.txt"]) })
    }

    @Test func aFolderThatIsNotThereYet() async throws {
        let fixture = try ListingFixture()
        let url = fixture.url("Later", isDirectory: true)
        let (watcher, events) = watch(url)
        defer { watcher.stop() }
        #expect(await events.wait { !$0.isEmpty })
        #expect(events.all.first == .unavailable(.notFound(url)))

        await wait(seconds: 0.3)
        try fixture.folder("Later")
        #expect(await events.wait { $0.contains(.started(url: url, namesAreComplete: true)) })
        // Said once: the same failure is not repeated.
        #expect(events.all.filter { $0 == .unavailable(.notFound(url)) }.count == 1)
    }

    @Test func aFileIsNotAFolder() async throws {
        let fixture = try ListingFixture()
        let url = try fixture.file("file.txt", "x")
        let (watcher, events) = watch(url)
        defer { watcher.stop() }
        #expect(await events.wait { !$0.isEmpty })
        #expect(events.all.first == .unavailable(.notAFolder(url)))
    }

    @Test func aFolderThatMayNotBeReadIsUnavailableUntilItMay() async throws {
        let fixture = try ListingFixture()
        let url = try fixture.folder("Closed")
        #expect(chmod(fixture.path("Closed"), 0) == 0)
        defer { chmod(fixture.path("Closed"), 0o755) }
        let (watcher, events) = watch(url)
        defer { watcher.stop() }
        #expect(await events.wait { !$0.isEmpty })
        #expect(events.all.first == .unavailable(.noPermission(url)))

        await wait(seconds: 0.3)
        #expect(chmod(fixture.path("Closed"), 0o755) == 0)
        #expect(await events.wait { $0.contains(.started(url: url, namesAreComplete: true)) })
    }

    @Test func theFoldersOwnAttributesAreReported() async throws {
        let fixture = try ListingFixture()
        let (watcher, events) = await watchQuietly(fixture.root)
        defer { watcher.stop() }
        let mark = events.count
        #expect(chmod(fixture.path, 0o750) == 0)
        #expect(await events.wait { $0.dropFirst(mark).contains(.attributesChanged) })
    }

    @Test func nothingIsReportedAfterStop() async throws {
        let fixture = try ListingFixture()
        let (watcher, events) = await watchQuietly(fixture.root)
        watcher.stop()
        await wait(seconds: 0.2)
        let count = events.count
        try fixture.file("after.txt", "x")
        try fixture.folder("After")
        await wait(seconds: 1.0)
        #expect(events.count == count)
        // Stopping again, and starting after stopping, do nothing.
        watcher.stop()
        watcher.start()
        try fixture.file("later.txt", "x")
        await wait(seconds: 0.5)
        #expect(events.count == count)
    }

    @Test func eventsArriveOnTheWatchersQueue() async throws {
        let fixture = try ListingFixture()
        let queue = DispatchSerialQueue(label: "explorer-tests.watcher")
        let onQueue = Collected<Bool>()
        let watcher = DirectoryWatcher(url: fixture.root, queue: queue) { _ in
            // Crashes the test if it is not on the queue; the collected value only shows it ran.
            dispatchPrecondition(condition: .onQueue(queue))
            onQueue.append(true)
        }
        #expect(watcher.queue === queue)
        watcher.start()
        defer { watcher.stop() }
        #expect(await onQueue.wait { !$0.isEmpty })
        try fixture.file("x.txt", "x")
        #expect(await onQueue.wait { $0.count >= 2 })
    }
}
