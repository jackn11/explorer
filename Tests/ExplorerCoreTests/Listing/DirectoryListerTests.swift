import Foundation
import os
import Testing
@testable import ExplorerCore

@Suite struct DirectoryListerTests {
    /// Lists `url` on the calling thread with no time limit on a batch, so the batch sizes are the rule's alone.
    private func listAll(_ url: URL) -> (batches: [[FileItem]], failure: ListingFailure?) {
        var batches: [[FileItem]] = []
        let rule = DirectoryLister.Batches(longestWait: .infinity)
        let failure = DirectoryLister.list(url, batches: rule, isCancelled: { false }, onBatch: { batches.append($0) })
        return (batches, failure)
    }

    @Test func batchesStartSmallGrowAndAddUpToTheFolder() throws {
        let fixture = try ListingFixture()
        try fixture.emptyFiles(1000)
        let (batches, failure) = listAll(fixture.root)

        #expect(failure == nil)
        #expect(batches.map(\.count) == [256, 512, 232])
        let names = batches.flatMap { $0 }.map(\.name)
        #expect(names.count == 1000)
        #expect(Set(names) == Set((0..<1000).map { "file \($0)" }))
    }

    @Test func batchSizesStopGrowingAtTheLargest() throws {
        // The lister's own numbers: 256, doubling to 8192.
        #expect(DirectoryLister.firstBatch == 256)
        #expect(DirectoryLister.largestBatch == 8192)
        #expect(DirectoryLister.Batches().first == 256 && DirectoryLister.Batches().largest == 8192)
        // The same rule on a folder small enough to see it stop growing.
        let fixture = try ListingFixture()
        try fixture.emptyFiles(100)
        var sizes: [Int] = []
        let rule = DirectoryLister.Batches(first: 4, largest: 16, longestWait: .infinity)
        let failure = DirectoryLister.list(fixture.root, batches: rule, isCancelled: { false }, onBatch: { sizes.append($0.count) })
        #expect(failure == nil)
        #expect(sizes == [4, 8, 16, 16, 16, 16, 16, 8])
    }

    @Test func aSlowListingStillDeliversWhatItHas() throws {
        // With no wait allowed at all, a batch goes out as soon as there is anything in it, long before
        // it is full (the lister looks at the clock every 64 items).
        let fixture = try ListingFixture()
        try fixture.emptyFiles(300)
        var sizes: [Int] = []
        let rule = DirectoryLister.Batches(first: 256, largest: 8192, longestWait: 0)
        let failure = DirectoryLister.list(fixture.root, batches: rule, isCancelled: { false }, onBatch: { sizes.append($0.count) })
        #expect(failure == nil)
        #expect(sizes.reduce(0, +) == 300)
        #expect(sizes.count >= 4)
        #expect(sizes.allSatisfy { $0 <= 64 })
    }

    @Test func everyKindOfChildIsListedOnceAndNothingBelow() throws {
        let fixture = try ListingFixture()
        try fixture.file("plain.txt", "abc")
        try fixture.file(".hidden", "x")
        try fixture.folder("Folder")
        try fixture.file("Folder/inside.txt", "x")
        try fixture.folder("Folder/Deeper")
        try fixture.application("Tool.app")
        try fixture.symbolicLink("link-to-folder", to: "Folder")
        try fixture.symbolicLink("link-to-nothing", to: "missing")
        try fixture.folder("Closed")
        try fixture.file("Closed/secret.txt", "x")
        #expect(chmod(fixture.path("Closed"), 0) == 0)
        defer { chmod(fixture.path("Closed"), 0o755) }
        let (batches, failure) = listAll(fixture.root)

        #expect(failure == nil)
        let items = batches.flatMap { $0 }
        // Hidden items are delivered (the list filters); what is inside a folder or a package is not. A
        // folder that may not be opened is still listed: only going into it fails.
        #expect(Set(items.map(\.name)) == ["plain.txt", ".hidden", "Folder", "Tool.app", "link-to-folder", "link-to-nothing", "Closed"])
        #expect(items.count == 7)
        #expect(Set(items.map(\.name)) == (try fixture.names()))
        let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0) })
        #expect(byName[".hidden"]?.isHidden == true)
        #expect(byName["Folder"]?.isFolder == true)
        #expect(byName["Folder"]?.url.hasDirectoryPath == true)
        #expect(byName["Tool.app"]?.isPackage == true)
        #expect(byName["link-to-folder"]?.isSymbolicLink == true)
        #expect(byName["link-to-folder"]?.isDirectory == false)
        #expect(byName["plain.txt"]?.size == 3)
        #expect(byName["Closed"]?.isFolder == true)
    }

    @Test func listedItemsEqualTheSameItemsReadOneByOne() throws {
        let fixture = try ListingFixture()
        // Names that URLs spell in more than one way, some created with their exact bytes.
        for name in ["plain.txt", "with space.txt", "hash#tag", "question?mark", "per%cent", "semi;colon", "a:b",
                     "trailing.", " leading", "back\\slash", "quote\"s'", "[brackets]", "amp&ersand=plus+", "tilde~", "日本語", "emoji-😀"] {
            try fixture.rawFile(named: Array(name.utf8))
        }
        try fixture.rawFile(named: Array("caf".utf8) + [0xC3, 0xA9])               // composed é
        try fixture.rawFile(named: Array("cafe".utf8) + [0xCC, 0x81] + Array("2".utf8))  // decomposed é
        try fixture.folder("A Folder; with: marks")
        try fixture.application("Tool.app")
        try fixture.symbolicLink("link", to: "plain.txt")
        let (batches, failure) = listAll(fixture.root)
        #expect(failure == nil)
        let items = batches.flatMap { $0 }
        #expect(items.count == 21)

        // What the system's own enumerator calls the same files, to compare spellings with.
        var systemURLs: [String: URL] = [:]
        let enumerator = try #require(FileManager.default.enumerator(
            at: fixture.root, includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants], errorHandler: nil))
        for case let url as URL in enumerator { systemURLs[url.path] = url }
        #expect(systemURLs.count == 21)

        for item in items {
            // Each item's URL leads back to the item, and reads to the same attributes.
            #expect(try FileItemReader.read(item.url) == item, "\(item.name)")
            // So does a URL built from the folder's path and the name on disk, as the source builds it for
            // a name an event reported: the same item, URL included.
            let built = FilePaths.url(fixture.path(item.name), isDirectory: false)
            #expect(try FileItemReader.read(built) == item, "\(item.name)")
            // An item's URL is spelled exactly as the system's own enumerator spells it.
            let system = try #require(systemURLs[item.url.path], "\(item.name)")
            #expect(item.url == system, "\(item.name)")
            #expect(item.url.absoluteString == system.absoluteString, "\(item.name)")
            #expect(item.url.hasDirectoryPath == item.isDirectory, "\(item.name)")
            #expect(item.url.deletingLastPathComponent().path == fixture.path, "\(item.name)")
        }
        // The bytes of a name survive: composed stays composed, where `URL(fileURLWithPath:)` would
        // decompose it; and ";" is escaped as the system escapes it, where Swift's own initializer for
        // file system paths would leave it.
        let composed = try #require(items.first { Array($0.name.utf8) == Array("caf".utf8) + [0xC3, 0xA9] })
        #expect(composed.url.absoluteString.hasSuffix("caf%C3%A9"))
        #expect(URL(fileURLWithPath: fixture.path(composed.name)) != composed.url)
        let semicolon = try #require(items.first { $0.name == "semi;colon" })
        #expect(semicolon.url.absoluteString.hasSuffix("semi%3Bcolon"))
        #expect(semicolon.url.path == fixture.path("semi;colon"))
        // Printed, not required: what the other ways of making a URL do with these two names today.
        let swiftOwn = fixture.path("semi;colon").withCString { URL(fileURLWithFileSystemRepresentation: $0, isDirectory: false, relativeTo: nil) }
        print("a name with a semicolon, as Swift's file-system initializer spells it: …\(swiftOwn.absoluteString.suffix(12)); as the system lists it: …\(semicolon.url.absoluteString.suffix(14))")
    }

    @Test func itemsAreUnderTheRealPathEvenWhenAskedThroughALink() throws {
        let fixture = try ListingFixture()
        try fixture.file("one.txt")
        try fixture.folder("Sub")
        try fixture.file("Sub/two.txt")
        try fixture.symbolicLink("link", to: "Sub")

        // The temporary directory's own spelling goes through /var, a symbolic link.
        #expect(fixture.givenPath != fixture.path)
        let throughVar = listAll(URL(fileURLWithPath: fixture.givenPath, isDirectory: true))
        #expect(throughVar.failure == nil)
        let items = throughVar.batches.flatMap { $0 }
        #expect(Set(items.map(\.name)) == ["one.txt", "Sub", "link"])
        for item in items {
            #expect(item.url.deletingLastPathComponent().path == fixture.path)
        }

        // A folder that is itself a symbolic link (the system's enumerator refuses it as it is).
        let throughLink = listAll(fixture.url("link"))
        #expect(throughLink.failure == nil)
        let inside = throughLink.batches.flatMap { $0 }
        #expect(inside.map(\.name) == ["two.txt"])
        #expect(inside.first?.url.path == fixture.path("Sub/two.txt"))
    }

    @Test func aPackageCanBeListedAsAFolder() throws {
        let fixture = try ListingFixture()
        try fixture.application("Tool.app")
        let (batches, failure) = listAll(fixture.url("Tool.app", isDirectory: true))
        #expect(failure == nil)
        #expect(batches.flatMap { $0 }.map(\.name) == ["Contents"])
    }

    @Test func theRootFolderCanBeListed() {
        // "/" is the one folder whose path ends in a slash. Read only; these names are the system's.
        let root = URL(fileURLWithPath: "/", isDirectory: true)
        let (batches, failure) = listAll(root)
        #expect(failure == nil)
        let items = batches.flatMap { $0 }
        #expect(Set(items.map(\.name)).isSuperset(of: ["System", "Library", "Applications", "usr"]))
        for item in items {
            #expect(item.url.deletingLastPathComponent().path == "/", "\(item.name)")
            // By key, not by `url.path`: for one of the system's own entries here ("/.nofollow") a
            // directory URL's path keeps its trailing slash.
            #expect(FilePaths.key(item.url) == "/" + item.name, "\(item.name)")
        }
        #expect(items.first { $0.name == "System" }?.isFolder == true)
        #expect(items.first { $0.name == "usr" }?.isHidden == true)
    }

    @Test func emptyFolderFinishesWithNoBatch() throws {
        let fixture = try ListingFixture()
        let (batches, failure) = listAll(fixture.root)
        #expect(failure == nil)
        #expect(batches.isEmpty)
    }

    @Test func theFoldersEntryCountMatchesWhatIsListed() throws {
        // The source compares the two to notice a change no event named.
        let fixture = try ListingFixture()
        try fixture.emptyFiles(37)
        try fixture.file(".hidden")
        try fixture.folder("Folder")
        try fixture.file("Folder/inside")
        try fixture.symbolicLink("link", to: "Folder")
        let listed = listAll(fixture.root).batches.flatMap { $0 }.count
        let counted = try FilePaths.url(fixture.path, isDirectory: true).resourceValues(forKeys: [.directoryEntryCountKey]).directoryEntryCount
        #expect(listed == 40)
        #expect(counted == listed)
    }

    // MARK: Failures

    @Test func aMissingFolderIsNotFound() throws {
        let fixture = try ListingFixture()
        let url = fixture.url("nope", isDirectory: true)
        let (batches, failure) = listAll(url)
        #expect(failure == .notFound(url))
        #expect(batches.isEmpty)
    }

    @Test func aFileIsNotAFolder() throws {
        let fixture = try ListingFixture()
        let file = try fixture.file("file.txt", "x")
        #expect(listAll(file).failure == .notAFolder(file))
        // Nor is anything "inside" a file.
        let below = fixture.url("file.txt/below", isDirectory: true)
        #expect(listAll(below).failure == .notAFolder(below))
    }

    @Test func aFolderThatMayNotBeReadIsNoPermission() throws {
        let fixture = try ListingFixture()
        let closed = try fixture.folder("Closed")
        try fixture.file("Closed/inside.txt")
        #expect(chmod(fixture.path("Closed"), 0) == 0)
        defer { chmod(fixture.path("Closed"), 0o755) }
        let (batches, failure) = listAll(closed)
        #expect(failure == .noPermission(closed))
        #expect(batches.isEmpty)
    }

    @Test func aURLThatIsNotAFileIsNotFound() {
        let url = URL(string: "https://example.com/folder/")!
        #expect(listAll(url).failure == .notFound(url))
    }

    // MARK: On its own thread

    @Test func startDeliversOffTheCallingThreadAndFinishesOnce() async throws {
        let fixture = try ListingFixture()
        try fixture.emptyFiles(700)
        let lister = DirectoryLister(url: fixture.root)
        let batches = Collected<[FileItem]>()
        let finishes = Collected<ListingFailure?>()
        let threads = Collected<Bool>()
        lister.start(onBatch: { batch in
            threads.append(Thread.isMainThread)
            batches.append(batch)
        }, onFinish: { finishes.append($0) })
        // A second start does nothing: the folder is not read twice.
        lister.start(onBatch: { batches.append($0) }, onFinish: { finishes.append($0) })

        #expect(await finishes.wait { $0.count == 1 })
        await wait(seconds: 0.3)
        #expect(finishes.all == [nil])
        let all = batches.all
        #expect(all.reduce(0) { $0 + $1.count } == 700)
        #expect(Set(all.flatMap { $0 }.map(\.name)).count == 700)
        #expect(all.allSatisfy { !$0.isEmpty && $0.count <= DirectoryLister.largestBatch })
        #expect((all.first?.count ?? 0) <= DirectoryLister.firstBatch)
        #expect(threads.all.allSatisfy { !$0 })
        #expect(!lister.isCancelled)
    }

    @Test func startReportsFailure() async throws {
        let fixture = try ListingFixture()
        let url = fixture.url("nope", isDirectory: true)
        let lister = DirectoryLister(url: url)
        let batches = Collected<[FileItem]>()
        let finishes = Collected<ListingFailure?>()
        lister.start(onBatch: { batches.append($0) }, onFinish: { finishes.append($0) })
        #expect(await finishes.wait { $0.count == 1 })
        #expect(finishes.all == [.notFound(url)])
        #expect(batches.count == 0)
    }

    @Test func cancellingInsideABatchStopsDelivery() async throws {
        let fixture = try ListingFixture()
        try fixture.emptyFiles(3000)       // at least four batches if left alone: 256, 512, 1024, …
        let lister = DirectoryLister(url: fixture.root)
        let batches = Collected<Int>()
        let finishes = Collected<ListingFailure?>()
        lister.start(onBatch: { batch in
            batches.append(batch.count)
            lister.cancel()                // from the lister's own thread, in the middle of the listing
        }, onFinish: { finishes.append($0) })

        #expect(await batches.wait { $0.count == 1 })
        await wait(seconds: 0.6)
        #expect(batches.count == 1)
        #expect(finishes.count == 0)       // cancelled: not even the end is reported
        #expect(lister.isCancelled)
    }

    @Test func nothingIsDeliveredOnceCancelHasReturned() async throws {
        let fixture = try ListingFixture()
        try fixture.emptyFiles(3000)
        let lister = DirectoryLister(url: fixture.root)
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let late = Collected<Int>()
        let seen = Collected<Int>()
        lister.start(onBatch: { batch in
            if cancelled.withLock({ $0 }) { late.append(batch.count) }
            seen.append(batch.count)
            // Hold the lister's thread inside the callback, so that `cancel` is called during a delivery.
            Thread.sleep(forTimeInterval: 0.3)
        }, onFinish: { _ in
            late.append(-1)
        })
        #expect(await seen.wait { !$0.isEmpty })
        lister.cancel()                    // from this thread; returns only when that delivery is over
        cancelled.withLock { $0 = true }
        await wait(seconds: 0.6)
        #expect(late.count == 0)
        #expect(seen.count == 1)           // 3000 files left alone come in four batches or more
        #expect(seen.all.reduce(0, +) < 3000)
    }

    @Test func theBlockingReadStopsWhenAskedTo() throws {
        let fixture = try ListingFixture()
        try fixture.emptyFiles(2000)
        var batches = 0
        var stop = false
        let rule = DirectoryLister.Batches(longestWait: .infinity)
        let failure = DirectoryLister.list(fixture.root, batches: rule, isCancelled: { stop }, onBatch: { _ in
            batches += 1
            stop = true
        })
        #expect(failure == nil)
        #expect(batches == 1)
    }
}
