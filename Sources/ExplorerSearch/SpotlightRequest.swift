import Foundation

/// One search to run through Spotlight: what `SpotlightQueryRunner` is given.
///
/// A request is a plain value. It can be built from typed text (`init(typedText:nameOnly:scopes:)`), read
/// from one of Finder's built-in searches (`CannedSearches`) or from a smart folder (`SavedSearch`), or put
/// together from the fragments in `SpotlightQueries`.
public struct SpotlightRequest: Sendable, Hashable {
    /// An attribute to sort the results by, and the direction. The engine itself is never asked to sort
    /// (MDQuery.h: sorting attributes cost memory and CPU on the query); this tells the view how the
    /// search wants to be shown, as Finder's Recents is shown newest first.
    public struct Sort: Sendable, Hashable {
        /// A Spotlight attribute name, for example `kMDItemLastUsedDate`.
        public var attribute: String
        /// True for smallest (oldest, A) first; false for largest (newest, Z) first.
        public var ascending: Bool

        /// An order by one attribute, in one direction.
        public init(attribute: String, ascending: Bool) {
            self.attribute = attribute
            self.ascending = ascending
        }
    }

    /// The query in Spotlight's own query language, as the user's search or the saved file states it.
    /// It never contains the filter that stands in for Finder's two options; see `queryString`.
    public var rawQuery: String

    /// Where to search: `kMDQueryScope…` constants as strings (`SpotlightScope`) and folder paths, handed
    /// to the engine unchanged. Empty means no limit. A folder scope includes its subfolders.
    public var scopes: [String]

    /// True when the search has both of Finder's options on, "user files only" and "Finder files only"
    /// (a search typed into the search box, Recents, Shared, and a smart folder that says so). Finder sets
    /// those through functions no header declares; here `SpotlightQueries.finderFilter(_:)` stands in for
    /// them. False for a search with Finder's "System files are included" row.
    public var appliesFinderFilter: Bool

    /// True for a search with a row "Spotlight items are included": the part of the filter that leaves out
    /// mail messages, contacts and chats is not applied. Only looked at while `appliesFinderFilter` is true.
    public var includesSpotlightItems = false

    /// How the search wants its results ordered, if it says. Not applied by the engine.
    public var sort: Sort?

    /// The largest number of results to gather, or nil for all of them (Finder lists results in full).
    public var maxCount: Int?

    /// Spotlight attributes to deliver with each result besides its path, for example
    /// `kMDItemLastUsedDate` for Recents. The query itself carries their values, which costs it memory
    /// for every result (some tens of bytes a value): ask only for what the view shows or sorts by.
    public var attributes: [String]

    /// A request put together from its parts. `rawQuery` is the user's own query; whether the stand-in for
    /// Finder's two options is added to it is said by `appliesFinderFilter`, never by writing it into the
    /// string.
    public init(rawQuery: String, scopes: [String], appliesFinderFilter: Bool, sort: Sort? = nil,
                maxCount: Int? = nil, attributes: [String] = []) {
        self.rawQuery = rawQuery
        self.scopes = scopes
        self.appliesFinderFilter = appliesFinderFilter
        self.sort = sort
        self.maxCount = maxCount
        self.attributes = attributes
    }

    /// A search for text typed into the search box, as Finder runs it: every word must match, in names and
    /// contents, or with `nameOnly` in names alone ("Search by Name"). Finder's two options are on, as
    /// they are for every search typed in Finder. Nil when the text holds nothing to search for: an empty
    /// search runs no query.
    public init?(typedText: String, nameOnly: Bool = false, scopes: [String]) {
        guard let query = nameOnly ? SpotlightQueries.nameOnly(typedText) : SpotlightQueries.typedText(typedText) else {
            return nil
        }
        self.init(rawQuery: query, scopes: scopes, appliesFinderFilter: true)
    }

    /// The string the engine is given: `rawQuery`, wrapped in the stand-in filter when the request applies
    /// it.
    public var queryString: String {
        guard appliesFinderFilter else { return rawQuery }
        return SpotlightQueries.finderFilter(rawQuery, finderFilesOnly: !includesSpotlightItems)
    }
}

/// The scope names Spotlight understands besides folder paths, as the strings a request carries.
///
/// The first six are the values of the constants MDQuery.h declares (a test compares them). `myFiles` is
/// declared in no header: it is the scope string in Finder's own canned searches (Recents, Shared), which
/// the engine accepts as a string on macOS 27.0.
public enum SpotlightScope {
    /// All locally mounted volumes plus the home folder: Finder's "This Mac".
    public static let computer = "kMDQueryScopeComputer"
    /// The volume and folder that hold the home folder.
    public static let home = "kMDQueryScopeHome"
    /// All mounted server volumes: Finder's "Network" scope.
    public static let network = "kMDQueryScopeNetwork"
    /// Indexed local volumes, indexed server volumes and the home folder.
    public static let allIndexed = "kMDQueryScopeAllIndexed"
    /// Indexed local volumes plus the home folder.
    public static let computerIndexed = "kMDQueryScopeComputerIndexed"
    /// Indexed server volumes.
    public static let networkIndexed = "kMDQueryScopeNetworkIndexed"
    /// The user's own files, as Finder's Recents and Shared searches scope themselves.
    public static let myFiles = "kMDQueryScopeMyFiles"
}
