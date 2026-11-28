import Foundation

/// Why a `.savedSearch` file could not be read or written.
public enum SavedSearchError: Error, Sendable, Equatable {
    /// The file could not be read from disk; the system's description.
    case unreadable(String)
    /// The contents are not a property list; the system's description.
    case notAPropertyList(String)
    /// The property list is not a dictionary at its top level.
    case notADictionary
    /// The dictionary could not be turned back into property-list data; the system's description.
    case unwritable(String)
}

/// A smart folder: the contents of a `.savedSearch` file, as Finder writes it.
///
/// Reading follows what Finder's own files show (its canned searches and its two smart-folder templates):
///
///  - The query, the scopes and the two options are taken from `RawQueryDict` when the file has one
///    (`RawQuery`, `SearchScopes`, `FinderFilesOnly`, `UserFilesOnly`).
///  - Older files have none: then the query is the top-level `RawQuery` and the scopes are
///    `SearchCriteria.FXScopeArrayOfPaths`.
///  - Scopes are flattened: a file may store them as arrays inside an array.
///  - The two options count as on when the file does not state them, which is how Finder starts every
///    search ("System files aren't included"). **Our reading**: no file without them has been seen yet
///    that Finder is known to have written with the options off.
///
/// The whole dictionary is kept as read, so a file can be written back with everything Explorer does not
/// understand (view settings, criteria rows, suggested attributes) unchanged.
public struct SavedSearch: Sendable, Hashable {
    /// The file's dictionary, exactly as read.
    public let propertyList: [String: PropertyListValue]

    /// The query string the file holds, as written. Finder's templates for a new smart folder hold the
    /// placeholder `false` here; see `request`.
    public let rawQuery: String

    /// Where the search looks: `kMDQueryScope…` names and folder paths, as written.
    public let scopes: [String]

    /// Finder's "Finder files only" option (no mail messages, contacts or chats among the results).
    public let finderFilesOnly: Bool

    /// Finder's "user files only" option (no system support files among the results).
    public let userFilesOnly: Bool

    /// The folder the search was started in (`SearchCriteria.CurrentFolderPath`): what Finder's scope bar
    /// offers beside "This Mac". Finder's canned searches hold an array here and its templates a single
    /// string; both are read.
    public let currentFolderPaths: [String]

    /// Wraps a dictionary already in memory (for a search Explorer is about to save, or a test).
    public init(propertyList: [String: PropertyListValue]) {
        self.propertyList = propertyList
        let queryDictionary = propertyList[Key.rawQueryDict]
        let criteria = propertyList[Key.searchCriteria]

        let preferredQuery = queryDictionary?[Key.rawQuery]?.stringValue ?? ""
        rawQuery = preferredQuery.isEmpty ? (propertyList[Key.rawQuery]?.stringValue ?? "") : preferredQuery

        let preferredScopes = queryDictionary?[Key.searchScopes]?.flattenedStrings ?? []
        scopes = preferredScopes.isEmpty ? (criteria?[Key.scopeArrayOfPaths]?.flattenedStrings ?? []) : preferredScopes

        finderFilesOnly = Self.flag(queryDictionary?[Key.finderFilesOnly])
        userFilesOnly = Self.flag(queryDictionary?[Key.userFilesOnly])
        currentFolderPaths = criteria?[Key.currentFolderPath]?.flattenedStrings ?? []
    }

    /// Reads the contents of a `.savedSearch` file (XML or binary property list).
    public init(data: Data) throws(SavedSearchError) {
        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw .notAPropertyList(error.localizedDescription)
        }
        guard object is [String: Any], let values = PropertyListValue(object)?.dictionaryValue else {
            throw .notADictionary
        }
        self.init(propertyList: values)
    }

    /// Reads a `.savedSearch` file. Touches the disk: call it off the main thread.
    public init(contentsOf url: URL) throws(SavedSearchError) {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw .unreadable(error.localizedDescription)
        }
        try self.init(data: data)
    }

    /// True when the file holds no search yet: an empty query, or `false`, the placeholder in Finder's
    /// templates for a new smart folder.
    public var isPlaceholder: Bool {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "false"
    }

    /// The search to run, or nil when the file holds none yet (`isPlaceholder`): the placeholder is never
    /// sent to the engine.
    ///
    /// The query and the scopes pass through unchanged. The stand-in filter for Finder's two options is
    /// applied when the file has "user files only" on, and left off when it is off (Finder's "System files
    /// are included" row saves both options as off). With "Finder files only" off alone, the filter is
    /// applied without the part that leaves out mail messages, contacts and chats.
    public var request: SpotlightRequest? {
        guard !isPlaceholder else { return nil }
        var request = SpotlightRequest(rawQuery: rawQuery, scopes: scopes, appliesFinderFilter: userFilesOnly)
        request.includesSpotlightItems = userFilesOnly && !finderFilesOnly
        return request
    }

    /// The dictionary as property-list data, for writing the file back. XML is what Finder writes.
    public func data(format: PropertyListSerialization.PropertyListFormat = .xml) throws(SavedSearchError) -> Data {
        do {
            return try PropertyListSerialization.data(
                fromPropertyList: PropertyListValue.dictionary(propertyList).foundationObject, format: format, options: 0)
        } catch {
            throw .unwritable(error.localizedDescription)
        }
    }

    /// A smart folder for a search Explorer saves, in the shape of Finder's own files (its canned searches):
    /// `CompatibleVersion` 1, `RawQuery`, `RawQueryDict` (the query, the scopes, both options on), and
    /// `SearchCriteria` with the typed text (`AnyAttributeContains`), the folder the search started in, the
    /// scope ('SCev') and its paths, and one Raw Query row holding the query.
    ///
    /// The file holds the user's query, never the stand-in filter for Finder's two options: Finder applies
    /// its own when it opens the file, and Explorer applies the filter because both options are on.
    /// The Raw Query row is written as Finder's canned searches write theirs (`com_apple_RawQueryAttribute`,
    /// 104, "Raw query" and the query; read from Finder.app 27.0). Whether Finder shows a file of Explorer's
    /// as it shows its own is checked once one is opened in Finder.
    ///
    /// With a row "System files are included" both of Finder's options are written as off, as Finder writes
    /// them; with "Spotlight items are included" only "Finder files only" is.
    public static func make(query: String, scopes: [String], typedText: String, startedIn folder: String?,
                            includesSystemFiles: Bool = false, includesSpotlightItems: Bool = false) -> SavedSearch {
        let scopeList = PropertyListValue.array(scopes.map { .string($0) })
        var criteria: [String: PropertyListValue] = [
            Key.anyAttributeContains: .string(typedText),
            Key.scope: .integer(1_396_925_814),
            Key.scopeArrayOfPaths: scopeList,
            Key.criteriaSlices: .array([.dictionary([
                "criteria": .array([.string("com_apple_RawQueryAttribute"), .integer(104)]),
                "displayValues": .array([.string("Raw query"), .string(query)]),
                "rowType": .integer(0),
                "subrows": .array([]),
            ])]),
        ]
        if let folder { criteria[Key.currentFolderPath] = .array([.string(folder)]) }
        return SavedSearch(propertyList: [
            Key.compatibleVersion: .integer(1),
            Key.rawQuery: .string(query),
            Key.rawQueryDict: .dictionary([
                Key.rawQuery: .string(query),
                Key.searchScopes: scopeList,
                Key.finderFilesOnly: .bool(!(includesSystemFiles || includesSpotlightItems)),
                Key.userFilesOnly: .bool(!includesSystemFiles),
            ]),
            Key.searchCriteria: .dictionary(criteria),
        ])
    }

    /// An option is on unless the file says otherwise. A number is read as a Boolean too.
    private static func flag(_ value: PropertyListValue?) -> Bool {
        guard let value else { return true }
        if let flag = value.boolValue { return flag }
        if let number = value.intValue { return number != 0 }
        return true
    }

    /// The keys of a `.savedSearch` file that are read here (all of them Finder's own names).
    private enum Key {
        static let rawQuery = "RawQuery"
        static let rawQueryDict = "RawQueryDict"
        static let searchScopes = "SearchScopes"
        static let finderFilesOnly = "FinderFilesOnly"
        static let userFilesOnly = "UserFilesOnly"
        static let searchCriteria = "SearchCriteria"
        static let scopeArrayOfPaths = "FXScopeArrayOfPaths"
        static let currentFolderPath = "CurrentFolderPath"
        static let compatibleVersion = "CompatibleVersion"
        static let anyAttributeContains = "AnyAttributeContains"
        static let scope = "FXScope"
        static let criteriaSlices = "FXCriteriaSlices"
    }
}
