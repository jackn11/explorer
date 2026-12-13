import Foundation
import Testing
@testable import ExplorerCore

@Suite struct LocationTests {
    @Test func folderPlacesAreEqualWhenTheirPathsAreHoweverTheURLIsWritten() {
        let plain = Location.folder(URL(fileURLWithPath: "/fixtures/a/b"))
        let slashed = Location.folder(URL(fileURLWithPath: "/fixtures/a/b", isDirectory: true))
        let dotted = Location.folder(URL(fileURLWithPath: "/fixtures/a/./x/../b/"))
        #expect(plain == slashed)
        #expect(plain == dotted)
        #expect(plain.hashValue == slashed.hashValue && plain.hashValue == dotted.hashValue)
        #expect(Set([plain, slashed, dotted]).count == 1)
        #expect(plain != Location.folder(URL(fileURLWithPath: "/fixtures/a/B")))
        #expect(plain != Location.folder(URL(fileURLWithPath: "/fixtures/a")))
    }

    @Test func otherPlacesCompareByKindAndValue() {
        #expect(Location.recents == .recents)
        #expect(Location.recents != .shared)
        #expect(Location.tag("Red") == .tag("Red"))
        #expect(Location.tag("Red") != .tag("Blue"))
        let folder = URL(fileURLWithPath: "/fixtures/a", isDirectory: true)
        #expect(Location.search("x", .folder(folder)) == .search("x", .folder(URL(fileURLWithPath: "/fixtures/a"))))
        #expect(Location.search("x", .thisMac) != .search("x", .folder(folder)))
        #expect(Location.search("x", .thisMac) != .search("y", .thisMac))
        // Criteria rows count; a smart folder is its file.
        let rows = SearchFilter(query: "(_kMDItemGroupId = 11)", rows: Data("r".utf8))
        #expect(Location.search("x", .thisMac, rows) != .search("x", .thisMac))
        #expect(Location.search("x", .thisMac, rows) == .search("x", .thisMac, SearchFilter(query: "(_kMDItemGroupId = 11)", rows: Data("r".utf8))))
        #expect(Location.savedSearch(URL(fileURLWithPath: "/a/./b.savedSearch")) == .savedSearch(URL(fileURLWithPath: "/a/b.savedSearch")))
        #expect(Set([Location.savedSearch(URL(fileURLWithPath: "/a/b.savedSearch")), .savedSearch(URL(fileURLWithPath: "/a/x/../b.savedSearch"))]).count == 1)
        #expect(Location.computer != .recents)
    }

    /// The same words in the same scope are two places when one is found by Spotlight and the other by
    /// meaning; a search made without saying is Spotlight's.
    @Test func aSearchsKindCountsAndIsSpotlightsUnlessSaid() {
        let folder = URL(fileURLWithPath: "/fixtures/a", isDirectory: true)
        let spotlight = Location.search("x", .folder(folder))
        let meaning = Location.search("x", .folder(folder), nil, .semantic)
        #expect(spotlight == .search("x", .folder(folder), nil, .spotlight))
        #expect(spotlight.hashValue == Location.search("x", .folder(folder), nil, .spotlight).hashValue)
        #expect(spotlight != meaning)
        #expect(Set([spotlight, meaning, .search("x", .folder(URL(fileURLWithPath: "/fixtures/a/")), nil, .semantic)]).count == 2)
        #expect(spotlight.searchKind == .spotlight)
        #expect(meaning.searchKind == .semantic)
        #expect(meaning.isSearch && spotlight.isSearch)
        #expect(Location.recents.searchKind == nil)
        #expect(Location.folder(folder).searchKind == nil)
        #expect(Location.semanticSearch.searchKind == nil)
    }
}
