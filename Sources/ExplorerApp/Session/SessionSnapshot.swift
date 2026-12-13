import ExplorerCore
import Foundation

/// Explorer's own record of its windows and tabs, as written to the session file: the windows from back to
/// front, each with its tabs in order, the tab in front and the window's frame; for every tab the place,
/// how it is shown, what is selected and its Back and Forward lists.
///
/// (Why Explorer keeps this itself: macOS can discard AppKit's window state when an app quits, and AppKit's
/// restoration says nothing about tabs.)
///
/// The file is JSON. Fields are plain strings and numbers so that an older Explorer can read a newer file:
/// a place of a kind it does not know is skipped.
public nonisolated struct SessionSnapshot: Codable, Equatable, Sendable {
    public var version = 1
    public var windows: [Window]

    public init(windows: [Window] = []) {
        self.windows = windows
    }

    public struct Window: Codable, Equatable, Sendable {
        public var tabs: [Tab]
        /// Index into `tabs` of the tab in front.
        public var selectedTab: Int
        /// The window's frame in screen coordinates; nil when it was never placed.
        public var frame: Frame?

        public init(tabs: [Tab], selectedTab: Int = 0, frame: Frame? = nil) {
            self.tabs = tabs
            self.selectedTab = selectedTab
            self.frame = frame
        }
    }

    public struct Frame: Codable, Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double

        public init(_ rect: CGRect) {
            x = rect.origin.x
            y = rect.origin.y
            width = rect.width
            height = rect.height
        }

        public var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    public struct Tab: Codable, Equatable, Sendable {
        public var place: Place
        /// `ViewStyle`'s raw value.
        public var viewStyle: String
        public var sort: Sort
        /// The order of Recents in this tab; nil in files written before Recents had its own.
        public var recentsSort: Sort?
        public var showsHidden: Bool
        /// `GroupKey`'s raw value; nil in files written before there were groups, and without groups.
        public var group: String? = nil
        /// Paths of the selected items.
        public var selection: [String]
        /// The Back list, oldest first.
        public var back: [Entry]
        /// The Forward list, nearest first.
        public var forward: [Entry]
    }

    /// One step of a tab's history.
    public struct Entry: Codable, Equatable, Sendable {
        public var place: Place
        public var selection: [String]
    }

    public struct Sort: Codable, Equatable, Sendable {
        /// `SortKey`'s raw value.
        public var key: String
        public var ascending: Bool
        public var foldersFirst: Bool

        public init(_ rule: SortRule) {
            key = rule.key.rawValue
            ascending = rule.ascending
            foldersFirst = rule.foldersFirst
        }

        /// The rule; a key this version does not know sorts by name.
        public var rule: SortRule {
            SortRule(key: SortKey(rawValue: key) ?? .name, ascending: ascending, foldersFirst: foldersFirst)
        }
    }

    /// A `Location` as it is written down.
    public struct Place: Codable, Equatable, Sendable {
        /// "folder", "computer", "recents", "shared", "tag", "search" or "savedsearch".
        public var kind: String
        /// The folder's path.
        public var path: String?
        /// The tag's name, or the words searched for.
        public var text: String?
        /// For a search in a folder, that folder's path; "network" for the connected servers; nil means
        /// "This Mac" (or `scopes`).
        public var scope: String?
        /// For a search in places the user chose ("Other…"), their paths.
        public var scopes: [String]?
        /// For a search with criteria rows, their query and the rows themselves (encoded).
        public var filterQuery: String?
        public var filterRows: Data?
        public var filterIncludesSystemFiles: Bool?
        public var filterIncludesSpotlightItems: Bool?
        /// The tokens in the search field (encoded), when there are any.
        public var filterTokens: Data?
        /// How a search finds things, when not by Spotlight: "semantic" for a search by meaning.
        public var searchKind: String?

        public init(_ location: Location) {
            switch location {
            case .folder(let url):
                kind = "folder"
                path = Paths.display(url.standardizedFileURL.path)
            case .computer: kind = "computer"
            case .recents: kind = "recents"
            case .shared: kind = "shared"
            case .airDrop: kind = "airdrop"
            case .network: kind = "network"
            case .semanticSearch: kind = "semanticsearch"
            case .filing: kind = "filing"
            case .savedSearch(let url):
                kind = "savedsearch"
                path = Paths.display(url.standardizedFileURL.path)
            case .tag(let name):
                kind = "tag"
                text = name
            case .search(let words, let area, let filter, let searchKind):
                kind = "search"
                text = words
                if searchKind != .spotlight { self.searchKind = searchKind.rawValue }
                switch area {
                case .thisMac: break
                case .folder(let url): scope = Paths.display(url.standardizedFileURL.path)
                // Not a path: a path always begins with "/".
                case .network: scope = "network"
                case .places(let urls): scopes = urls.map { Paths.display($0.standardizedFileURL.path) }
                }
                filterQuery = filter?.query
                filterRows = filter?.rows
                filterIncludesSystemFiles = filter?.includesSystemFiles
                filterIncludesSpotlightItems = filter?.includesSpotlightItems
                if let tokens = filter?.tokens, !tokens.isEmpty { filterTokens = tokens }
            }
        }

        /// The place, or nil when the record is of a kind this version does not know or lacks its part.
        public var location: Location? {
            switch kind {
            case "folder":
                guard let path, path.hasPrefix("/") else { return nil }
                return .folder(URL(fileURLWithPath: path, isDirectory: true))
            case "computer": return .computer
            case "recents": return .recents
            case "shared": return .shared
            case "airdrop": return .airDrop
            case "network": return .network
            // (Written by the versions in which searching by meaning was a page of its own.)
            case "semanticsearch": return .search("", .thisMac, nil, .semantic)
            case "filing": return .filing
            case "savedsearch":
                guard let path, path.hasPrefix("/") else { return nil }
                return .savedSearch(URL(fileURLWithPath: path, isDirectory: false))
            case "tag":
                guard let text else { return nil }
                return .tag(text)
            case "search":
                guard let text else { return nil }
                var filter: SearchFilter?
                let system = filterIncludesSystemFiles ?? false
                let spotlight = filterIncludesSpotlightItems ?? false
                if let filterQuery, !filterQuery.isEmpty || system || spotlight {
                    filter = SearchFilter(query: filterQuery, rows: filterRows ?? Data(), includesSystemFiles: system,
                                          includesSpotlightItems: spotlight, tokens: filterTokens ?? Data())
                }
                // (A kind this version does not know is searched by Spotlight.)
                let how = searchKind.flatMap(SearchKind.init(rawValue:)) ?? .spotlight
                if let scope, scope.hasPrefix("/") {
                    return .search(text, .folder(URL(fileURLWithPath: scope, isDirectory: true)), filter, how)
                }
                if scope == "network" { return .search(text, .network, filter, how) }
                let chosen = (scopes ?? []).filter { $0.hasPrefix("/") }
                if !chosen.isEmpty {
                    return .search(text, .places(chosen.map { URL(fileURLWithPath: $0, isDirectory: true) }), filter, how)
                }
                return .search(text, .thisMac, filter, how)
            default:
                return nil
            }
        }
    }
}

nonisolated extension SessionSnapshot.Entry {
    init(_ entry: NavigationHistory.Entry) {
        place = SessionSnapshot.Place(entry.location)
        selection = entry.selection.map(\.path)
    }

    /// The history step, or nil when its place cannot be read.
    var entry: NavigationHistory.Entry? {
        guard let location = place.location else { return nil }
        return NavigationHistory.Entry(location: location, selection: selection.map(SessionSnapshot.url(ofSelected:)))
    }
}

nonisolated extension SessionSnapshot {
    /// A selected item's URL from its saved path. (Said not to be a folder so that Foundation does not go
    /// to the disk to find out; views match selected items by name or path.)
    static func url(ofSelected path: String) -> URL {
        URL(fileURLWithPath: path, isDirectory: false)
    }
}

extension BrowserState {
    /// This tab as the session file holds it.
    public var sessionTab: SessionSnapshot.Tab {
        SessionSnapshot.Tab(place: SessionSnapshot.Place(location), viewStyle: viewStyle.rawValue,
                            sort: SessionSnapshot.Sort(placeSort), recentsSort: SessionSnapshot.Sort(recentsSort),
                            showsHidden: showsHidden, group: group == .none ? nil : group.rawValue,
                            selection: selection.map(\.path),
                            back: history.back.map { SessionSnapshot.Entry($0) },
                            forward: history.forward.map { SessionSnapshot.Entry($0) })
    }

    /// A tab's state from the session file. `place` is where the tab opens: the saved place, or what took
    /// its place when that folder is gone (the saved selection then no longer applies). Nil when the tab
    /// has no place this version can show.
    public convenience init?(restoring tab: SessionSnapshot.Tab, at place: Location? = nil) {
        guard let location = place ?? tab.place.location else { return nil }
        let moved = tab.place.location.map { $0 != location } ?? true
        let selection = moved ? [] : tab.selection.map(SessionSnapshot.url(ofSelected:))
        let history = NavigationHistory(back: tab.back.compactMap(\.entry),
                                        current: NavigationHistory.Entry(location: location, selection: selection),
                                        forward: tab.forward.compactMap(\.entry))
        self.init(history: history, viewStyle: ViewStyle(rawValue: tab.viewStyle) ?? .icon, sort: tab.sort.rule,
                  recentsSort: tab.recentsSort?.rule ?? BrowserState.defaultRecentsSort,
                  showsHidden: tab.showsHidden, selection: selection)
        if let group = tab.group.flatMap(GroupKey.init(rawValue:)) { setGroup(group) }
    }
}
