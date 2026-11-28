import Foundation
import Testing
@testable import ExplorerCore

/// How long the main actor was kept busy in one stretch, measured by a task that does nothing but give
/// way: the longest time between two of its turns is the longest the main thread could not serve a view.
@MainActor final class StallMeter {
    private(set) var longest: Double = 0
    private var task: Task<Void, Never>?

    func start() {
        longest = 0
        task = Task { @MainActor [weak self] in
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1))
                let now = ContinuousClock.now
                let gap = milliseconds(since: last) - 1
                if let self, gap > self.longest { self.longest = gap }
                last = now
            }
        }
    }

    func stop() -> Double {
        task?.cancel()
        task = nil
        return longest
    }
}

/// Numbers, printed. The targets are 0.3 s to show 10,000 items and 2 s for 100,000, and 5 ms to
/// put one item into a list of 100,000. The bounds asserted here are far wider than the targets: other
/// work may run at the same time, and a slow day must not fail the suite. The printed lines are
/// what to read, and they are only clean when this suite runs alone (in a full run every other test is
/// reading and writing folders, and using the main thread, at the same moment):
/// `EXPLORER_TEST_FILTER=ListingPerformanceTests bash scripts/test.sh`
@Suite(.serialized) struct ListingPerformanceTests {
    private struct Timing {
        var first: Double = 0
        var finished: Double = 0
        var batches = 0
        var items = 0
    }

    /// Lists `url` with a `DirectoryLister` on its own thread and times the first batch and the end.
    private func timeLister(_ url: URL) async -> (Timing, [[FileItem]]) {
        let batches = Collected<[FileItem]>()
        let times = Collected<Double>()
        let finishes = Collected<ListingFailure?>()
        let start = ContinuousClock.now
        let lister = DirectoryLister(url: url)
        lister.start(onBatch: { batch in
            times.append(milliseconds(since: start))
            batches.append(batch)
        }, onFinish: { failure in
            times.append(milliseconds(since: start))
            finishes.append(failure)
        })
        #expect(await finishes.wait(timeout: 300) { !$0.isEmpty })
        #expect(finishes.all == [nil])
        let all = batches.all
        var timing = Timing()
        timing.first = times.all.first ?? 0
        timing.finished = times.all.last ?? 0
        timing.batches = all.count
        timing.items = all.reduce(0) { $0 + $1.count }
        return (timing, all)
    }

    @Test func listingTenThousandFiles() async throws {
        let fixture = try ListingFixture()
        let creating = ContinuousClock.now
        try fixture.emptyFiles(10_000)
        let created = milliseconds(since: creating)

        // The lister alone.
        let (lister, _) = await timeLister(fixture.root)
        #expect(lister.items == 10_000)
        print(String(format: "listing 10,000 empty files (created in %.0f ms): lister alone: first batch after %.0f ms, finished after %.0f ms, in %ld batches (%.1f µs per item)",
                     created, lister.first, lister.finished, lister.batches, lister.finished * 1000 / 10_000))
        #expect(lister.first < 10_000)
        #expect(lister.finished < 60_000)

        // All of it: source, watcher and list, as a view gets it.
        let result = await timeWholeChain(fixture.root)
        #expect(result.rows == 10_000)
        print(String(format: "listing 10,000 empty files: source + list: first rows after %.0f ms, loaded after %.0f ms, %ld changes reported, main thread held at most %.1f ms at a time",
                     result.first, result.loaded, result.changes, result.stall))
        #expect(result.first < 10_000)
        #expect(result.loaded < 60_000)
    }

    @Test func listingAHundredThousandFiles() async throws {
        let fixture = try ListingFixture()
        let creating = ContinuousClock.now
        try fixture.emptyFiles(100_000)
        let created = milliseconds(since: creating)

        let (lister, batches) = await timeLister(fixture.root)
        #expect(lister.items == 100_000)
        print(String(format: "listing 100,000 empty files (created in %.0f ms): lister alone: first batch after %.0f ms, finished after %.0f ms, in %ld batches (%.1f µs per item)",
                     created, lister.first, lister.finished, lister.batches, lister.finished * 1000 / 100_000))
        #expect(lister.first < 20_000)
        #expect(lister.finished < 240_000)

        // What the list adds: the same batches handed to an `ItemList` as fast as it takes them.
        let listed = await timeList(batches)
        #expect(listed.rows == 100_000)
        print(String(format: "100,000 listed items into an ItemList (sorted by name): first rows after %.1f ms, all sorted after %.0f ms, %ld changes reported, main thread held at most %.1f ms at a time",
                     listed.first, listed.loaded, listed.changes, listed.stall))
        #expect(listed.loaded < 120_000)
    }

    private struct ChainTiming {
        var first: Double = 0
        var loaded: Double = 0
        var rows = 0
        var changes = 0
        var stall: Double = 0
    }

    @MainActor private func timeWholeChain(_ url: URL) async -> ChainTiming {
        var timing = ChainTiming()
        let list = ItemList(source: DirectorySource(url: url), sort: SortRule(key: .name), showsHidden: true)
        let meter = StallMeter()
        let start = ContinuousClock.now
        var first: Double?
        var changes = 0
        list.onChange = { [weak list] _ in
            changes += 1
            if first == nil, let list, !list.items.isEmpty { first = milliseconds(since: start) }
        }
        meter.start()
        list.start()
        #expect(await waitUntil(timeout: 300) { list.state == .loaded })
        timing.loaded = milliseconds(since: start)
        timing.stall = meter.stop()
        timing.first = first ?? 0
        timing.rows = list.items.count
        timing.changes = changes
        list.stop()
        return timing
    }

    @MainActor private func timeList(_ batches: [[FileItem]]) async -> ChainTiming {
        var timing = ChainTiming()
        let source = FakeSource()
        let list = ItemList(source: source, sort: SortRule(key: .name), showsHidden: true)
        let meter = StallMeter()
        var first: Double?
        var changes = 0
        let start = ContinuousClock.now
        list.onChange = { [weak list] _ in
            changes += 1
            if first == nil, let list, !list.items.isEmpty { first = milliseconds(since: start) }
        }
        list.start()
        meter.start()
        source.send(.reset)
        for batch in batches {
            source.send(.added(batch))
            await Task.yield()          // as events from a real source arrive: one at a time, between other work
        }
        source.send(.finishedInitialLoad)
        #expect(await waitUntil(timeout: 300) { list.state == .loaded })
        timing.loaded = milliseconds(since: start)
        timing.stall = meter.stop()
        timing.first = first ?? 0
        timing.rows = list.items.count
        timing.changes = changes
        list.stop()
        return timing
    }

    @Test @MainActor func oneChangeInAListOfAHundredThousand() async {
        var generator = Scrambler(seed: 5)
        let source = FakeSource()
        let list = ItemList(source: source, sort: SortRule(key: .name), showsHidden: true)
        var updates = 0
        list.onChange = { change in
            if case .update = change { updates += 1 }
        }
        list.start()
        source.send(.reset)
        var known: [FileItem] = []
        for _ in 0..<12 {
            var batch: [FileItem] = []
            for _ in 0..<8334 {
                // The number in front scatters the names over the whole order; the one behind keeps them apart.
                batch.append(madeUpItem("document \(generator.below(1_000_000_000)) \(known.count + batch.count).txt",
                                        size: Int64(generator.below(1000)),
                                        modified: Date(timeIntervalSince1970: Double(generator.below(1_000_000)))))
            }
            known.append(contentsOf: batch)
            source.send(.added(batch))
        }
        source.send(.finishedInitialLoad)
        await list.settled()
        #expect(list.items.count == known.count)
        #expect(list.state == .loaded)

        // One item added, in a different place each time; applied before `send` returns.
        var inserts: [Double] = []
        for index in 0..<40 {
            let item = madeUpItem("document \(generator.below(1_000_000_000)) new \(index).txt", size: 1)
            let before = updates
            let start = ContinuousClock.now
            source.send(.added([item]))
            inserts.append(milliseconds(since: start))
            #expect(updates == before + 1)
            #expect(list.isSettled)
            known.append(item)
        }
        // One item changed in place, one changed so that it moves, one removed.
        var replaces: [Double] = []
        var moves: [Double] = []
        var removals: [Double] = []
        var lookups: [Double] = []
        for _ in 0..<40 {
            let row = generator.below(list.items.count)
            var item = list.items[row]
            var start = ContinuousClock.now
            #expect(list.index(of: item.url) == row)
            lookups.append(milliseconds(since: start))

            item.size = (item.size ?? 0) + 1
            start = ContinuousClock.now
            source.send(.updated([item]))
            replaces.append(milliseconds(since: start))

            item.displayName = "document \(generator.below(1_000_000_000)) moved.txt"
            start = ContinuousClock.now
            source.send(.updated([item]))
            moves.append(milliseconds(since: start))

            start = ContinuousClock.now
            source.send(.removed([item.url]))
            removals.append(milliseconds(since: start))
            #expect(list.isSettled)
        }
        #expect(list.items.count == known.count - 40)
        // Still in order after all of that (checked on neighbours: a full fresh sort would take a second).
        let order = SortRule(key: .name)
        var inOrder = true
        for row in 1..<list.items.count where ItemSorting.compare(list.items[row - 1], list.items[row], by: order) != .orderedAscending {
            inOrder = false
            break
        }
        #expect(inOrder)

        func describe(_ times: [Double]) -> String {
            String(format: "average %.3f ms, longest %.3f ms", times.reduce(0, +) / Double(max(times.count, 1)), times.max() ?? 0)
        }
        print("one change in a list of 100,000 (each applied before the event returns): insert one item: \(describe(inserts)); "
            + "reload one in place: \(describe(replaces)); move one: \(describe(moves)); remove one: \(describe(removals)); "
            + "find a row by URL: \(describe(lookups))")
        // The target is 5 ms; the bound here is ten times that.
        #expect((inserts.max() ?? 0) < 50)
        #expect((moves.max() ?? 0) < 50)
        #expect((removals.max() ?? 0) < 50)

        // A new sort order for the whole list: worked out in the background, the rows stay readable.
        let meter = StallMeter()
        meter.start()
        let start = ContinuousClock.now
        list.sort = SortRule(key: .size, ascending: false)
        #expect(!list.isSettled)
        await list.settled()
        let sorting = milliseconds(since: start)
        let stall = meter.stop()
        print(String(format: "a new sort order for 100,000 rows: ready after %.0f ms, main thread held at most %.1f ms at a time", sorting, stall))
        #expect(sorting < 60_000)
        list.stop()
    }

    /// What each attribute costs to read, for the question whether one request per item can meet the
    /// targets. Takes several seconds, so it only runs when asked for:
    /// `EXPLORER_PERF_KEYS=1 swift test --filter costOfEachGroupOfKeys`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["EXPLORER_PERF_KEYS"] != nil))
    func costOfEachGroupOfKeys() throws {
        let fixture = try ListingFixture()
        try fixture.emptyFiles(10_000)
        let cheap: [URLResourceKey] = [
            .nameKey, .isDirectoryKey, .isPackageKey, .isApplicationKey, .isSymbolicLinkKey, .isAliasFileKey, .isHiddenKey,
            .isUserImmutableKey, .isVolumeKey, .fileSizeKey, .fileAllocatedSizeKey, .totalFileSizeKey, .totalFileAllocatedSizeKey,
            .creationDateKey, .contentModificationDateKey, .addedToDirectoryDateKey, .labelNumberKey, .fileIdentifierKey,
            .volumeUUIDStringKey, .volumeURLKey,
        ]
        #expect(Set(cheap).isSubset(of: FileItemReader.keys))
        func time(_ label: String, prefetch: [URLResourceKey], requests: [[URLResourceKey]]) {
            var best = Double.infinity
            let sets = requests.map(Set.init)
            for _ in 0..<3 {
                let start = ContinuousClock.now
                guard let enumerator = FileManager.default.enumerator(
                    at: fixture.root, includingPropertiesForKeys: prefetch,
                    options: [.skipsSubdirectoryDescendants, .skipsPackageDescendants], errorHandler: nil) else { return }
                var read = 0
                var more = true
                while more {
                    autoreleasepool {
                        for _ in 0..<512 {
                            guard let url = enumerator.nextObject() as? URL else {
                                more = false
                                return
                            }
                            for set in sets { read += (try? url.resourceValues(forKeys: set).allValues.count) ?? 0 }
                        }
                    }
                }
                best = min(best, milliseconds(since: start))
                #expect(read > 0)
            }
            print(String(format: "  %@: %.0f ms (%.1f µs per item)", label, best, best / 10))
        }
        print("cost of reading 10,000 empty files, by what is asked for (best of three):")
        time("names, flags, sizes, dates, identity (20 keys)", prefetch: cheap, requests: [cheap])
        time("those + contentType", prefetch: cheap + [.contentTypeKey], requests: [cheap + [.contentTypeKey]])
        time("those + contentType + mayHaveExtendedAttributes + hasHiddenExtension",
             prefetch: cheap + [.contentTypeKey, .mayHaveExtendedAttributesKey, .hasHiddenExtensionKey],
             requests: [cheap + [.contentTypeKey, .mayHaveExtendedAttributesKey, .hasHiddenExtensionKey]])
        time("the 20 + localizedName", prefetch: cheap + [.localizedNameKey], requests: [cheap + [.localizedNameKey]])
        time("the 20 + localizedTypeDescription", prefetch: cheap + [.localizedTypeDescriptionKey], requests: [cheap + [.localizedTypeDescriptionKey]])
        time("the 20 + tagNames", prefetch: cheap + [.tagNamesKey], requests: [cheap + [.tagNamesKey]])
        time("the 20 + the cloud keys in a second request", prefetch: cheap, requests: [cheap, FileItemReader.cloudKeys])
        time("everything a listing reads now (keys, then cloudKeys)", prefetch: FileItemReader.keys,
             requests: [FileItemReader.keys, FileItemReader.cloudKeys])
    }
}
