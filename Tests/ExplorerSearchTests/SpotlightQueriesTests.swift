import Foundation
import Testing
@testable import ExplorerSearch

/// The query strings, character for character, as read from Finder's own files.
@Suite struct SpotlightQueriesTests {
    // MARK: Typed text

    @Test func oneTypedWordGivesFindersOwnString() {
        #expect(SpotlightQueries.typedText("chem") == #"(** = "chem*"cdw)"#)
        #expect(SpotlightQueries.typedText("  chem\n") == #"(** = "chem*"cdw)"#)
    }

    @Test func severalWordsGiveOneClauseEach() {
        #expect(SpotlightQueries.typedText("font book") == #"(** = "font*"cdw) && (** = "book*"cdw)"#)
        #expect(SpotlightQueries.typedText(" quick \t time   player ")
            == #"(** = "quick*"cdw) && (** = "time*"cdw) && (** = "player*"cdw)"#)
    }

    @Test func aQuotedPhraseStaysOneTermAndMatchesWholeWords() {
        #expect(SpotlightQueries.typedText(#""font book""#) == #"(** = "font book"cdw)"#)
        #expect(SpotlightQueries.typedText(#"apple "font book" x"#)
            == #"(** = "apple*"cdw) && (** = "font book"cdw) && (** = "x*"cdw)"#)
        // Curly quotation marks, as a text field with smart quotes types them.
        #expect(SpotlightQueries.typedText("\u{201C}font book\u{201D}") == #"(** = "font book"cdw)"#)
        // Spaces just inside the marks are not part of the phrase.
        #expect(SpotlightQueries.typedText(#"" font book ""#) == #"(** = "font book"cdw)"#)
    }

    @Test func aPhraseStillBeingTypedMatchesLikeAWord() {
        #expect(SpotlightQueries.typedText(#""font bo"#) == #"(** = "font bo*"cdw)"#)
        #expect(SpotlightQueries.typedText(#"font "bo"#) == #"(** = "font*"cdw) && (** = "bo*"cdw)"#)
    }

    @Test func termsSplitWordsAndPhrases() {
        typealias Term = SpotlightQueries.Term
        #expect(SpotlightQueries.terms(in: #"one "two three" four"#)
            == [Term(text: "one", isExact: false), Term(text: "two three", isExact: true), Term(text: "four", isExact: false)])
        #expect(SpotlightQueries.terms(in: #""two three"four"#)
            == [Term(text: "two three", isExact: true), Term(text: "four", isExact: false)])
        // A quotation mark inside a word is an ordinary character.
        #expect(SpotlightQueries.terms(in: #"6"x4"#) == [Term(text: #"6"x4"#, isExact: false)])
        #expect(SpotlightQueries.terms(in: #"open "rest of it"#) == [Term(text: "open", isExact: false), Term(text: "rest of it", isExact: false)])
        #expect(SpotlightQueries.terms(in: "") == [])
    }

    @Test func charactersWithAMeaningInQueriesAreEscaped() {
        #expect(SpotlightQueries.escaped(#"a\b"#) == #"a\\b"#)
        #expect(SpotlightQueries.escaped(#"a"b"#) == #"a\"b"#)
        #expect(SpotlightQueries.escaped("a*b") == #"a\*b"#)
        #expect(SpotlightQueries.escaped("a?b") == #"a\?b"#)
        #expect(SpotlightQueries.escaped("$time.now") == #"\$time.now"#)
        #expect(SpotlightQueries.escaped("it's (fine) & more, 100%") == "it's (fine) & more, 100%")
        #expect(SpotlightQueries.escaped(#"\"*?$"#) == #"\\\"\*\?\$"#)

        #expect(SpotlightQueries.typedText(#"a\b"#) == #"(** = "a\\b*"cdw)"#)
        #expect(SpotlightQueries.typedText(#"6"x4"#) == #"(** = "6\"x4*"cdw)"#)
        #expect(SpotlightQueries.typedText("a*b") == #"(** = "a\*b*"cdw)"#)
        #expect(SpotlightQueries.typedText("what?") == #"(** = "what\?*"cdw)"#)
        #expect(SpotlightQueries.typedText("$time.now us$") == #"(** = "\$time.now*"cdw) && (** = "us\$*"cdw)"#)
        #expect(SpotlightQueries.typedText(#""a*b c?""#) == #"(** = "a\*b c\?"cdw)"#)
    }

    @Test func textWithNothingToSearchForGivesNoQuery() {
        for text in ["", "   ", "\n\t", #""""#, #"""#, #"" ""#, "\u{201C}\u{201D}"] {
            #expect(SpotlightQueries.typedText(text) == nil, "typed \(text.debugDescription)")
            #expect(SpotlightQueries.nameOnly(text) == nil, "typed \(text.debugDescription)")
            #expect(SpotlightQueries.contents(text) == nil, "typed \(text.debugDescription)")
            #expect(SpotlightRequest(typedText: text, scopes: [SpotlightScope.computer]) == nil, "typed \(text.debugDescription)")
        }
    }

    // MARK: Name only, contents

    @Test func nameOnlyMatchesTheDisplayName() {
        #expect(SpotlightQueries.nameOnly("math") == #"(kMDItemDisplayName = "math*"cdw)"#)
        #expect(SpotlightQueries.nameOnly("math notes")
            == #"(kMDItemDisplayName = "math*"cdw) && (kMDItemDisplayName = "notes*"cdw)"#)
        #expect(SpotlightQueries.nameOnly(#""math notes" a*"#)
            == #"(kMDItemDisplayName = "math notes"cdw) && (kMDItemDisplayName = "a\**"cdw)"#)
    }

    @Test func contentsMatchesTheTextContent() {
        #expect(SpotlightQueries.contents("OUI") == #"(kMDItemTextContent = "OUI*"cdw)"#)
        #expect(SpotlightQueries.contents("oui non")
            == #"(kMDItemTextContent = "oui*"cdw) && (kMDItemTextContent = "non*"cdw)"#)
    }

    // MARK: Kinds

    @Test func kindsAreFindersGroupNumbers() {
        let expected: [(SpotlightQueries.KindGroup, String)] = [
            (.mailAndMessages, "(_kMDItemGroupId = 1)"),
            (.systemSettings, "(_kMDItemGroupId = 3)"),
            (.fonts, "(_kMDItemGroupId = 4)"),
            (.eventsAndReminders, "(_kMDItemGroupId = 6)"),
            (.movies, "(_kMDItemGroupId = 7)"),
            (.applications, "(_kMDItemGroupId = 8)"),
            (.folders, "(_kMDItemGroupId = 9)"),
            (.music, "(_kMDItemGroupId = 10)"),
            (.pdf, "(_kMDItemGroupId = 11)"),
            (.presentations, "(_kMDItemGroupId = 12)"),
            (.images, "(_kMDItemGroupId = 13)"),
            (.documents, "(_kMDItemGroupId = 14)"),
            (.developer, "(_kMDItemGroupId = 15)"),
            (.spreadsheets, "(_kMDItemGroupId = 16)"),
            (.other, "(_kMDItemGroupId = 18)"),
        ]
        #expect(expected.count == SpotlightQueries.KindGroup.allCases.count)
        for (group, string) in expected {
            #expect(SpotlightQueries.kind(group) == string)
        }
    }

    @Test func everyKindGroupIsCoveredAndOthersGoByNumber() {
        #expect(SpotlightQueries.KindGroup.allCases.count == 15)
        #expect(Set(SpotlightQueries.KindGroup.allCases.map(\.rawValue)) == [1, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 18])
        // Every group but "other" has a word for typed searches, and no two share one.
        let keywords = SpotlightQueries.KindGroup.allCases.compactMap(\.keyword)
        #expect(keywords.count == 14 && Set(keywords).count == 14)
        #expect(SpotlightQueries.KindGroup.other.keyword == nil)
        // The numbers Finder's binary also holds but that are not named here go by number.
        #expect(SpotlightQueries.kindGroup(id: 2) == "(_kMDItemGroupId = 2)")
        #expect(SpotlightQueries.kindGroup(id: 21) == "(_kMDItemGroupId = 21)")
    }

    // MARK: Dates

    @Test func dateRowsUseFindersTemplateAndAttributes() {
        #expect(SpotlightQueries.withinLast(30, of: .created)
            == "InRange(kMDItemContentCreationDate,$time.today(-30d),$time.today(+1d))")
        #expect(SpotlightQueries.withinLast(7, .days, of: .modified)
            == "InRange(kMDItemFSContentChangeDate,$time.today(-7d),$time.today(+1d))")
        #expect(SpotlightQueries.withinLast(1, .days, of: .lastOpened)
            == "InRange(kMDItemLastUsedDate,$time.today(-1d),$time.today(+1d))")
        #expect(SpotlightQueries.withinLast(3650, .days, ofAttribute: "kMDItemContentModificationDate")
            == "InRange(kMDItemContentModificationDate,$time.today(-3650d),$time.today(+1d))")
    }

    @Test func dateAttributesAreTheOnesFindersTableNames() {
        #expect(SpotlightQueries.DateAttribute.created.rawValue == "kMDItemContentCreationDate")
        #expect(SpotlightQueries.DateAttribute.modified.rawValue == "kMDItemFSContentChangeDate")
        #expect(SpotlightQueries.DateAttribute.lastOpened.rawValue == "kMDItemLastUsedDate")
        #expect(SpotlightQueries.DateAttribute.allCases.count == 3)
    }

    @Test func dateUnitsAndOtherRanges() {
        #expect(SpotlightQueries.withinLast(2, .weeks, of: .created)
            == "InRange(kMDItemContentCreationDate,$time.today(-2w),$time.today(+1d))")
        #expect(SpotlightQueries.withinLast(6, .months, of: .created)
            == "InRange(kMDItemContentCreationDate,$time.today(-6M),$time.today(+1d))")
        #expect(SpotlightQueries.withinLast(1, .years, of: .created)
            == "InRange(kMDItemContentCreationDate,$time.today(-1Y),$time.today(+1d))")
        // A negative count has no meaning; it is read as today only.
        #expect(SpotlightQueries.withinLast(-5, of: .created)
            == "InRange(kMDItemContentCreationDate,$time.today(-0d),$time.today(+1d))")
        #expect(SpotlightQueries.inRange("kMDItemLastUsedDate", from: "$time.this_week", to: "$time.this_week(+1)")
            == "InRange(kMDItemLastUsedDate,$time.this_week,$time.this_week(+1))")
    }

    // MARK: Tags, extension

    @Test func tagsUseFindersTwoForms() {
        #expect(SpotlightQueries.tag(named: "Purple", color: .purple)
            == #"(kMDItemUserTags = "Purple"cd) || ((_kMDItemFinderLabel = 3) && (kMDItemUserTags != "*"))"#)
        #expect(SpotlightQueries.tag(named: "NAME") == #"(kMDItemUserTags = "NAME"cd)"#)
        #expect(SpotlightQueries.tag(named: #"5* "best""#) == #"(kMDItemUserTags = "5\* \"best\""cd)"#)
        #expect(SpotlightQueries.tagScopes == ["kMDQueryScopeComputer", "kMDQueryScopeNetworkIndexed"])
    }

    @Test func tagColoursFollowFindersNumbering() {
        typealias Color = SpotlightQueries.TagColor
        #expect(Color.allCases.map(\.rawValue) == [1, 2, 3, 4, 5, 6, 7])
        #expect([Color.gray, .green, .purple, .blue, .yellow, .red, .orange] == Color.allCases)
        #expect(SpotlightQueries.tag(named: "Red", color: .red)
            == #"(kMDItemUserTags = "Red"cd) || ((_kMDItemFinderLabel = 6) && (kMDItemUserTags != "*"))"#)
    }

    @Test func fileExtensionMatchesTheEndOfTheFileName() {
        #expect(SpotlightQueries.fileExtension("ttf") == #"(_kMDItemFileName = "*.ttf"c)"#)
        #expect(SpotlightQueries.fileExtension(".ttf") == #"(_kMDItemFileName = "*.ttf"c)"#)
        #expect(SpotlightQueries.fileExtension("tar.gz") == #"(_kMDItemFileName = "*.tar.gz"c)"#)
        #expect(SpotlightQueries.fileExtension("a*") == #"(_kMDItemFileName = "*.a\*"c)"#)
    }

    // MARK: Combining

    @Test func combiningRows() {
        let image = SpotlightQueries.kind(.images)
        let recent = SpotlightQueries.withinLast(7, of: .created)
        #expect(SpotlightQueries.all([image, recent])
            == "((_kMDItemGroupId = 13)) && (InRange(kMDItemContentCreationDate,$time.today(-7d),$time.today(+1d)))")
        #expect(SpotlightQueries.any([image, recent])
            == "((_kMDItemGroupId = 13)) || (InRange(kMDItemContentCreationDate,$time.today(-7d),$time.today(+1d)))")
        #expect(SpotlightQueries.not(image) == "!((_kMDItemGroupId = 13))")
        #expect(SpotlightQueries.none([image, recent])
            == "(!((_kMDItemGroupId = 13))) && (!(InRange(kMDItemContentCreationDate,$time.today(-7d),$time.today(+1d))))")
        #expect(SpotlightQueries.all([image]) == "((_kMDItemGroupId = 13))")
        #expect(SpotlightQueries.all([]) == nil)
        #expect(SpotlightQueries.any([]) == nil)
        #expect(SpotlightQueries.none([]) == nil)
    }

    // MARK: Finder's two options

    @Test func theFilterIsExactlyTheAgreedString() {
        #expect(SpotlightQueries.finderFilter(#"(** = "chem*"cdw)"#)
            == #"((** = "chem*"cdw)) && (kMDItemSupportFileType != MDSystemFile) && (kMDItemContentType != com.apple.mail.emlx && kMDItemContentType != com.apple.addressbook.person && kMDItemContentType != com.apple.ichat.ichat)"#)
        // The second part, word for word as it stands in Finder's binary.
        #expect(SpotlightQueries.finderFilesOnlyClause
            == "kMDItemContentType != com.apple.mail.emlx && kMDItemContentType != com.apple.addressbook.person && kMDItemContentType != com.apple.ichat.ichat")
        #expect(SpotlightQueries.userFilesOnlyClause == "kMDItemSupportFileType != MDSystemFile")
    }

    // MARK: Requests

    @Test func aTypedSearchAppliesTheFilterAndKeepsTheUsersQueryApart() throws {
        let request = try #require(SpotlightRequest(typedText: "font book", scopes: [SpotlightScope.computer]))
        #expect(request.rawQuery == #"(** = "font*"cdw) && (** = "book*"cdw)"#)
        #expect(request.scopes == ["kMDQueryScopeComputer"])
        #expect(request.appliesFinderFilter)
        #expect(request.sort == nil)
        #expect(request.maxCount == nil)
        #expect(request.attributes.isEmpty)
        #expect(request.queryString == SpotlightQueries.finderFilter(request.rawQuery))

        let byName = try #require(SpotlightRequest(typedText: "font", nameOnly: true, scopes: ["/Applications"]))
        #expect(byName.rawQuery == #"(kMDItemDisplayName = "font*"cdw)"#)
        #expect(byName.scopes == ["/Applications"])
        #expect(byName.appliesFinderFilter)
    }

    @Test func aRequestWithoutTheFilterRunsItsQueryAsWritten() {
        let request = SpotlightRequest(rawQuery: "(_kMDItemGroupId = 8)", scopes: [], appliesFinderFilter: false)
        #expect(request.queryString == "(_kMDItemGroupId = 8)")
        var filtered = request
        filtered.appliesFinderFilter = true
        #expect(filtered.queryString.hasPrefix("((_kMDItemGroupId = 8)) && (kMDItemSupportFileType != MDSystemFile) && ("))
        #expect(filtered != request)
        #expect(Set([request, filtered, request]).count == 2)
    }
}
