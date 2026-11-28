import Foundation

/// Finder's built-in searches: the places in its sidebar and Go menu that are searches, not folders.
///
/// Each is a small bundle inside Finder.app holding an ordinary `.savedSearch` file. The raw value is the
/// bundle's name without its `.cannedSearch` extension.
public enum CannedSearch: String, Sendable, CaseIterable {
    /// Recents: documents opened recently.
    case recents = "myDocuments"
    /// Shared: every shared document.
    case shared = "SharedDocuments"
    /// The documents others shared with the user.
    case sharedWithMe = "SharedWithMe"
    /// The documents the user shared.
    case sharedByMe = "SharedByMe"
}

/// Reads Finder's built-in searches from Finder's own files, so Explorer's Recents and Shared are whatever
/// this version of macOS says they are.
///
/// The files are at
/// `/System/Library/CoreServices/Finder.app/Contents/Resources/MyLibraries/<name>.cannedSearch/Resources/search.savedSearch`.
/// When one is missing or cannot be read, the copy built into Explorer is used instead: the strings those
/// files hold on macOS 27.0.
public struct CannedSearches: Sendable {
    /// Where a request came from.
    public enum Origin: Sendable, Equatable {
        /// Read from Finder's file at this URL.
        case finderFile(URL)
        /// Finder's file was missing, unreadable or empty: Explorer's own copy.
        case builtIn
    }

    /// A built-in search ready to run, and where it was read from.
    public struct Loaded: Sendable, Equatable {
        /// The search to run.
        public let request: SpotlightRequest
        /// Whether it is Finder's file or Explorer's copy.
        public let origin: Origin
    }

    /// The folder of canned searches inside Finder.app.
    public static let finderDirectory = URL(
        fileURLWithPath: "/System/Library/CoreServices/Finder.app/Contents/Resources/MyLibraries", isDirectory: true)

    /// The folder the `.cannedSearch` bundles are looked for in.
    public let directory: URL

    /// Reads from Finder.app, or from another folder laid out the same way.
    public init(directory: URL = CannedSearches.finderDirectory) {
        self.directory = directory
    }

    /// The `.savedSearch` file of one built-in search.
    public func fileURL(for search: CannedSearch) -> URL {
        directory
            .appendingPathComponent(search.rawValue + ".cannedSearch", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("search.savedSearch", isDirectory: false)
    }

    /// The request for one built-in search, read from Finder's file, with Explorer's copy as the fallback.
    /// The query, the scope and the two options are the file's. Touches the disk: call it off the main
    /// thread (or use `request(for:)`).
    public func load(_ search: CannedSearch) -> Loaded {
        let url = fileURL(for: search)
        guard let saved = try? SavedSearch(contentsOf: url), let request = saved.request else {
            return Loaded(request: Self.builtIn(search), origin: .builtIn)
        }
        return Loaded(request: Self.presented(request, as: search), origin: .finderFile(url))
    }

    /// The request for one built-in search, read away from the caller's thread: the file is read on the
    /// shared pool of background threads whatever actor the caller is on, so main-actor code can simply
    /// `await` it.
    @concurrent public func request(for search: CannedSearch) async -> SpotlightRequest {
        load(search).request
    }

    /// Explorer's own copy of a built-in search: the query and scope Finder's file holds on macOS 27.0,
    /// with both of Finder's options on, as in the file.
    public static func builtIn(_ search: CannedSearch) -> SpotlightRequest {
        let query: String
        switch search {
        case .recents:
            query = "(kMDItemLastUsedDate = \"*\") && ((kMDItemContentTypeTree = public.content)"
                + " || (kMDItemContentTypeTree = \"com.microsoft.*\"cdw) || (kMDItemContentTypeTree = public.archive))"
        case .shared:
            query = "kMDItemIsShared=1"
        case .sharedWithMe:
            query = "kMDItemShareOwner=*"
        case .sharedByMe:
            query = "_kMDItemIsCloudShared=* && kMDItemShareOwner!=*"
        }
        return presented(SpotlightRequest(rawQuery: query, scopes: [SpotlightScope.myFiles], appliesFinderFilter: true),
                         as: search)
    }

    /// Adds what the file does not say but Finder does: Recents is shown by Date Last Opened, newest
    /// first, so its results carry that date.
    private static func presented(_ request: SpotlightRequest, as search: CannedSearch) -> SpotlightRequest {
        guard search == .recents else { return request }
        var request = request
        request.sort = SpotlightRequest.Sort(attribute: lastUsedDate, ascending: false)
        if !request.attributes.contains(lastUsedDate) { request.attributes.append(lastUsedDate) }
        return request
    }

    private static let lastUsedDate = "kMDItemLastUsedDate"
}
