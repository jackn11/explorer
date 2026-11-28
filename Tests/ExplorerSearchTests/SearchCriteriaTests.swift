import ExplorerCore
import Foundation
import Testing
@testable import ExplorerSearch

/// Finder's criteria rows as a tree, and the query text each gives. No search is run here.
@Suite struct SearchCriteriaTests {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    @Test func eachRowGivesItsString() {
        #expect(SearchCriterion.kind(.pdf).query() == SpotlightQueries.kind(.pdf))
        #expect(SearchCriterion.fileExtension(".ttf").query() == "(_kMDItemFileName = \"*.ttf\"c)")
        #expect(SearchCriterion.tag("Red").query() == "(kMDItemUserTags = \"Red\"cd)")
        #expect(SearchCriterion.contents("budget").query() == "(kMDItemTextContent = \"budget*\"cdw)")
        #expect(SearchCriterion.rawQuery("  kMDItemFSSize > 1000 ").query() == "kMDItemFSSize > 1000")
    }

    @Test func namesAreComparedAsTheWordsSay() {
        #expect(SearchCriterion.name(.matches, "report").query() == "(kMDItemDisplayName = \"report*\"cdw)")
        #expect(SearchCriterion.name(.contains, "port").query() == "(kMDItemDisplayName = \"*port*\"cd)")
        #expect(SearchCriterion.name(.beginsWith, "rep").query() == "(kMDItemDisplayName = \"rep*\"cd)")
        #expect(SearchCriterion.name(.endsWith, ".pdf").query() == "(kMDItemDisplayName = \"*.pdf\"cd)")
        #expect(SearchCriterion.name(.isExactly, "a \"b\"").query() == "(kMDItemDisplayName = \"a \\\"b\\\"\"cd)")
        #expect(SearchCriterion.name(.isNot, "x").query() == "(kMDItemDisplayName != \"x\"cd)")
        // Nothing typed: no row.
        #expect(SearchCriterion.name(.contains, "  ").query() == nil)
    }

    @Test func datesUseFindersRangesAndDaysFromMidnight() throws {
        let opened = SpotlightQueries.DateAttribute.lastOpened
        #expect(SearchCriterion.date(opened, .withinLast(7, .days)).query()
                == "InRange(kMDItemLastUsedDate,$time.today(-7d),$time.today(+1d))")
        #expect(SearchCriterion.date(opened, .today).query() == "InRange(kMDItemLastUsedDate,$time.today,$time.today(+1d))")
        #expect(SearchCriterion.date(opened, .thisWeek).query() == "InRange(kMDItemLastUsedDate,$time.this_week,$time.this_week(+1))")
        let day = try #require(utc.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 15)))
        let created = SpotlightQueries.DateAttribute.created
        #expect(SearchCriterion.date(created, .before(day)).query(calendar: utc) == "(kMDItemContentCreationDate < $time.iso(2026-11-25T00:00:00Z))")
        #expect(SearchCriterion.date(created, .after(day)).query(calendar: utc) == "(kMDItemContentCreationDate >= $time.iso(2026-11-26T00:00:00Z))")
        #expect(SearchCriterion.date(created, .exactly(day)).query(calendar: utc)
                == "InRange(kMDItemContentCreationDate,$time.iso(2026-11-25T00:00:00Z),$time.iso(2026-11-26T00:00:00Z))")
    }

    @Test func rowsTravelWithAPlaceAndComeBackTheSame() throws {
        let rows = SearchCriterion.all([.kind(.pdf), .any([.name(.contains, "report"), .contentType("public.archive")]),
                                        .date(.lastOpened, .withinLast(2, .weeks)), .name(.beginsWith, "")])
        let filter = try #require(rows.filter())
        #expect(filter.query == rows.query())
        #expect(SearchCriterion(filter: filter) == rows)
        // Rows with nothing filled in are no filter.
        #expect(SearchCriterion.all([.name(.contains, "")]).filter() == nil)
        #expect(SearchCriterion.contentType("public.archive").query() == "(kMDItemContentTypeTree = public.archive)")
        #expect(SearchCriterion.contentType("odd type").query() == "(kMDItemContentTypeTree = \"odd type\")")
        #expect(SearchCriterion.kindNamed("jpeg").query() == "((kMDItemContentTypeTree = \"jpeg*\"cdw)) || ((kMDItemKind = \"jpeg*\"cdw))")
        #expect(SearchCriterion.kindNamed(" ").query() == nil)
    }

    /// The tokens of the search field travel with a place beside its rows: the query is that of both, each
    /// comes back the same, and without tokens the filter is the rows' own.
    @Test func tokensTravelWithAPlaceBesideItsRows() throws {
        let pdf = SearchToken(heading: "Kinds", title: "PDF", criterion: .kind(.pdf))
        let red = SearchToken(heading: "Tags", title: "Red", criterion: .tag("Red"))
        let rows = SearchCriterion.all([.name(.contains, "plan")])
        #expect(SearchFilter.make(rows: nil, tokens: []) == nil)
        #expect(SearchFilter.make(rows: rows, tokens: []) == rows.filter())
        // Tokens alone: their query, no rows to show.
        let alone = try #require(SearchFilter.make(rows: nil, tokens: [pdf, red]))
        #expect(alone.query == SpotlightQueries.all([pdf, red].compactMap { $0.criterion.query() }))
        #expect(alone.searchTokens == [pdf, red])
        #expect(SearchCriterion(filter: alone) == .all([]))
        // With rows: the rows' query first, and the rows come back as they were.
        let both = try #require(SearchFilter.make(rows: rows, tokens: [pdf]))
        #expect(both.query == SpotlightQueries.all([try #require(rows.query()), try #require(pdf.criterion.query())]))
        #expect(SearchCriterion(filter: both) == rows)
        #expect(both.searchTokens == [pdf])
        // The same tokens are the same filter; other tokens another.
        #expect(SearchFilter.make(rows: rows, tokens: [pdf]) == both)
        #expect(SearchFilter.make(rows: rows, tokens: [red]) != both)
        #expect(try #require(rows.filter()).searchTokens.isEmpty)
    }

    @Test func rowsAboutAnyAttributeAreBuiltLikeTheNameAndDateRows() {
        #expect(SearchCriterion.attribute("kMDItemAuthors", .text(.contains, "kim")).query() == "(kMDItemAuthors = \"*kim*\"cd)")
        #expect(SearchCriterion.attribute("kMDItemAuthors", .text(.matches, "kim lee")).query()
                == "(kMDItemAuthors = \"kim*\"cdw) && (kMDItemAuthors = \"lee*\"cdw)")
        #expect(SearchCriterion.attribute("kMDItemAuthors", .text(.isNot, " ")).query() == nil)
        #expect(SearchCriterion.attribute("kMDItemFSSize", .number(.isGreaterThan, 1_500_000)).query() == "(kMDItemFSSize > 1500000)")
        #expect(SearchCriterion.attribute("kMDItemDurationSeconds", .number(.isLessThan, 2.5)).query() == "(kMDItemDurationSeconds < 2.5)")
        #expect(SearchCriterion.attribute("kMDItemPixelHeight", .number(.equals, 1080)).query() == "(kMDItemPixelHeight == 1080)")
        #expect(SearchCriterion.attribute("kMDItemPixelHeight", .number(.isNot, 1080)).query() == "(kMDItemPixelHeight != 1080)")
        #expect(SearchCriterion.attribute("kMDItemDueDate", .date(.today)).query() == "InRange(kMDItemDueDate,$time.today,$time.today(+1d))")
        #expect(SearchCriterion.attribute("kMDItemHasAlphaChannel", .flag(true)).query() == "(kMDItemHasAlphaChannel == 1)")
        #expect(SearchCriterion.attribute("kMDItemHasAlphaChannel", .flag(false)).query() == "(kMDItemHasAlphaChannel == 0)")
        // Finder's own strings for the visibility row.
        #expect(SearchCriterion.visibility(.visible).query() == "(kMDItemFSInvisible = 0)")
        #expect(SearchCriterion.visibility(.invisible).query() == "(kMDItemFSInvisible = 1)")
        #expect(SearchCriterion.visibility(.either).query() == "(kMDItemFSInvisible = *)")
        #expect(SearchCriterion.label(6).query() == "(kMDItemFSLabel = 6)")
    }

    @Test func theIncludedRowsChangeHowTheSearchRunsNotWhatItAsksFor() throws {
        #expect(SearchCriterion.systemFiles(true).query() == nil)
        #expect(SearchCriterion.spotlightItems(true).query() == nil)
        let rows = SearchCriterion.all([.systemFiles(true), .spotlightItems(false)])
        let filter = try #require(rows.filter())
        #expect(filter.query.isEmpty)
        #expect(filter.includesSystemFiles && !filter.includesSpotlightItems)
        #expect(SearchCriterion(filter: filter) == rows)
        // "Aren't included" is how every search runs: no filter of its own.
        #expect(SearchCriterion.all([.systemFiles(false), .spotlightItems(false)]).filter() == nil)
        let both = try #require(SearchCriterion.all([.kind(.pdf), .spotlightItems(true)]).filter())
        #expect(both.query == "((_kMDItemGroupId = 11))")
        #expect(both.includesSpotlightItems && !both.includesSystemFiles)
        // Inside a group the two rows mean nothing (Finder offers them at the top only).
        #expect(SearchCriterion.all([.any([.systemFiles(true)])]).filter() == nil)
    }

    @Test func groupsCombineTheirRowsAndEmptyOnesAskForNothing() {
        let pdfThisWeek = SearchCriterion.all([.kind(.pdf), .date(.modified, .thisWeek)])
        #expect(pdfThisWeek.query() == "(\(SpotlightQueries.kind(.pdf))) && (InRange(kMDItemFSContentChangeDate,$time.this_week,$time.this_week(+1)))")
        #expect(SearchCriterion.any([.tag("Red"), .tag("Blue")]).query() == "((kMDItemUserTags = \"Red\"cd)) || ((kMDItemUserTags = \"Blue\"cd))")
        #expect(SearchCriterion.none([.fileExtension("tmp")]).query() == "(!((_kMDItemFileName = \"*.tmp\"c)))")
        // Rows that ask for nothing are left out; a group of nothing is nothing.
        #expect(SearchCriterion.all([.name(.contains, ""), .kind(.pdf)]).query() == "(\(SpotlightQueries.kind(.pdf)))")
        #expect(SearchCriterion.all([]).query() == nil)
        #expect(SearchCriterion.all([.none([])]).query() == nil)
    }

    /// The system's attribute list, as "Other…" shows it. Read from the Mac's own schema: nothing personal.
    @Test func theSystemsAttributeListHasNamesKindsAndFindersOrder() {
        let all = SearchAttributeCatalog.load()
        #expect(all.count > 100)
        func find(_ name: String) -> SearchAttribute? { all.first { $0.name == name } }
        #expect(find("kMDItemAuthors")?.title == "Authors")
        #expect(find("kMDItemAuthors")?.value == .text)
        #expect(find("kMDItemFSSize")?.value == .number)
        #expect(find("kMDItemFSSize")?.isSize == true)
        #expect(find("kMDItemContentCreationDate")?.value == .date)
        #expect(find("kMDItemFSInvisible")?.value == .flag)
        #expect(find("kMDItemUserTags")?.title == "Tags")
        #expect(all.allSatisfy { !$0.title.isEmpty })
        #expect(all.map(\.title) == all.map(\.title).sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }
}
