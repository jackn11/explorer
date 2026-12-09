import Foundation
import Testing
@testable import ExplorerSearch

/// Typed text with keywords and operators. No search runs here; the comparison with Apple's own reader
/// (`mdfind -interpret`) is in `SpotlightCountTests`.
@Suite struct TypedKeywordsTests {
    @Test func plainWordsKeepFindersOwnStrings() {
        for text in ["report", "two words", "\"a phrase\" and more", "  "] {
            #expect(TypedKeywords.query(text) == SpotlightQueries.typedText(text))
        }
    }

    @Test func kindNameAndTagAreRead() {
        #expect(TypedKeywords.query("kind:pdf") == "(_kMDItemGroupId = 11)")
        #expect(TypedKeywords.query("kind:images") == "(_kMDItemGroupId = 13)")
        #expect(TypedKeywords.query("KIND:App") == "(_kMDItemGroupId = 8)")
        #expect(TypedKeywords.query("kind: folder") == "(_kMDItemGroupId = 9)")
        #expect(TypedKeywords.query("kind:pdf report") == "((_kMDItemGroupId = 11)) && ((** = \"report*\"cdw))")
        #expect(TypedKeywords.query("name:inv") == "(kMDItemDisplayName = \"inv*\"cdw)")
        #expect(TypedKeywords.query("name:\"final draft\"") == "(kMDItemDisplayName = \"final draft\"cdw)")
        #expect(TypedKeywords.query("tag:Red") == "(kMDItemUserTags = \"Red*\"cdw)")
        #expect(TypedKeywords.query("author:kim") == "(kMDItemAuthors = \"kim*\"cdw)")
        // Apple's other words for a kind, of several words too; what follows them is searched for.
        #expect(TypedKeywords.query("kind:applications") == "(_kMDItemGroupId = 8)")
        #expect(TypedKeywords.query("kind:song") == "(_kMDItemGroupId = 10)")
        #expect(TypedKeywords.query("kind:system preferences") == "(_kMDItemGroupId = 3)")
        #expect(TypedKeywords.query("kind:pdf document report") == "((_kMDItemGroupId = 11)) && ((** = \"report*\"cdw))")
        #expect(TypedKeywords.query("kind:\"pdf documents\"") == "(_kMDItemGroupId = 11)")
        #expect(TypedKeywords.query("kind:text") == TypedKeywords.textKind)
        // A word that is no kind of Apple's table: the kind as Finder shows it.
        #expect(TypedKeywords.query("kind:jpeg") == "(kMDItemKind = \"jpeg*\"cdw)")
        #expect(TypedKeywords.query("kind:zebra stripes") == "((kMDItemKind = \"zebra*\"cdw)) && ((** = \"stripes*\"cdw))")
        // A keyword with nothing after it asks for nothing.
        #expect(TypedKeywords.query("kind:") == nil)
    }

    @Test func operatorsCombineAsSpotlightReadsThem() {
        #expect(TypedKeywords.query("cats OR dogs") == "((** = \"cats*\"cdw)) || ((** = \"dogs*\"cdw))")
        #expect(TypedKeywords.query("cats NOT dogs") == "((** = \"cats*\"cdw)) && (!((** = \"dogs*\"cdw)))")
        #expect(TypedKeywords.query("cats -dogs") == TypedKeywords.query("cats NOT dogs"))
        #expect(TypedKeywords.query("cats AND dogs") == "((** = \"cats*\"cdw)) && ((** = \"dogs*\"cdw))")
        // NOT binds tightest, then the words next to each other, then OR.
        #expect(TypedKeywords.query("a b OR NOT c") == "(((** = \"a*\"cdw)) && ((** = \"b*\"cdw))) || (!((** = \"c*\"cdw)))")
        #expect(TypedKeywords.query("kind:pdf -name:draft")
                == "((_kMDItemGroupId = 11)) && (!((kMDItemDisplayName = \"draft*\"cdw)))")
        // Operators in small letters are words.
        #expect(TypedKeywords.query("cats or dogs") == SpotlightQueries.typedText("cats or dogs"))
        // Operators with nothing to join ask for nothing more.
        #expect(TypedKeywords.query("OR") == nil)
        #expect(TypedKeywords.query("cats OR") == "(** = \"cats*\"cdw)")
    }

    @Test func datesAreApplesOwnStrings() {
        #expect(TypedKeywords.query("date:today")
                == "(InRange(kMDItemLastUsedDate,$time.today,$time.today(+1)) || (InRange(kMDItemDueDate,$time.today,$time.today(+1))))")
        #expect(TypedKeywords.query("date:this week report")
                == "((InRange(kMDItemLastUsedDate,$time.this_week,$time.this_week(+1)) || (InRange(kMDItemDueDate,$time.this_week,$time.this_week(+1)))))"
                + " && ((** = \"report*\"cdw))")
        #expect(TypedKeywords.query("date:Yesterday")
                == "(InRange(kMDItemLastUsedDate,$time.today(-1),$time.today) || (InRange(kMDItemDueDate,$time.today(-1),$time.today)))")
        // Something that is no date: plain words, and the window is told.
        #expect(TypedKeywords.query("date:someday") == SpotlightQueries.typedText("date:someday"))
        #expect(TypedKeywords.unknownKeywords(in: "date:someday report") == ["date:"])
    }

    @Test func daysWrittenOutAreReadFromMidnightToMidnight() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(identifier: "UTC"))
        let day = "$time.iso(2026-11-25T00:00:00Z)"
        let next = "$time.iso(2026-11-26T00:00:00Z)"
        #expect(TypedKeywords.query("created:11/25/26", calendar: utc)
                == "(InRange(kMDItemContentCreationDate,\(day),\(next)) || InRange(kMDItemFSCreationDate,\(day),\(next)))")
        #expect(TypedKeywords.query("created:2026-11-25", calendar: utc) == TypedKeywords.query("created:11/25/2026", calendar: utc))
        #expect(TypedKeywords.query("modified:>11/25/26", calendar: utc)
                == "(kMDItemContentModificationDate >= \(next) || kMDItemFSContentChangeDate >= \(next))")
        #expect(TypedKeywords.query("modified:>=11/25/26", calendar: utc)
                == "(kMDItemContentModificationDate >= \(day) || kMDItemFSContentChangeDate >= \(day))")
        #expect(TypedKeywords.query("created:<11/25/26", calendar: utc)
                == "(kMDItemContentCreationDate < \(day) || kMDItemFSCreationDate < \(day))")
        #expect(TypedKeywords.query("created:<=11/25/26", calendar: utc)
                == "(kMDItemContentCreationDate < \(next) || kMDItemFSCreationDate < \(next))")
        // A range runs from the first day's start to the end of the last.
        let range = try #require(TypedKeywords.query("created:11/1/26-11/25/26", calendar: utc))
        #expect(range.hasPrefix("(InRange(kMDItemContentCreationDate,$time.iso(2026-11-01T00:00:00Z),\(next))"))
        // date: looks at the dates of the content, of the last change and of the last opening, and not
        // at the date the file was created (created: does), as Apple's reader.
        #expect(TypedKeywords.query("date:11/25/26", calendar: utc)
                == "(InRange(kMDItemContentCreationDate,\(day),\(next)) || InRange(kMDItemContentModificationDate,\(day),\(next))"
                + " || InRange(kMDItemFSContentChangeDate,\(day),\(next)) || InRange(kMDItemLastUsedDate,\(day),\(next)))")
        #expect(TypedKeywords.query("date:>11/25/26", calendar: utc)?.contains("kMDItemFSCreationDate") == false)
        // The words work after created: and modified: too.
        #expect(TypedKeywords.query("created:this week")
                == "(InRange(kMDItemContentCreationDate,$time.this_week,$time.this_week(+1)) || InRange(kMDItemFSCreationDate,$time.this_week,$time.this_week(+1)))")
        // A day that does not exist, or a range the wrong way round, is no date.
        #expect(TypedKeywords.unknownKeywords(in: "created:2/30/26") == ["created:"])
        #expect(TypedKeywords.unknownKeywords(in: "created:11/25/26-11/1/26") == ["created:"])
        #expect(TypedKeywords.unknownKeywords(in: "created:11/25/26 modified:<1/1/27 date:>=2026-01-01").isEmpty)
    }

    @Test func keywordsNotReadYetAreSaid() {
        #expect(TypedKeywords.unknownKeywords(in: "title:today report") == ["title:"])
        #expect(TypedKeywords.unknownKeywords(in: "kind:pdf name:x tag:Red date:today author:kim").isEmpty)
        #expect(TypedKeywords.unknownKeywords(in: "12:30 http://example.com").isEmpty)
    }
}
