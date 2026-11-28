import CoreServices
import Foundation
import Testing
@testable import ExplorerSearch

extension SpotlightTests {
    /// The runner against Apple's own `mdfind`, in sealed system folders: the same raw query has to find the
    /// same number of items through both.
    @Suite struct SpotlightCountTests {
        struct Case: Sendable {
            let name: String
            let query: String
        }

        /// Strings built by `SpotlightQueries`, one per kind of fragment.
        static let cases: [Case] = {
            var cases: [Case] = []
            func add(_ name: String, _ query: String?) {
                if let query { cases.append(Case(name: name, query: query)) }
            }
            add("one word", SpotlightQueries.typedText("calc"))
            add("one word, many matches", SpotlightQueries.typedText("a"))
            add("two words", SpotlightQueries.typedText("font book"))
            add("three words", SpotlightQueries.typedText("quick time player"))
            add("phrase", SpotlightQueries.typedText(#""font book""#))
            add("phrase and word", SpotlightQueries.typedText(#""activity monitor" util"#))
            add("open phrase", SpotlightQueries.typedText(#""system info"#))
            add("name only", SpotlightQueries.nameOnly("term"))
            add("name only, two words", SpotlightQueries.nameOnly("system info"))
            add("contents", SpotlightQueries.contents("apple"))
            add("kind applications", SpotlightQueries.kind(.applications))
            add("kind folders", SpotlightQueries.kind(.folders))
            add("kind developer", SpotlightQueries.kind(.developer))
            add("kind other", SpotlightQueries.kind(.other))
            add("created within 10 years", SpotlightQueries.withinLast(3650, of: .created))
            add("created within 30 days", SpotlightQueries.withinLast(30, of: .created))
            add("created within 12 weeks", SpotlightQueries.withinLast(12, .weeks, of: .created))
            add("created within 2 months", SpotlightQueries.withinLast(2, .months, of: .created))
            add("created within 1 year", SpotlightQueries.withinLast(1, .years, of: .created))
            add("modified within 10 years", SpotlightQueries.withinLast(3650, of: .modified))
            add("created this year", SpotlightQueries.inRange("kMDItemContentCreationDate", from: "$time.this_year", to: "$time.this_year(+1)"))
            add("colour tag", SpotlightQueries.tag(named: "Purple", color: .purple))
            add("plain tag", SpotlightQueries.tag(named: "NAME"))
            add("extension app", SpotlightQueries.fileExtension("app"))
            add("extension bundle", SpotlightQueries.fileExtension(".bundle"))
            add("all", SpotlightQueries.all([SpotlightQueries.kind(.applications), SpotlightQueries.withinLast(3650, of: .created)]))
            add("any", SpotlightQueries.any([SpotlightQueries.kind(.applications), SpotlightQueries.kind(.folders)]))
            add("not", SpotlightQueries.not(SpotlightQueries.kind(.applications)))
            add("none", SpotlightQueries.none([SpotlightQueries.kind(.applications), SpotlightQueries.kind(.folders)]))
            add("word with the filter", SpotlightQueries.typedText("system").map(SpotlightQueries.finderFilter))
            add("everything with the filter", SpotlightQueries.finderFilter("* = *"))
            add("recents query with the filter", CannedSearches.builtIn(.recents).queryString)
            add("shared query with the filter", CannedSearches.builtIn(.shared).queryString)
            add("shared with me query with the filter", CannedSearches.builtIn(.sharedWithMe).queryString)
            add("shared by me query with the filter", CannedSearches.builtIn(.sharedByMe).queryString)
            return cases
        }()

        static let folders = [SystemFolders.applications, SystemFolders.coreServices]

        /// A comparison that did not come out equal, for the failure message.
        struct Mismatch: Sendable, CustomStringConvertible {
            let what: String
            let folder: String
            let runner: Int
            let reference: Int
            var description: String { "\(what) in \(folder): runner \(runner), mdfind \(reference)" }
        }

        /// Runs the query through the runner and through `mdfind -literal`, up to three times: the index of
        /// a sealed folder does not change, but a count taken across midnight or during a system reindex
        /// would differ once.
        private static func compare(_ query: String, in folder: String) async throws -> (runner: Int, mdfind: Int, distinct: Int) {
            var last = (runner: -1, mdfind: -2, distinct: -3)
            for _ in 0..<3 {
                let log = try await gather(rawRequest(query, in: folder))
                let paths = log.added.map(\.path)
                last = (paths.count, try await Mdfind.count(literal: query, in: folder), Set(paths).count)
                if last.runner == last.mdfind { break }
            }
            return last
        }

        @Test func rawQueriesFindWhatMdfindFinds() async throws {
            let pairs = Self.folders.flatMap { folder in Self.cases.map { (testCase: $0, folder: folder) } }
            let outcomes = try await forEach(pairs) { pair -> (mismatch: Mismatch?, repeated: Bool, found: Int) in
                let counts = try await Self.compare(pair.testCase.query, in: pair.folder)
                let mismatch = counts.runner == counts.mdfind ? nil
                    : Mismatch(what: "\(pair.testCase.name) [\(pair.testCase.query)]", folder: pair.folder, runner: counts.runner, reference: counts.mdfind)
                return (mismatch, counts.distinct != counts.runner, counts.runner)
            }
            #expect(outcomes.count == Self.cases.count * Self.folders.count)
            let mismatches = outcomes.compactMap(\.mismatch)
            #expect(mismatches.isEmpty, "\(mismatches)")
            // No result is delivered twice.
            #expect(outcomes.filter(\.repeated).isEmpty)
            // Most of the cases find something: equal counts are not all zeros.
            #expect(outcomes.filter { $0.found > 0 }.count > outcomes.count / 2)
        }

        @Test func theComparisonIsNotVacuous() async throws {
            // The folders hold what the cases look for: the counts being compared are not all zero.
            #expect(try await Mdfind.count(literal: "* = *", in: SystemFolders.applications) > 50)
            #expect(try await Mdfind.count(literal: SpotlightQueries.kind(.applications), in: SystemFolders.applications) > 50)
            #expect(try await Mdfind.count(literal: SpotlightQueries.kind(.developer), in: SystemFolders.coreServices) > 50)
            #expect(try await Mdfind.count(literal: SpotlightQueries.withinLast(3650, of: .created), in: SystemFolders.coreServices) > 500)
            let filtered = try await Mdfind.count(literal: SpotlightQueries.finderFilter("* = *"), in: SystemFolders.coreServices)
            let everything = try await Mdfind.count(literal: "* = *", in: SystemFolders.coreServices)
            // In CoreServices nearly everything is a system support file: the filter leaves a small rest.
            #expect(filtered > 0 && filtered < everything / 10)
            // Without -literal, mdfind reads a raw date query as typed text and finds nothing: the reason
            // every comparison here passes -literal.
            #expect(try await Mdfind.count(unflagged: SpotlightQueries.withinLast(3650, of: .created), in: SystemFolders.applications) == 0)
            #expect(try await Mdfind.count(literal: SpotlightQueries.withinLast(3650, of: .created), in: SystemFolders.applications) > 50)
        }

        // MARK: Typed text against Apple's own reader

        static let typedTexts = [
            "calc", "monitor", "font", "a", "system",
            "font book", "book font", "activity monitor", "disk util", "text edit", "quick time player", "time machine",
            "system info", "air port", "b f", "FONT Book", "fönt",
            #""font book""#, #""system info""#, #""font""#, #""a""#, #"book "font""#, #""font" book"#,
            #""font bo"#, #"font "bo"#, "\u{201C}font book\u{201D}",
        ]

        @Test func typedTextFindsWhatMdfindInterpretFinds() async throws {
            let pairs = Self.folders.flatMap { folder in Self.typedTexts.map { (text: $0, folder: folder) } }
            let outcomes = try await forEach(pairs) { pair -> (mismatch: Mismatch?, found: Int) in
                let query = try #require(SpotlightQueries.typedText(pair.text))
                var runner = -1, interpreted = -2
                for _ in 0..<3 {
                    runner = try await gather(rawRequest(query, in: pair.folder)).added.count
                    interpreted = try await Mdfind.count(interpreting: pair.text, in: pair.folder)
                    if runner == interpreted { break }
                }
                let mismatch = runner == interpreted ? nil
                    : Mismatch(what: "typed \(pair.text) built [\(query)]", folder: pair.folder, runner: runner, reference: interpreted)
                return (mismatch, runner)
            }
            #expect(outcomes.count == Self.typedTexts.count * Self.folders.count)
            let mismatches = outcomes.compactMap(\.mismatch)
            #expect(mismatches.isEmpty, "\(mismatches)")
            #expect(outcomes.filter { $0.found > 0 }.count > outcomes.count / 2)
        }

        // MARK: Typed keywords against Apple's own reader

        static let keywordTexts = [
            "kind:app", "kind:apps", "kind:folder", "kind:pdf", "kind:image", "kind:font", "kind:document",
            "kind:app calc", "calc OR monitor", "monitor NOT activity", "monitor -activity", "kind:app NOT calc",
            "name:calc", #"name:"font book""#, "kind:applications", "kind:song", "kind:developer", "kind:settings",
            "kind:text", "kind:html", "kind:json", "kind:png", "date:today", "date:this year", "date:yesterday", "author:apple",
            "kind:app date:this year", "kind:png OR kind:jpeg",
            "created:>10/1/26", "created:<10/1/26", "modified:<10/1/26", "modified:>10/1/26", "date:>10/1/26", "created:>=10/1/26",
            "created:<=10/1/26",
        ]

        /// Explorer's keyword reader finds what Apple's own reader finds, in the sealed system folders.
        /// True for an item whose file was changed (its contents, its name or its attributes) within the
        /// last week. In the sealed system folders that is the system at work on the few bundles it keeps up
        /// to date there, and Spotlight's records of those stay half written for a good while: once the six
        /// MobileDevices bundles in CoreTypes had just been touched, and for the next
        /// quarter of an hour at least their creation date was "on or after" any day and "before" none, and
        /// they had no content dates at all. Explorer's query for `date:>10/1/26`, which also asks about
        /// the file's own dates, found them; Apple's reader did not (593 against 587). A day was not long
        /// enough: after the system rewrote the same six bundles one evening, Apple's reader still missed
        /// them more than a day later (594 against 588), though every date Spotlight kept for them was after
        /// the day asked about. Records in that state say nothing about how the two read typed text, so such
        /// items are left out.
        static func wasChangedLately(_ path: String) -> Bool {
            let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.attributeModificationDateKey])
            guard let changed = values?.attributeModificationDate else { return false }
            return changed > Date().addingTimeInterval(-7 * 86_400)
        }

        @Test func typedKeywordsFindWhatMdfindInterpretFinds() async throws {
            let pairs = Self.folders.flatMap { folder in Self.keywordTexts.map { (text: $0, folder: folder) } }
            let outcomes = try await forEach(pairs) { pair -> (mismatch: Mismatch?, found: Int) in
                let query = try #require(TypedKeywords.query(pair.text))
                var ours: [String] = []
                var runner = -1, interpreted = -2
                for _ in 0..<3 {
                    ours = try await gather(rawRequest(query, in: pair.folder)).added.map(\.path)
                    runner = ours.count
                    interpreted = try await Mdfind.count(interpreting: pair.text, in: pair.folder)
                    if runner == interpreted { break }
                }
                guard runner != interpreted else { return (nil, runner) }
                // Unequal counts: which items one side has and the other has not. Items the system changed
                // within the last week are left out of the comparison (`wasChangedLately`).
                let theirs = try await Mdfind.paths(interpreting: pair.text, in: pair.folder)
                let differing = Set(ours).symmetricDifference(theirs).filter { !Self.wasChangedLately($0) }
                let mismatch = differing.isEmpty ? nil
                    : Mismatch(what: "typed \(pair.text) built [\(query)], \(differing.count) settled items differ", folder: pair.folder,
                               runner: runner, reference: interpreted)
                return (mismatch, runner)
            }
            #expect(outcomes.count == Self.keywordTexts.count * Self.folders.count)
            let mismatches = outcomes.compactMap(\.mismatch)
            #expect(mismatches.isEmpty, "\(mismatches)")
            #expect(outcomes.filter { $0.found > 0 }.count > outcomes.count / 3)
        }

        @Test func aClosedPhraseAndAnOpenOneDiffer() async throws {
            // The reason a closed phrase gets no "*": as whole words "a" matches a handful of items in
            // CoreServices, as the start of a word it matches hundreds.
            let exact = try await Mdfind.count(interpreting: #""a""#, in: SystemFolders.coreServices)
            let prefix = try await Mdfind.count(interpreting: "a", in: SystemFolders.coreServices)
            #expect(exact > 0 && prefix > exact * 10)
            let builtExact = try await gather(rawRequest(try #require(SpotlightQueries.typedText(#""a""#)), in: SystemFolders.coreServices)).added.count
            let builtPrefix = try await gather(rawRequest(try #require(SpotlightQueries.typedText("a")), in: SystemFolders.coreServices)).added.count
            #expect(builtExact == exact)
            #expect(builtPrefix == prefix)
        }

        // MARK: Requests end to end

        @Test func aTypedRequestRunsWithTheFilter() async throws {
            let request = try #require(SpotlightRequest(typedText: "system", scopes: [SystemFolders.coreServices]))
            let filtered = try await gather(request).added.count
            #expect(filtered == (try await Mdfind.count(literal: request.queryString, in: SystemFolders.coreServices)))
            let unfiltered = try await Mdfind.count(literal: request.rawQuery, in: SystemFolders.coreServices)
            #expect(filtered < unfiltered)
        }

        @Test func aRequestWithSeveralScopesSearchesAllOfThem() async throws {
            let query = SpotlightQueries.kind(.applications)
            let both = SpotlightRequest(rawQuery: query, scopes: [SystemFolders.applications, SystemFolders.coreServices], appliesFinderFilter: false)
            let found = try await gather(both).added.count
            let separately = try await Mdfind.count(literal: query, in: SystemFolders.applications)
                + (try await Mdfind.count(literal: query, in: SystemFolders.coreServices))
            #expect(found == separately)
        }

        @Test func theScopeNamesAreTheSystemsOwn() {
            #expect(SpotlightScope.computer == kMDQueryScopeComputer as String)
            #expect(SpotlightScope.home == kMDQueryScopeHome as String)
            #expect(SpotlightScope.network == kMDQueryScopeNetwork as String)
            #expect(SpotlightScope.allIndexed == kMDQueryScopeAllIndexed as String)
            #expect(SpotlightScope.computerIndexed == kMDQueryScopeComputerIndexed as String)
            #expect(SpotlightScope.networkIndexed == kMDQueryScopeNetworkIndexed as String)
            #expect(SpotlightScope.myFiles == "kMDQueryScopeMyFiles")
        }

        @Test func scopeNamesAreTakenByTheEngine() async throws {
            // "This Mac" finds the system's own Calculator by its bundle identifier.
            let calculator = SpotlightRequest(rawQuery: #"kMDItemCFBundleIdentifier == "com.apple.calculator""#,
                                              scopes: [SpotlightScope.computer], appliesFinderFilter: false)
            let found = try await gather(calculator).added.contains { $0.path == "/System/Applications/Calculator.app" }
            #expect(found)
            // The scope of Finder's canned searches is accepted as a string: a query that can match nothing
            // (so nothing of the user's is read) runs to its end.
            let nothing = SpotlightRequest(rawQuery: "kMDItemFSName == \"explorer-tests-no-such-file-\(UUID().uuidString)\"",
                                           scopes: [SpotlightScope.myFiles], appliesFinderFilter: true)
            let log = try await gather(nothing)
            #expect(log.hasFinished)
            #expect(log.added.isEmpty)
        }
    }
}
