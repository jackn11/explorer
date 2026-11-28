import Foundation
import Testing
@testable import ExplorerSearch

/// `.savedSearch` files in both layouts, as fixtures written for these tests, plus Finder's own files.
@Suite struct SavedSearchTests {
    /// The layout Finder writes today: the query, scopes and options in `RawQueryDict`. The scopes are
    /// nested the way Finder can write them, and the file has keys Explorer does not read.
    static let modern = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        	<key>CompatibleVersion</key>
        	<integer>1</integer>
        	<key>RawQuery</key>
        	<string>((** = "report*"cdw)) &amp;&amp; ((_kMDItemGroupId = 11))</string>
        	<key>RawQueryDict</key>
        	<dict>
        		<key>FinderFilesOnly</key>
        		<true/>
        		<key>RawQuery</key>
        		<string>((** = "report*"cdw)) &amp;&amp; ((_kMDItemGroupId = 11))</string>
        		<key>SearchScopes</key>
        		<array>
        			<array>
        				<string>/Users/Shared/Example Folder</string>
        			</array>
        			<string>kMDQueryScopeComputer</string>
        		</array>
        		<key>UserFilesOnly</key>
        		<true/>
        	</dict>
        	<key>SearchCriteria</key>
        	<dict>
        		<key>AnyAttributeContains</key>
        		<string>report</string>
        		<key>CurrentFolderPath</key>
        		<array>
        			<string>/Users/Shared/Example Folder</string>
        		</array>
        		<key>FXCriteriaSlices</key>
        		<array>
        			<dict>
        				<key>criteria</key>
        				<array>
        					<string>kMDItemKind</string>
        					<integer>300</integer>
        					<integer>405</integer>
        				</array>
        				<key>displayValues</key>
        				<array>
        					<string>Kind</string>
        					<string>is</string>
        					<string>PDF</string>
        				</array>
        				<key>rowType</key>
        				<integer>0</integer>
        				<key>subrows</key>
        				<array/>
        			</dict>
        		</array>
        		<key>FXScope</key>
        		<integer>1396925814</integer>
        		<key>FXScopeArrayOfPaths</key>
        		<array>
        			<string>kMDQueryScopeNetwork</string>
        		</array>
        	</dict>
        	<key>SuggestedAttributes</key>
        	<array/>
        	<key>ViewSettings</key>
        	<dict>
        		<key>SidebarWidth</key>
        		<real>192.5</real>
        		<key>ShowToolbar</key>
        		<true/>
        		<key>Saved</key>
        		<date>2026-11-01T10:00:00Z</date>
        		<key>Blob</key>
        		<data>AQIDBA==</data>
        		<key>Huge</key>
        		<integer>18446744073709551615</integer>
        	</dict>
        </dict>
        </plist>
        """

    /// The layout of older files: no `RawQueryDict`; the query at the top level and the scopes under
    /// `SearchCriteria`. `CurrentFolderPath` is a single string here, as in Finder's templates.
    static let oldStyle = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        	<key>CompatibleVersion</key>
        	<integer>1</integer>
        	<key>RawQuery</key>
        	<string>(kMDItemDisplayName = "math*"cdw)</string>
        	<key>SearchCriteria</key>
        	<dict>
        		<key>CurrentFolderPath</key>
        		<string>/Users/Shared/Recipes</string>
        		<key>FXScope</key>
        		<integer>1396925286</integer>
        		<key>FXScopeArrayOfPaths</key>
        		<array>
        			<string>/Users/Shared/Recipes</string>
        		</array>
        		<key>SearchNameOnly</key>
        		<true/>
        	</dict>
        	<key>Version</key>
        	<string>10.4</string>
        </dict>
        </plist>
        """

    /// A search saved with Finder's "System files are included" row: both options off.
    static let systemFilesIncluded = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        	<key>RawQuery</key>
        	<string>(_kMDItemFileName = "*.plist"c)</string>
        	<key>RawQueryDict</key>
        	<dict>
        		<key>FinderFilesOnly</key>
        		<false/>
        		<key>RawQuery</key>
        		<string>(_kMDItemFileName = "*.plist"c)</string>
        		<key>SearchScopes</key>
        		<array>
        			<string>kMDQueryScopeComputer</string>
        		</array>
        		<key>UserFilesOnly</key>
        		<false/>
        	</dict>
        </dict>
        </plist>
        """

    private func data(_ text: String) -> Data { Data(text.utf8) }

    // MARK: Reading

    @Test func theModernLayoutIsReadFromRawQueryDict() throws {
        let saved = try SavedSearch(data: data(Self.modern))
        #expect(saved.rawQuery == #"((** = "report*"cdw)) && ((_kMDItemGroupId = 11))"#)
        // Nested scope arrays are flattened, in order; RawQueryDict wins over SearchCriteria.
        #expect(saved.scopes == ["/Users/Shared/Example Folder", "kMDQueryScopeComputer"])
        #expect(saved.finderFilesOnly)
        #expect(saved.userFilesOnly)
        #expect(saved.currentFolderPaths == ["/Users/Shared/Example Folder"])
        #expect(!saved.isPlaceholder)

        let request = try #require(saved.request)
        #expect(request.rawQuery == saved.rawQuery)
        #expect(request.scopes == saved.scopes)
        #expect(request.appliesFinderFilter)
        #expect(request.queryString == SpotlightQueries.finderFilter(saved.rawQuery))
        #expect(request.sort == nil)
        #expect(request.maxCount == nil)
    }

    @Test func theOldLayoutFallsBackToTheTopLevelQueryAndTheCriteriaScopes() throws {
        let saved = try SavedSearch(data: data(Self.oldStyle))
        #expect(saved.rawQuery == #"(kMDItemDisplayName = "math*"cdw)"#)
        #expect(saved.scopes == ["/Users/Shared/Recipes"])
        // A single string is read like a one-element array.
        #expect(saved.currentFolderPaths == ["/Users/Shared/Recipes"])
        // Not stated in the file: on, as every search in Finder starts.
        #expect(saved.finderFilesOnly)
        #expect(saved.userFilesOnly)
        let request = try #require(saved.request)
        #expect(request.rawQuery == #"(kMDItemDisplayName = "math*"cdw)"#)
        #expect(request.scopes == ["/Users/Shared/Recipes"])
        #expect(request.appliesFinderFilter)
    }

    @Test func aSearchThatIncludesSystemFilesRunsWithoutTheFilter() throws {
        let saved = try SavedSearch(data: data(Self.systemFilesIncluded))
        #expect(!saved.finderFilesOnly)
        #expect(!saved.userFilesOnly)
        let request = try #require(saved.request)
        #expect(!request.appliesFinderFilter)
        #expect(request.queryString == #"(_kMDItemFileName = "*.plist"c)"#)
        #expect(request.scopes == ["kMDQueryScopeComputer"])
    }

    @Test func theFilterNeedsBothOptions() {
        func saved(finder: PropertyListValue, user: PropertyListValue) -> SavedSearch {
            SavedSearch(propertyList: ["RawQueryDict": .dictionary([
                "RawQuery": .string("(_kMDItemGroupId = 8)"), "SearchScopes": .array([.string("kMDQueryScopeHome")]),
                "FinderFilesOnly": finder, "UserFilesOnly": user,
            ])])
        }
        #expect(saved(finder: .bool(true), user: .bool(true)).request?.appliesFinderFilter == true)
        #expect(saved(finder: .bool(true), user: .bool(false)).request?.appliesFinderFilter == false)
        // "Finder files only" off alone: system files are still left out, mail messages and the like are not.
        let nonFiles = saved(finder: .bool(false), user: .bool(true)).request
        #expect(nonFiles?.appliesFinderFilter == true)
        #expect(nonFiles?.includesSpotlightItems == true)
        #expect(nonFiles?.queryString.contains("MDSystemFile") == true)
        #expect(nonFiles?.queryString.contains("com.apple.mail.emlx") == false)
        // A number where a Boolean belongs is read as one.
        #expect(saved(finder: .integer(1), user: .integer(1)).request?.appliesFinderFilter == true)
        #expect(saved(finder: .integer(1), user: .integer(0)).request?.appliesFinderFilter == false)
        #expect(saved(finder: .integer(0), user: .integer(0)).userFilesOnly == false)
    }

    @Test func aBinaryFileReadsTheSame() throws {
        let xml = try SavedSearch(data: data(Self.modern))
        let binary = try SavedSearch(data: xml.data(format: .binary))
        #expect(binary == xml)
        #expect(binary.request == xml.request)
    }

    @Test func emptyPartsOfRawQueryDictFallBackToo() {
        let saved = SavedSearch(propertyList: [
            "RawQuery": .string("(_kMDItemGroupId = 9)"),
            "RawQueryDict": .dictionary(["RawQuery": .string(""), "SearchScopes": .array([])]),
            "SearchCriteria": .dictionary(["FXScopeArrayOfPaths": .array([.string("kMDQueryScopeComputer")])]),
        ])
        #expect(saved.rawQuery == "(_kMDItemGroupId = 9)")
        #expect(saved.scopes == ["kMDQueryScopeComputer"])
        #expect(saved.currentFolderPaths == [])
    }

    @Test func aFileWithNoScopesSearchesEverywhere() {
        let saved = SavedSearch(propertyList: ["RawQuery": .string("(_kMDItemGroupId = 9)")])
        #expect(saved.scopes == [])
        #expect(saved.request?.scopes == [])
    }

    // MARK: Finder's own files

    static let finderResources = "/System/Library/CoreServices/Finder.app/Contents/Resources"

    @Test func findersTemplatesForANewSmartFolderHoldNoSearch() throws {
        for name in ["default_smart.plist", "alternate_smart.plist"] {
            let saved = try SavedSearch(contentsOf: URL(fileURLWithPath: Self.finderResources + "/" + name))
            // Finder's placeholder query is the string "false"; it is never run.
            #expect(saved.rawQuery == "false", "\(name)")
            #expect(saved.isPlaceholder, "\(name)")
            #expect(saved.request == nil, "\(name)")
            #expect(saved.scopes == ["kMDQueryScopeComputer"], "\(name)")
            #expect(saved.currentFolderPaths == ["/"], "\(name)")
            #expect(saved.finderFilesOnly && saved.userFilesOnly, "\(name)")
        }
    }

    @Test func placeholdersAreNeverRun() {
        for query in ["", "   ", "false", " false\n"] {
            let saved = SavedSearch(propertyList: ["RawQuery": .string(query)])
            #expect(saved.isPlaceholder)
            #expect(saved.request == nil)
        }
        #expect(SavedSearch(propertyList: [:]).request == nil)
        #expect(SavedSearch(propertyList: ["RawQuery": .string("falsetto = 1")]).request != nil)
    }

    @Test func findersCannedSearchFilesAreRead() throws {
        for search in CannedSearch.allCases {
            let saved = try SavedSearch(contentsOf: CannedSearches().fileURL(for: search))
            #expect(saved.scopes == ["kMDQueryScopeMyFiles"], "\(search)")
            #expect(saved.finderFilesOnly && saved.userFilesOnly, "\(search)")
            #expect(saved.currentFolderPaths == ["/Users"], "\(search)")
            #expect(saved.propertyList["CompatibleVersion"] == .integer(1), "\(search)")
            // The top-level query and the one in RawQueryDict are the same string in Finder's files.
            #expect(saved.propertyList["RawQuery"]?.stringValue == saved.rawQuery, "\(search)")
            #expect(saved.request?.appliesFinderFilter == true, "\(search)")
        }
    }

    // MARK: Keeping the original

    @Test func theWholeDictionaryIsKeptAndWritesBackUnchanged() throws {
        let original = data(Self.modern)
        let saved = try SavedSearch(data: original)
        // Keys Explorer does not understand are still there, with their types.
        let view = try #require(saved.propertyList["ViewSettings"]?.dictionaryValue)
        #expect(view["SidebarWidth"] == .real(192.5))
        #expect(view["ShowToolbar"] == .bool(true))
        #expect(view["Saved"] == .date(Date(timeIntervalSince1970: 1_793_527_200)))
        #expect(view["Blob"] == .data(Data([1, 2, 3, 4])))
        #expect(view["Huge"] == .unsignedInteger(UInt64.max))
        #expect(saved.propertyList["SuggestedAttributes"] == .array([]))
        let slice = try #require(saved.propertyList["SearchCriteria"]?["FXCriteriaSlices"]?.arrayValue?.first)
        #expect(slice["criteria"] == .array([.string("kMDItemKind"), .integer(300), .integer(405)]))
        #expect(saved.propertyList["SearchCriteria"]?["FXScope"] == .integer(1_396_925_814))

        // Written back, the property list is the one that was read: nothing lost, nothing retyped.
        for format in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
            let written = try saved.data(format: format)
            let before = try PropertyListSerialization.propertyList(from: original, options: [], format: nil) as? NSDictionary
            let after = try PropertyListSerialization.propertyList(from: written, options: [], format: nil) as? NSDictionary
            #expect(before != nil && before == after)
            #expect(try SavedSearch(data: written) == saved)
        }
    }

    @Test func findersOwnFilesWriteBackUnchanged() throws {
        var urls = CannedSearch.allCases.map { CannedSearches().fileURL(for: $0) }
        urls += ["default_smart.plist", "alternate_smart.plist"].map { URL(fileURLWithPath: Self.finderResources + "/" + $0) }
        for url in urls {
            let original = try Data(contentsOf: url)
            let written = try SavedSearch(data: original).data()
            let before = try PropertyListSerialization.propertyList(from: original, options: [], format: nil) as? NSDictionary
            let after = try PropertyListSerialization.propertyList(from: written, options: [], format: nil) as? NSDictionary
            #expect(before != nil && before == after, "\(url.lastPathComponent) in \(url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent)")
        }
    }

    // MARK: Errors

    @Test func whatIsNotASavedSearchIsATypedError() throws {
        do throws(SavedSearchError) {
            _ = try SavedSearch(data: Data("<plist><dict><key>broken".utf8))
            Issue.record("broken data was read as a saved search")
        } catch {
            guard case .notAPropertyList = error else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
        #expect(throws: SavedSearchError.self) { try SavedSearch(data: Data()) }

        let list = try PropertyListSerialization.data(fromPropertyList: ["a", "b"], format: .xml, options: 0)
        #expect(throws: SavedSearchError.notADictionary) { try SavedSearch(data: list) }

        let missing = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)-missing.savedSearch")
        do throws(SavedSearchError) {
            _ = try SavedSearch(contentsOf: missing)
            Issue.record("a missing file was read")
        } catch {
            guard case .unreadable = error else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
    }
}

/// The property-list values that saved searches and Spotlight attributes are carried in.
@Suite struct PropertyListValueTests {
    @Test func foundationObjectsConvertByTheirRealType() {
        #expect(PropertyListValue("text" as NSString) == .string("text"))
        #expect(PropertyListValue(NSNumber(value: 42)) == .integer(42))
        #expect(PropertyListValue(NSNumber(value: -7)) == .integer(-7))
        #expect(PropertyListValue(NSNumber(value: UInt64.max)) == .unsignedInteger(UInt64.max))
        #expect(PropertyListValue(NSNumber(value: 1.5)) == .real(1.5))
        // A Boolean stays a Boolean, and the numbers 0 and 1 stay numbers.
        #expect(PropertyListValue(NSNumber(value: true)) == .bool(true))
        #expect(PropertyListValue(NSNumber(value: false)) == .bool(false))
        #expect(PropertyListValue(NSNumber(value: 1)) == .integer(1))
        #expect(PropertyListValue(NSNumber(value: 0)) == .integer(0))
        let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
        #expect(PropertyListValue(date as NSDate) == .date(date))
        #expect(PropertyListValue(Data([9, 8]) as NSData) == .data(Data([9, 8])))
        #expect(PropertyListValue(["a", 2, true] as NSArray) == .array([.string("a"), .integer(2), .bool(true)]))
        #expect(PropertyListValue(["k": ["n": 1]] as NSDictionary) == .dictionary(["k": .dictionary(["n": .integer(1)])]))
    }

    @Test func swiftValuesConvertToo() {
        #expect(PropertyListValue("text") == .string("text"))
        #expect(PropertyListValue(42) == .integer(42))
        #expect(PropertyListValue(2.25) == .real(2.25))
        #expect(PropertyListValue(true) == .bool(true))
        #expect(PropertyListValue(["a", "b"]) == .array([.string("a"), .string("b")]))
    }

    @Test func whatIsNotAPropertyListValueIsRefused() {
        #expect(PropertyListValue(NSNull()) == nil)
        #expect(PropertyListValue(URL(fileURLWithPath: "/System") as NSURL) == nil)
        #expect(PropertyListValue(["ok", NSNull()] as NSArray) == nil)
        #expect(PropertyListValue(["k": NSNull()] as NSDictionary) == nil)
        #expect(PropertyListValue([1: "numbered key"] as NSDictionary) == nil)
    }

    @Test func valuesGoBackToFoundationObjectsOfTheSameKind() throws {
        let value = PropertyListValue.dictionary([
            "s": .string("x"), "i": .integer(-3), "u": .unsignedInteger(UInt64.max), "r": .real(0.5), "b": .bool(false),
            "d": .date(Date(timeIntervalSinceReferenceDate: 1)), "bytes": .data(Data([1])), "a": .array([.integer(1), .string("two")]),
        ])
        #expect(PropertyListValue(value.foundationObject) == value)
        // And through a real property-list file, in both formats.
        for format in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
            let data = try PropertyListSerialization.data(fromPropertyList: value.foundationObject, format: format, options: 0)
            let back = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            #expect(PropertyListValue(back) == value)
        }
    }

    @Test func accessorsAnswerOnlyForTheirOwnKind() {
        #expect(PropertyListValue.string("x").stringValue == "x")
        #expect(PropertyListValue.integer(5).stringValue == nil)
        #expect(PropertyListValue.integer(5).intValue == 5)
        #expect(PropertyListValue.unsignedInteger(7).intValue == 7)
        #expect(PropertyListValue.unsignedInteger(UInt64.max).intValue == nil)
        #expect(PropertyListValue.real(5).intValue == nil)
        #expect(PropertyListValue.integer(5).doubleValue == 5)
        #expect(PropertyListValue.real(0.25).doubleValue == 0.25)
        #expect(PropertyListValue.bool(true).boolValue == true)
        #expect(PropertyListValue.integer(1).boolValue == nil)
        #expect(PropertyListValue.bool(true).intValue == nil)
        let date = Date(timeIntervalSinceReferenceDate: 5)
        #expect(PropertyListValue.date(date).dateValue == date)
        #expect(PropertyListValue.string("x").dateValue == nil)
        #expect(PropertyListValue.array([.integer(1)]).arrayValue == [.integer(1)])
        #expect(PropertyListValue.string("x").arrayValue == nil)
        #expect(PropertyListValue.dictionary(["k": .integer(1)])["k"] == .integer(1))
        #expect(PropertyListValue.dictionary(["k": .integer(1)])["other"] == nil)
        #expect(PropertyListValue.array([])["k"] == nil)
    }

    @Test func flatteningCollectsStringsFromNestedArrays() {
        let nested = PropertyListValue.array([.array([.string("a"), .array([.string("b")])]), .string("c"), .integer(4), .array([])])
        #expect(nested.flattenedStrings == ["a", "b", "c"])
        #expect(PropertyListValue.string("alone").flattenedStrings == ["alone"])
        #expect(PropertyListValue.integer(1).flattenedStrings == [])
    }

    /// A search Explorer saves reads back as the same search, in the shape of Finder's canned searches.
    @Test func aSavedSearchReadsBackAsTheSameSearch() throws {
        let query = "(** = \"report*\"cdw) && ((_kMDItemGroupId = 11))"
        let made = SavedSearch.make(query: query, scopes: ["kMDQueryScopeComputer"], typedText: "report", startedIn: "/Users/Shared")
        let read = try SavedSearch(data: made.data())
        #expect(read.rawQuery == query)
        #expect(read.scopes == ["kMDQueryScopeComputer"])
        #expect(read.finderFilesOnly && read.userFilesOnly)
        #expect(read.currentFolderPaths == ["/Users/Shared"])
        #expect(read.request == SpotlightRequest(rawQuery: query, scopes: ["kMDQueryScopeComputer"], appliesFinderFilter: true))
        #expect(read.propertyList["CompatibleVersion"]?.intValue == 1)
    }
}
