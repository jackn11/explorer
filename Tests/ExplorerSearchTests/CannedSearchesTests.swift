import Foundation
import Testing
@testable import ExplorerSearch

/// Finder's built-in searches: read from Finder's own files, with Explorer's copy behind them.
@Suite struct CannedSearchesTests {
    /// The strings Finder's own canned searches hold.
    static let recorded: [CannedSearch: String] = [
        .recents: #"(kMDItemLastUsedDate = "*") && ((kMDItemContentTypeTree = public.content) || (kMDItemContentTypeTree = "com.microsoft.*"cdw) || (kMDItemContentTypeTree = public.archive))"#,
        .shared: "kMDItemIsShared=1",
        .sharedWithMe: "kMDItemShareOwner=*",
        .sharedByMe: "_kMDItemIsCloudShared=* && kMDItemShareOwner!=*",
    ]

    @Test func recentsReadFromFindersFileIsTheRecordedSearch() {
        let searches = CannedSearches()
        let loaded = searches.load(.recents)
        #expect(loaded.origin == .finderFile(URL(fileURLWithPath:
            "/System/Library/CoreServices/Finder.app/Contents/Resources/MyLibraries/myDocuments.cannedSearch/Resources/search.savedSearch")))
        let request = loaded.request
        #expect(request.rawQuery == Self.recorded[.recents])
        #expect(request.scopes == ["kMDQueryScopeMyFiles"])
        // Both of Finder's options are on in its file, so the stand-in filter applies.
        #expect(request.appliesFinderFilter)
        #expect(request.queryString == SpotlightQueries.finderFilter(request.rawQuery))
        // Recents is shown by Date Last Opened, newest first, and so needs that date with each result.
        #expect(request.sort == SpotlightRequest.Sort(attribute: "kMDItemLastUsedDate", ascending: false))
        #expect(request.attributes == ["kMDItemLastUsedDate"])
        #expect(request.maxCount == nil)
    }

    @Test func theSharedSearchesAreReadFromFindersFiles() {
        for search in [CannedSearch.shared, .sharedWithMe, .sharedByMe] {
            let loaded = CannedSearches().load(search)
            #expect(loaded.origin == .finderFile(CannedSearches().fileURL(for: search)), "\(search)")
            #expect(loaded.request.rawQuery == Self.recorded[search], "\(search)")
            #expect(loaded.request.scopes == ["kMDQueryScopeMyFiles"], "\(search)")
            #expect(loaded.request.appliesFinderFilter, "\(search)")
            #expect(loaded.request.sort == nil, "\(search)")
            #expect(loaded.request.attributes.isEmpty, "\(search)")
        }
    }

    @Test func theFallbackIsUsedWhenFindersFileDoesNotExist() {
        let nowhere = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)-no-such-folder", isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: nowhere.path))
        for search in CannedSearch.allCases {
            let loaded = CannedSearches(directory: nowhere).load(search)
            #expect(loaded.origin == .builtIn, "\(search)")
            #expect(loaded.request == CannedSearches.builtIn(search), "\(search)")
            #expect(loaded.request.rawQuery == Self.recorded[search], "\(search)")
            #expect(loaded.request.scopes == ["kMDQueryScopeMyFiles"], "\(search)")
            #expect(loaded.request.appliesFinderFilter, "\(search)")
        }
    }

    @Test func theBuiltInCopyIsWhatFindersFileHoldsToday() {
        // If a macOS update changes one of Finder's searches, this is where it shows.
        for search in CannedSearch.allCases {
            let loaded = CannedSearches().load(search)
            #expect(loaded.origin != .builtIn, "\(search)")
            #expect(loaded.request == CannedSearches.builtIn(search), "\(search)")
        }
    }

    @Test func recentsFallbackSortsAndCarriesTheDateToo() {
        let request = CannedSearches.builtIn(.recents)
        #expect(request.sort == SpotlightRequest.Sort(attribute: "kMDItemLastUsedDate", ascending: false))
        #expect(request.attributes == ["kMDItemLastUsedDate"])
        #expect(CannedSearches.builtIn(.shared).sort == nil)
    }

    @Test func theFileIsReallyRead() throws {
        // A stand-in for Finder's folder holding a different Recents: what comes back is the file's
        // query, scopes and options, not Explorer's copy.
        let folder = try TemporaryFolder()
        let searches = CannedSearches(directory: folder.url)
        try folder.write(Self.savedSearch(query: "(_kMDItemGroupId = 13)", scope: "kMDQueryScopeHome", options: false),
                         to: searches.fileURL(for: .recents))
        let loaded = searches.load(.recents)
        #expect(loaded.origin == .finderFile(searches.fileURL(for: .recents)))
        #expect(loaded.request.rawQuery == "(_kMDItemGroupId = 13)")
        #expect(loaded.request.scopes == ["kMDQueryScopeHome"])
        #expect(!loaded.request.appliesFinderFilter)
        #expect(loaded.request.sort == SpotlightRequest.Sort(attribute: "kMDItemLastUsedDate", ascending: false))
        #expect(loaded.request.attributes == ["kMDItemLastUsedDate"])
        // The others are not in this folder: Explorer's copy.
        #expect(searches.load(.shared).origin == .builtIn)
    }

    @Test func aDamagedOrEmptyFileFallsBack() throws {
        let folder = try TemporaryFolder()
        let searches = CannedSearches(directory: folder.url)
        try folder.write(Data("<plist><dict><key>broken".utf8), to: searches.fileURL(for: .recents))
        #expect(searches.load(.recents) == CannedSearches.Loaded(request: CannedSearches.builtIn(.recents), origin: .builtIn))
        // A file holding Finder's placeholder instead of a search is no search either.
        try folder.write(Self.savedSearch(query: "false", scope: "kMDQueryScopeMyFiles", options: true),
                         to: searches.fileURL(for: .shared))
        #expect(searches.load(.shared) == CannedSearches.Loaded(request: CannedSearches.builtIn(.shared), origin: .builtIn))
    }

    @Test func theAsyncReadGivesTheSameRequest() async {
        let searches = CannedSearches()
        for search in CannedSearch.allCases {
            #expect(await searches.request(for: search) == searches.load(search).request)
        }
    }

    @Test func namesAndPlacesAreFinders() {
        #expect(CannedSearch.recents.rawValue == "myDocuments")
        #expect(CannedSearch.shared.rawValue == "SharedDocuments")
        #expect(CannedSearch.sharedWithMe.rawValue == "SharedWithMe")
        #expect(CannedSearch.sharedByMe.rawValue == "SharedByMe")
        #expect(CannedSearches.finderDirectory.path == "/System/Library/CoreServices/Finder.app/Contents/Resources/MyLibraries")
        #expect(CannedSearches().directory == CannedSearches.finderDirectory)
    }

    private static func savedSearch(query: String, scope: String, options: Bool) throws -> Data {
        try SavedSearch(propertyList: [
            "CompatibleVersion": .integer(1),
            "RawQuery": .string(query),
            "RawQueryDict": .dictionary([
                "RawQuery": .string(query), "SearchScopes": .array([.string(scope)]),
                "FinderFilesOnly": .bool(options), "UserFilesOnly": .bool(options),
            ]),
        ]).data()
    }
}

/// A throwaway folder under the temporary directory, named so `scripts/mac-clean.sh` knows it, removed
/// when the test lets go of it.
final class TemporaryFolder: Sendable {
    let url: URL

    init() throws {
        url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    /// Writes a file inside the folder, creating the folders on the way.
    func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }
}
