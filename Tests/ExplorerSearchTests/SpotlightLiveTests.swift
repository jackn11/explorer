import CoreServices
import Foundation
import Testing
@testable import ExplorerSearch

/// Tests that need Spotlight to find new files: they work in a scratch folder under /Users/Shared (the
/// temporary directory is not indexed), which each test removes again. Spotlight indexes new files after
/// a delay of its own; the time actually taken is printed. How long these tests wait, and why, is with
/// `livePatience` and `SpotlightIndex`.
///
/// These tests run side by side: most of their time is spent waiting for Spotlight, and the waits overlap.
/// They do not run while the tests that load Spotlight with large queries do (`SpotlightLoad`).
@Suite(SpotlightLoadScope(.light)) struct SpotlightLiveTests {
    /// Starts a live query for a scratch folder's word and waits until it has found exactly these files.
    private func waitUntilIndexed(_ files: Set<String>, in scratch: ScratchFolder,
                                  sourceLocation: SourceLocation = #_sourceLocation) async throws -> Duration {
        let request = try #require(SpotlightRequest(typedText: scratch.word, scopes: [scratch.path]))
        let runner = try SpotlightQueryRunner(request)
        defer { runner.stop() }
        let log = EventLog()
        let started = ContinuousClock.now
        runner.start(log.handler)
        let took = try await waitFor("the \(files.count) new files to be found", in: log, scratch, sourceLocation: sourceLocation) {
            $0.currentPaths == files
        }
        // DIAGNOSTIC (temporary): when did the events really arrive?
        let entries = log.all
        let finished = entries.first { $0.event == .finishedGathering }.map { seconds($0.time - started) } ?? -1
        let times = entries.compactMap { entry -> String? in
            if case .added(let results) = entry.event { return "\(results.count)@" + String(format: "%.1f", seconds(entry.time - started)) }
            return nil
        }
        print("ExplorerSearch DIAG: \(files.count) files: finished gathering at \(String(format: "%.2f", finished)) s; added batches \(times.joined(separator: " ")); noticed after \(String(format: "%.1f", seconds(took))) s")
        return took
    }

    private func paths(_ query: String, in scratch: ScratchFolder) async throws -> Set<String> {
        Set(try await gather(rawRequest(query, in: scratch.path)).added.map(\.path))
    }

    /// One query and the files it has to find in a scratch folder.
    struct Expectation: Sendable {
        let what: String
        let query: String
        let files: Set<String>
    }

    /// Runs the queries, one after another, and records for each whether it found exactly its files.
    ///
    /// Spotlight may still be catching up with what a test has just done to its files (a date or a label
    /// set after the file was made), so a round that does not come out right is run again, after one
    /// second, then two, then four, for as long as `livePatience` allows. The pauses are long on purpose:
    /// asking again and again without a break keeps Spotlight so busy that changes reach live queries
    /// only after tens of seconds (seen while writing these tests: with two tests asking some hundred
    /// times a second, every wait in this suite ran into its limit). Tests call this once the files are
    /// known to be indexed, so the first round nearly always settles it. Returns how long it took.
    @discardableResult
    private func expectEventually(_ expectations: [Expectation], in scratch: ScratchFolder,
                                  sourceLocation: SourceLocation = #_sourceLocation) async throws -> Duration {
        let started = ContinuousClock.now
        var found: [Set<String>] = []
        var pause = Duration.seconds(1)
        while true {
            found = []
            for expectation in expectations { found.append(try await paths(expectation.query, in: scratch)) }
            if zip(found, expectations).allSatisfy({ $0 == $1.files }) || ContinuousClock.now - started + pause >= livePatience { break }
            try await Task.sleep(for: pause)
            pause = min(pause * 2, .seconds(8))
        }
        let took = ContinuousClock.now - started
        for (found, expectation) in zip(found, expectations) {
            #expect(found == expectation.files, "\(expectation.what) [\(expectation.query)]", sourceLocation: sourceLocation)
        }
        return took
    }

    // MARK: Escaping

    @Test func namesWithQueryCharactersAreFoundAndOnlyThey() async throws {
        let scratch = try await ScratchFolder.forALiveTest()
        defer { scratch.remove() }
        let word = scratch.word
        // For each character: a file with it in its name, the text a user would type to find it, and
        // lookalike files that a string built without escaping could match instead.
        let samples: [(character: String, file: String, typed: String, lookalikes: [String])] = [
            ("\\", "\(word)back a\\b.txt", "\(word)back a\\b", ["\(word)back ab.txt"]),
            ("\"", "\(word)quote a\"b.txt", "\(word)quote a\"b", ["\(word)quote ab.txt"]),
            ("*", "\(word)star a*b.txt", "\(word)star a*b", ["\(word)star aXXb.txt", "\(word)star ab.txt"]),
            ("?", "\(word)mark a?b.txt", "\(word)mark a?b", ["\(word)mark aXb.txt", "\(word)mark ab.txt"]),
            ("$", "\(word)cash $time.now x.txt", "\(word)cash $time.now", ["\(word)cash 123 x.txt"]),
            // An apostrophe quotes values elsewhere in a query; inside double quotes it needs no escaping.
            ("'", "\(word)apos it's.txt", "\(word)apos it's", []),
        ]
        var everything = Set<String>()
        for sample in samples {
            for name in [sample.file] + sample.lookalikes { everything.insert(try scratch.create(name)) }
        }
        let indexing = try await waitUntilIndexed(everything, in: scratch)
        print("ExplorerSearch live: \(everything.count) new files were all found \(seconds(indexing)) s after the query started")

        for sample in samples {
            let file = scratch.file(sample.file)
            // Names and contents, as typed into the search box.
            let typed = try #require(SpotlightQueries.typedText(sample.typed))
            #expect(try await paths(typed, in: scratch) == [file], "typed text with \(sample.character)")
            // Search by Name.
            let byName = try #require(SpotlightQueries.nameOnly(sample.typed))
            #expect(try await paths(byName, in: scratch) == [file], "name only with \(sample.character)")
            // The whole name as a phrase (a phrase cannot hold a quotation mark: that ends it).
            if sample.character != "\"" {
                let phrase = try #require(SpotlightQueries.typedText("\"\(sample.file)\""))
                #expect(try await paths(phrase, in: scratch) == [file], "phrase with \(sample.character)")
            }
            // Apple's own reader of typed text finds the same one file. (Not for the dollar sign: typed
            // text that starts with "$time." and a function name is beyond it, and it finds nothing.)
            if sample.character != "$" {
                #expect(try await Mdfind.count(interpreting: sample.typed, in: scratch.path) == 1, "mdfind -interpret with \(sample.character)")
            }
        }

        // What the escaping prevents, with the same files. These four are observations of what the engine
        // does with text Explorer never sends it (a query that was not escaped). They were seen to differ
        // from one run to the next while the index is still settling, so each is noted when it does not
        // hold and none of them fails the run.
        // An unescaped "*" is a wildcard: it finds the lookalikes and misses the file with the asterisk.
        let star = samples[2]
        let wildcard = "(** = \"\(word)star*\"cdw) && (** = \"a*b*\"cdw)"
        let foundByWildcard = try await paths(wildcard, in: scratch)
        withKnownIssue("an unescaped asterisk did not act as a wildcard this time", isIntermittent: true) {
            #expect(foundByWildcard == Set(star.lookalikes.map(scratch.file)))
        }
        // An unescaped backslash swallows the character after it: the file with the backslash is missed.
        let swallowed = "(** = \"\(word)back*\"cdw) && (** = \"a\\b*\"cdw)"
        // (What the engine does with this malformed text is its own business and was seen to differ from
        // one run to the next, so it is noted and not required.)
        let foundAnyway = try await paths(swallowed, in: scratch).contains(scratch.file(samples[0].file))
        withKnownIssue("an unescaped backslash found the file after all", isIntermittent: true) {
            #expect(!foundAnyway)
        }
        // An unescaped quotation mark ends the value: the string is not a query at all.
        let broken = "(** = \"\(word)quote*\"cdw) && (** = \"a\"b*\"cdw)"
        #expect(throws: SpotlightQueryError.malformedQuery(broken)) {
            _ = try SpotlightQueryRunner(rawRequest(broken, in: scratch.path))
        }
        // An unescaped "$time." with a function name at the start of a value is read as a point in time,
        // quotes or not: the file with that text in its name is not found.
        let moment = "(** = \"\(word)cash*\"cdw) && (** = \"$time.now*\"cdw)"
        let foundByMoment = try await paths(moment, in: scratch)
        withKnownIssue("an unescaped $time. found something this time", isIntermittent: true) {
            #expect(foundByMoment.isEmpty)
        }
        // A question mark is the one that needs no help on this system: left as typed it is no wildcard
        // and still finds only the file that has one. (It is escaped all the same: the query language
        // is documented to treat it as "any one character".)
        let mark = samples[3]
        let unescaped = "(** = \"\(word)mark*\"cdw) && (** = \"a?b*\"cdw)"
        let foundByMark = try await paths(unescaped, in: scratch)
        withKnownIssue("an unescaped question mark behaved differently this time", isIntermittent: true) {
            #expect(foundByMark == [scratch.file(mark.file)])
        }
    }

    // MARK: Live updates

    @Test func createRenameAndDeleteAreReportedAndStopEndsDelivery() async throws {
        let scratch = try await ScratchFolder.forALiveTest()
        defer { scratch.remove() }
        let word = scratch.word
        // A search typed into the search box, in this folder: Finder's two options stood in for.
        let request = try #require(SpotlightRequest(typedText: word, scopes: [scratch.path]))
        let runner = try SpotlightQueryRunner(request)
        defer { runner.stop() }
        let log = EventLog()
        runner.start(log.handler)
        try await waitFor("the empty folder to be gathered", in: log, scratch) { $0.hasFinished }
        #expect(log.added.isEmpty)

        // A new matching file: added.
        let first = try scratch.create("\(word) first.txt")
        let createdAfter = try await waitFor("the new file to be reported as added", in: log, scratch) { $0.added.map(\.path) == [first] }

        // Renamed, still matching: changed, from the path it was delivered under to the new one.
        let second = scratch.file("\(word) second.txt")
        try FileManager.default.moveItem(atPath: first, toPath: second)
        let renamedAfter = try await waitFor("the rename to be reported as a change of path", in: log, scratch) {
            $0.changed.contains { $0.previousPath == first && $0.result.path == second }
        }
        #expect(log.changed.filter(\.isMove).count == 1)
        #expect(log.removed.isEmpty)
        #expect(log.currentPaths == [second])

        // Deleted: removed, named by the path it was last reported under (the file has none any more).
        try FileManager.default.removeItem(atPath: second)
        let removedAfter = try await waitFor("the deleted file to be reported as removed", in: log, scratch) { $0.removed == [second] }
        #expect(log.currentPaths.isEmpty)
        #expect(log.added.count == 1)
        print("ExplorerSearch live: created file reported after \(seconds(createdAfter)) s, rename after \(seconds(renamedAfter)) s, removal after \(seconds(removedAfter)) s")

        // Every event came on the runner's queue: live updates need no run loop either.
        #expect(log.all.allSatisfy { $0.queueLabel == SpotlightQueryRunner.queueLabel && !$0.onMainThread })

        // After stop() nothing more is delivered. A second runner shows that Spotlight did find the
        // file created afterwards, so the first one's silence is its own.
        runner.stop()
        let delivered = log.count
        let late = try scratch.create("\(word) late.txt")
        let witness = try SpotlightQueryRunner(request)
        defer { witness.stop() }
        let witnessLog = EventLog()
        witness.start(witnessLog.handler)
        try await waitFor("a second runner to find the file made after the first was stopped", in: witnessLog, scratch) { $0.currentPaths == [late] }
        witness.stop()
        try await Task.sleep(for: .milliseconds(500))
        #expect(log.count == delivered)
    }

    @Test func aFileThatStopsMatchingIsRemovedAndOneThatStartsIsAdded() async throws {
        let scratch = try await ScratchFolder.forALiveTest()
        defer { scratch.remove() }
        let word = scratch.word
        let request = try #require(SpotlightRequest(typedText: word, nameOnly: true, scopes: [scratch.path]))
        let plain = try scratch.create("plain note.txt")
        let runner = try SpotlightQueryRunner(request)
        defer { runner.stop() }
        let log = EventLog()
        runner.start(log.handler)
        try await waitFor("the folder to be gathered", in: log, scratch) { $0.hasFinished }

        // Renamed so that it matches: to this query it is a new result.
        let matching = scratch.file("\(word) note.txt")
        try FileManager.default.moveItem(atPath: plain, toPath: matching)
        try await waitFor("the file renamed into a match to be added", in: log, scratch) { $0.currentPaths == [matching] }
        // Renamed so that it no longer matches: removed, by the path it had as a result.
        try FileManager.default.moveItem(atPath: matching, toPath: plain)
        try await waitFor("the file renamed out of a match to be removed", in: log, scratch) { $0.removed == [matching] }
        runner.stop()
        #expect(log.currentPaths.isEmpty)
    }

    @Test func aMoveInsideTheSearchedFolderIsAChangeAndAMoveOutOfItARemoval() async throws {
        let scratch = try await ScratchFolder.forALiveTest()
        defer { scratch.remove() }
        let word = scratch.word
        let inside = try scratch.createFolder("inside"), deeper = try scratch.createFolder("inside/deeper")
        let outside = try scratch.createFolder("outside")
        let start = try scratch.create("inside/\(word) note.txt")
        // Only "inside" is searched.
        let request = try #require(SpotlightRequest(typedText: word, scopes: [inside]))
        let runner = try SpotlightQueryRunner(request)
        defer { runner.stop() }
        let log = EventLog()
        runner.start(log.handler)
        try await waitFor("the file to be found where it was made", in: log, scratch) { $0.currentPaths == [start] }

        // Moved into a folder further down: the same result, at another path.
        let moved = deeper + "/\(word) note.txt"
        try FileManager.default.moveItem(atPath: start, toPath: moved)
        try await waitFor("the move further down to be reported as a change of path", in: log, scratch) {
            $0.changed.contains { $0.previousPath == start && $0.result.path == moved && $0.isMove }
        }
        #expect(log.removed.isEmpty)

        // Moved out of the searched folder: gone from the results. The file still exists and has a path,
        // the new one; what is reported is the path the result was last delivered under.
        let away = outside + "/\(word) note.txt"
        try FileManager.default.moveItem(atPath: moved, toPath: away)
        try await waitFor("the move out of the searched folder to be reported as a removal", in: log, scratch) { $0.removed == [moved] }
        #expect(log.currentPaths.isEmpty)
        #expect(!log.added.contains { $0.path == away })

        // Moved back in: a new result.
        try FileManager.default.moveItem(atPath: away, toPath: start)
        try await waitFor("the file moved back in to be added again", in: log, scratch) { $0.currentPaths == [start] }
        runner.stop()
        #expect(log.added.map(\.path) == [start, start])
    }

    // MARK: Paths

    @Test func pathsAreTheOnesFinderShowsWhateverElseIsAskedFor() async throws {
        let scratch = try await ScratchFolder.forALiveTest()
        defer { scratch.remove() }
        let file = try scratch.create("\(scratch.word) one.txt")
        _ = try await waitUntilIndexed([file], in: scratch)
        let query = try #require(SpotlightQueries.typedText(scratch.word))
        let name = kMDItemFSName as String, size = kMDItemFSSize as String

        // The same file found with and without attributes: the same path both times, the one the file
        // was created under.
        let plain = try await gather(rawRequest(query, in: scratch.path)).added
        let rich = try await gather(rawRequest(query, in: scratch.path, attributes: [name, size])).added
        #expect(plain == [SpotlightResult(path: file)])
        #expect(rich == [SpotlightResult(path: file, attributes: [name: .string("\(scratch.word) one.txt"), size: .integer(18)])])

        // Why the path is asked of the item and not taken from the batch call that fetches the
        // attributes: on macOS 27.0 that call names a file on the data volume through
        // /System/Volumes/Data. (Either spelling is let through here, so that a system which stops doing
        // so does not fail the test; which one it was is printed.)
        let item = try #require(MDItemCreate(kCFAllocatorDefault, file as CFString))
        #expect(MetadataAttributes.path(of: item) == file)
        let fromTheBatch = MetadataAttributes.valuesTogether(of: [item], attributes: [kMDItemPath as String])?.first?[kMDItemPath as String]?.stringValue
        let throughTheDataVolume = fromTheBatch == "/System/Volumes/Data" + file
        #expect(fromTheBatch == file || throughTheDataVolume)
        print("ExplorerSearch live: the batch call names a file in /Users/Shared \(throughTheDataVolume ? "through /System/Volumes/Data" : "by the path it was created under")")
    }

    // MARK: Dates

    @Test func withinLastRowsCountBackInDaysWeeksMonthsAndYears() async throws {
        let scratch = try await ScratchFolder.forALiveTest()
        defer { scratch.remove() }
        // Files created and last modified a known number of days ago.
        var fileOfAge: [Int: String] = [:]
        for age in [0, 5, 20, 45, 100, 400, 800] {
            fileOfAge[age] = try scratch.create("\(scratch.word) \(age) days old.txt", daysOld: Double(age))
        }
        func aged(_ ages: Int...) -> Set<String> { Set(ages.compactMap { fileOfAge[$0] }) }

        // What each "within last" row has to find. The start of every range lies at least a day away
        // from the nearest file on either side, so the time of day the test runs at does not matter.
        let rows: [(count: Int, unit: SpotlightQueries.DateUnit, files: Set<String>)] = [
            (1, .days, aged(0)),
            (7, .days, aged(0, 5)),
            (30, .days, aged(0, 5, 20)),
            (2, .weeks, aged(0, 5)),
            (3, .weeks, aged(0, 5, 20)),
            (1, .months, aged(0, 5, 20)),
            (2, .months, aged(0, 5, 20, 45)),
            (4, .months, aged(0, 5, 20, 45, 100)),
            (1, .years, aged(0, 5, 20, 45, 100)),
            (2, .years, aged(0, 5, 20, 45, 100, 400)),
            (3, .years, aged(0, 5, 20, 45, 100, 400, 800)),
        ]
        var expectations: [Expectation] = []
        for attribute in [SpotlightQueries.DateAttribute.created, .modified] {
            for row in rows {
                expectations.append(Expectation(what: "\(attribute) within last \(row.count) \(row.unit)",
                                                query: SpotlightQueries.withinLast(row.count, row.unit, of: attribute), files: row.files))
            }
        }
        // The capitals matter. The engine takes a lower-case m or y too, but not as months or years: the
        // files months and years old stay outside.
        let modified = SpotlightQueries.DateAttribute.modified.rawValue
        for bound in ["$time.today(-4m)", "$time.today(-3y)"] {
            expectations.append(Expectation(what: "lower-case unit in \(bound)",
                                            query: SpotlightQueries.inRange(modified, from: bound, to: "$time.today(+1d)"), files: aged(0)))
        }
        // Finder's other date template, with both bounds given outright: ten years back takes them all.
        expectations.append(Expectation(what: "an explicit range of ten years",
                                        query: SpotlightQueries.inRange(modified, from: "$time.today(-3650d)", to: "$time.today(+1d)"),
                                        files: aged(0, 5, 20, 45, 100, 400, 800)))

        let indexing = try await waitUntilIndexed(Set(fileOfAge.values), in: scratch)
        let took = try await expectEventually(expectations, in: scratch)
        print("ExplorerSearch live: \(fileOfAge.count) files of known age were indexed after \(seconds(indexing)) s; \(expectations.count) date rows over them then came out right within \(seconds(took)) s")
    }

    // MARK: Recents

    @Test func recentsFindsTheDocumentsThatWereOpenedAndCarriesTheirDates() async throws {
        let scratch = try await ScratchFolder.forALiveTest()
        defer { scratch.remove() }
        let word = scratch.word
        let lastUsed = kMDItemLastUsedDate as String
        let earlier = try scratch.create("\(word) opened earlier.txt")
        let later = try scratch.create("\(word) opened later.txt")
        let never = try scratch.create("\(word) never opened.txt")
        let folder = try scratch.createFolder("\(word) opened folder")
        // Whole seconds, so that the dates read back are exactly the dates set.
        let now = Date().timeIntervalSince1970.rounded(.down)
        let earlierDate = Date(timeIntervalSince1970: now - 3 * 86_400), laterDate = Date(timeIntervalSince1970: now - 3_600)
        try scratch.setLastOpened(earlierDate, of: earlier)
        try scratch.setLastOpened(laterDate, of: later)
        try scratch.setLastOpened(laterDate, of: folder)

        // Finder's Recents, as read from Finder's own file, pointed at the scratch folder instead of at
        // the user's files. Run live: the files only start to match once Spotlight has taken their dates.
        var request = CannedSearches().load(.recents).request
        #expect(request.attributes == [lastUsed])
        request.scopes = [scratch.path]
        let runner = try SpotlightQueryRunner(request)
        defer { runner.stop() }
        let log = EventLog()
        runner.start(log.handler)
        // Documents that were opened, and only they: not the one never opened, and not the folder,
        // which was "opened" as well but is no document.
        let took = try await waitFor("""
            Recents to find the two opened documents (if it finds none at all, Spotlight no longer takes the \
            last-opened date from the extended attribute this test sets)
            """, in: log, scratch) { $0.currentPaths == [earlier, later] }
        runner.stop()
        #expect(!log.currentPaths.contains(never))
        #expect(!log.currentPaths.contains(folder))

        // Every result came with its last-opened date, the attribute the Recents request asks for.
        let results = log.currentResults
        #expect(results[earlier]?.attributes == [lastUsed: .date(earlierDate)])
        #expect(results[later]?.attributes == [lastUsed: .date(laterDate)])
        // And that is enough to show them as the request says: by that date, newest first.
        let sort = try #require(request.sort)
        #expect(sort == SpotlightRequest.Sort(attribute: lastUsed, ascending: false))
        let ordered = results.values.sorted { one, other in
            let a = one.attributes[sort.attribute]?.dateValue ?? .distantPast, b = other.attributes[sort.attribute]?.dateValue ?? .distantPast
            return sort.ascending ? a < b : a > b
        }
        #expect(ordered.map(\.path) == [later, earlier])
        print("ExplorerSearch live: Recents found two documents by their last-opened dates \(seconds(took)) s after the query started")

        // The "Last opened date" row of the criteria works on the same dates. (The folder has one too:
        // these rows are not limited to documents.)
        try await expectEventually([
            Expectation(what: "last opened within 7 days", query: SpotlightQueries.withinLast(7, of: .lastOpened), files: [earlier, later, folder]),
            Expectation(what: "last opened within 1 day", query: SpotlightQueries.withinLast(1, of: .lastOpened), files: [later, folder]),
            Expectation(what: "ever opened", query: "\(lastUsed) = \"*\"", files: [earlier, later, folder]),
        ], in: scratch)
    }

    @Test func aDocumentOpenedAgainIsReportedWithItsNewDate() async throws {
        // What happens in Recents when a document already listed is opened again: its last-opened date
        // changes, and the runner reports the same result as changed, carrying the new date.
        let scratch = try await ScratchFolder.forALiveTest()
        defer { scratch.remove() }
        let lastUsed = kMDItemLastUsedDate as String
        let document = try scratch.create("\(scratch.word) document.txt")
        let now = Date().timeIntervalSince1970.rounded(.down)
        let firstDate = Date(timeIntervalSince1970: now - 86_400), secondDate = Date(timeIntervalSince1970: now - 60)
        try scratch.setLastOpened(firstDate, of: document)

        var request = CannedSearches().load(.recents).request
        request.scopes = [scratch.path]
        let runner = try SpotlightQueryRunner(request)
        defer { runner.stop() }
        let log = EventLog()
        runner.start(log.handler)
        try await waitFor("Recents to find the document with its first date", in: log, scratch) {
            $0.currentResults[document]?.attributes[lastUsed] == .date(firstDate)
        }

        try scratch.setLastOpened(secondDate, of: document)
        let took = try await waitFor("the document's new date to be reported", in: log, scratch) {
            $0.currentResults[document]?.attributes[lastUsed] == .date(secondDate)
        }
        runner.stop()
        // Reported as a change of the same result at the same path, not as a removal and a new result.
        #expect(log.changed.contains { $0.previousPath == document && !$0.isMove && $0.result.attributes[lastUsed] == .date(secondDate) })
        #expect(log.removed.isEmpty)
        #expect(log.currentPaths == [document])
        print("ExplorerSearch live: a document's new last-opened date was reported \(seconds(took)) s after it was set")
    }

    // MARK: Tags

    @Test func aColourTagSearchAlsoFindsFilesThatOnlyHaveTheOldColourLabel() async throws {
        let scratch = try await ScratchFolder.forALiveTest()
        defer { scratch.remove() }
        let labelled = try scratch.create("\(scratch.word) labelled.txt")
        _ = try scratch.create("\(scratch.word) plain.txt")
        try scratch.setLabel(SpotlightQueries.TagColor.purple.rawValue, of: labelled)
        // The tag name is one no file carries, so only the second half of Finder's string can match: the
        // old colour label on a file with no tags of its own. (No file is given a tag here: a new tag
        // name would show up in Finder's own list of tags.)
        let name = "\(scratch.word) no such tag"
        let purple = SpotlightQueries.tag(named: name, color: .purple)
        // Run live: the file starts to match once Spotlight has taken its label.
        let runner = try SpotlightQueryRunner(rawRequest(purple, in: scratch.path))
        defer { runner.stop() }
        let log = EventLog()
        runner.start(log.handler)
        try await waitFor("the colour-tag search to find the one labelled file", in: log, scratch) { $0.currentPaths == [labelled] }
        runner.stop()
        try await expectEventually([
            Expectation(what: "the label's colour", query: purple, files: [labelled]),
            Expectation(what: "another colour", query: SpotlightQueries.tag(named: name, color: .red), files: []),
            Expectation(what: "the name alone", query: SpotlightQueries.tag(named: name), files: []),
        ], in: scratch)
    }

    // MARK: Kinds

    @Test func sampleFilesLandInTheKindGroupsTheirTypesBelongTo() async throws {
        let scratch = try await ScratchFolder.forALiveTest()
        defer { scratch.remove() }
        let word = scratch.word
        // One file of a known type for every group but applications. (A made-up application is left
        // out on purpose: Spotlight would offer it among the applications for as long as it exists.)
        // A file's type goes by the extension of its name. The text formats get a few lines of text;
        // the others stay empty, so that no importer is handed contents it cannot read.
        typealias Group = SpotlightQueries.KindGroup
        let files: [(group: Group, name: String, contents: String)] = [
            (.mailAndMessages, "kind.eml", "From: sender@example.com\nTo: reader@example.com\nSubject: explorer test\nDate: Tue, 24 Nov 2026 10:00:00 +0000\n\nexplorer test file\n"),
            (.systemSettings, "kind.prefPane", ""),
            (.fonts, "kind.ttf", ""),
            (.eventsAndReminders, "kind.ics", "BEGIN:VCALENDAR\nVERSION:2.0\nPRODID:-//explorer tests//EN\nBEGIN:VEVENT\nUID:explorer-test-1\nDTSTAMP:20261124T100000Z\nDTSTART:20261124T100000Z\nSUMMARY:explorer test\nEND:VEVENT\nEND:VCALENDAR\n"),
            (.movies, "kind.mov", ""),
            (.music, "kind.mp3", ""),
            (.pdf, "kind.pdf", ""),
            (.presentations, "kind.key", ""),
            (.images, "kind.png", ""),
            (.documents, "kind.txt", "explorer test file"),
            (.developer, "kind.swift", "let explorerTest = 1\n"),
            (.spreadsheets, "kind.xls", ""),
            (.other, "kind.zip", ""),
        ]
        var sample: [Group: String] = [:]
        for file in files { sample[file.group] = try scratch.create("\(word) \(file.name)", contents: file.contents) }
        sample[.folders] = try scratch.createFolder("\(word) kind folder")
        #expect(sample.count == Group.allCases.count - 1)
        let indexing = try await waitUntilIndexed(Set(sample.values), in: scratch)

        // Every group's number finds its sample and nothing else; the group left out finds nothing.
        let expectations = Group.allCases.map { group in
            Expectation(what: "\(group)", query: SpotlightQueries.kind(group), files: sample[group].map { [$0] } ?? [])
        }
        try await expectEventually(expectations, in: scratch)
        // And Apple's own reader of typed kinds finds the same one file for each group's word.
        for group in Group.allCases {
            guard let keyword = group.keyword, sample[group] != nil else { continue }
            #expect(try await Mdfind.count(interpreting: "kind:\(keyword)", in: scratch.path) == 1, "kind:\(keyword)")
        }
        print("ExplorerSearch live: \(sample.count) sample files, each in the kind group expected, were indexed after \(seconds(indexing)) s")
    }
}
