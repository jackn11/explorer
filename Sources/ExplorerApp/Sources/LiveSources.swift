import ExplorerCore
import ExplorerSearch
import ExplorerSystem
import Foundation

/// The live items of every kind of place: a folder is listed and watched; the computer is the list of
/// volumes; Recents, Shared, a tag and a typed search are Spotlight searches, the same ones Finder runs; a
/// typed search by meaning asks the index of the search by meaning (`SemanticSource`).
final class LiveSources: ItemSourceProviding {
    private let volumes: any VolumeProviding
    private let tagColors: any TagColorProviding
    /// Finder's own built-in searches. They start as Explorer's copies and are replaced by what Finder's
    /// files say as soon as those have been read (off the main thread).
    private var recents = CannedSearches.builtIn(.recents)
    private var shared = CannedSearches.builtIn(.shared)
    /// The sizes of applications and other packages worked out so far, kept for every window.
    private let packageSizes = PackageSizes.shared
    /// The user's own Trash folder: shown together with every other disk's Trash and iCloud Drive's, as in
    /// Finder's Trash window.
    private let userTrash = FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first

    /// The settings, for Finder's "Calculate all sizes"; nil where folders are never sized.
    private let settings: SettingsStore?

    /// The search by meaning a search of that kind asks, or nil where there is none (it then finds
    /// nothing). Asked each time such a search is shown: the app makes the service after its sources.
    var semanticSearch: () -> (any SemanticSearching)?

    init(volumes: any VolumeProviding, tagColors: any TagColorProviding, canned: CannedSearches = CannedSearches(),
         settings: SettingsStore? = nil, semanticSearch: @escaping () -> (any SemanticSearching)? = { nil }) {
        self.volumes = volumes
        self.tagColors = tagColors
        self.settings = settings
        self.semanticSearch = semanticSearch
        Task { [weak self] in
            let recents = await canned.request(for: .recents)
            let shared = await canned.request(for: .shared)
            self?.recents = recents
            self?.shared = shared
        }
    }

    /// Spotlight's record of when each file was last opened.
    var lastOpenedReader: ItemList.LastOpenedReader? {
        { urls in await LastOpenedDates.load(urls) }
    }

    /// A folder's listing, its applications and other packages with their sizes as Finder shows them, and
    /// its links to folders known as such (`LinkTargetSource`).
    private func folder(_ url: URL, shownAs shown: URL? = nil) -> any ItemSource {
        let source = PackageSizingSource(LinkTargetSource(DirectorySource(url: url)), sizes: packageSizes)
        // "Calculate all sizes" is a list view's option, the folder's own or the general one: folders are
        // added up while lists are what the windows show, and not for a view that has no Size column.
        if let settings {
            let place = Location.folder(shown ?? url)
            source.setSizesFolders(Self.sizesFolders(settings, at: place))
            settings.observe(source) { [weak source, weak settings] _ in
                guard let settings else { return }
                source?.setSizesFolders(Self.sizesFolders(settings, at: place))
            }
        }
        return source
    }

    static func sizesFolders(_ settings: BrowserSettings) -> Bool {
        settings.listCalculatesAllSizes && settings.viewStyle == .list
    }

    /// Whether the folders listed at a place are added up: the list option in force there, while lists are
    /// the view windows start in.
    static func sizesFolders(_ settings: SettingsStore, at place: Location) -> Bool {
        sizesFolders(settings.inForce(at: place, in: .list))
    }

    func source(for location: Location) -> any ItemSource {
        guard let request = Self.request(for: location, recents: recents, shared: shared, tagColors: tagColors) else {
            switch location {
            case .folder(let url):
                if let userTrash, Location.key(url) == Location.key(userTrash) {
                    return TrashSource(own: userTrash) { await Task.detached { TrashFolders.all() }.value }
                }
                // Finder shows the system's own applications in Applications (and its utilities in
                // Utilities) although they are kept in another folder.
                if let partner = Self.systemPartner(of: url) {
                    return MergedSource([folder(url), folder(partner, shownAs: url)])
                }
                return folder(url)
            case .computer: return VolumesSource(volumes: volumes)
            case .savedSearch(let file): return SavedSearchSource(file: file)
            case .search(_, _, _, .semantic): return SemanticSource(location, service: semanticSearch())
            default: return EmptySource()
            }
        }
        return SpotlightSource(request)
    }

    /// The Spotlight search behind a place that is a search; nil for a folder, the computer, a search for
    /// nothing and a search by meaning.
    static func request(for location: Location, recents: SpotlightRequest, shared: SpotlightRequest,
                        tagColors: any TagColorProviding) -> SpotlightRequest? {
        let request: SpotlightRequest
        switch location {
        case .folder, .computer, .airDrop, .network, .savedSearch, .semanticSearch, .filing:
            return nil
        case .recents:
            request = recents
        case .shared:
            request = shared
        case .tag(let name):
            let color = SpotlightQueries.TagColor(rawValue: tagColors.labelNumber(forTag: name))
            request = SpotlightRequest(rawQuery: SpotlightQueries.tag(named: name, color: color),
                                       scopes: SpotlightQueries.tagScopes, appliesFinderFilter: true)
        case .search(_, _, _, .semantic):
            // A search by meaning is no Spotlight search.
            return nil
        case .search(let text, let area, let filter, .spotlight):
            // (Nil for a search for nothing.)
            guard let search = searchRequest(text: text, area: area, filter: filter) else { return nil }
            request = search
        }
        return withDateLastOpened(request)
    }

    /// The search for typed text and criteria rows in a scope: both together, either alone as it is (the
    /// typed text's query stays Finder's own string). Nil for a search for nothing.
    static func searchRequest(text: String, area: SearchArea, filter: SearchFilter?) -> SpotlightRequest? {
        let scopes: [String]
        switch area {
        case .thisMac: scopes = [SpotlightScope.computer]
        case .folder(let url): scopes = [url.path]
        case .network: scopes = [SpotlightScope.network]
        case .places(let urls): scopes = urls.map(\.path)
        }
        // (The rows' query is empty when they only say what is included.)
        let rows = filter.flatMap { $0.query.isEmpty ? nil : $0.query }
        let parts = [TypedKeywords.query(text), rows].compactMap { $0 }
        guard let query = parts.count == 1 ? parts.first : SpotlightQueries.all(parts) else { return nil }
        // "System files are included": no filter at all, as Finder saves such a search. "Spotlight items
        // are included": the filter without the part that leaves out mail messages, contacts and chats.
        var request = SpotlightRequest(rawQuery: query, scopes: scopes, appliesFinderFilter: !(filter?.includesSystemFiles ?? false))
        request.includesSpotlightItems = filter?.includesSpotlightItems ?? false
        return request
    }

    /// The request with the date each result was last opened asked for along with it. The list view shows
    /// that date for every place that is a search (Finder's columns there are Name, Kind, Date Last
    /// Opened), and the query hands it over with its results; asking each file afterwards costs a lookup
    /// per file.
    static func withDateLastOpened(_ request: SpotlightRequest) -> SpotlightRequest {
        var request = request
        if !request.attributes.contains(SpotlightSource.lastUsedDate) { request.attributes.append(SpotlightSource.lastUsedDate) }
        return request
    }
}

nonisolated extension LiveSources {
    /// The system's folder whose contents Finder lists together with `url`'s: `/System/Applications` for
    /// `/Applications`, and the same for the Utilities folder in each (seen side by side with a Finder
    /// window, 2026-11-25: App Store, Calculator and the others are in the system's folder and are listed in
    /// Applications). Nil for every other folder.
    static func systemPartner(of url: URL) -> URL? {
        switch url.standardizedFileURL.path {
        case "/Applications": return URL(fileURLWithPath: "/System/Applications", isDirectory: true)
        case "/Applications/Utilities": return URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true)
        default: return nil
        }
    }
}

/// Several folders listed as one place. The first is the place itself: its failure is the place's, and it
/// is the one followed when it moves. The others add their items; one of them failing only adds nothing.
///
/// A name is listed once. Where another folder has an item under a name the place itself has, the place's
/// own is the one shown and the other is kept back (both Applications folders hold a "Utilities": Finder
/// shows one, and so must this; the place's own Utilities is in its turn listed together with the
/// system's). Should the place's own go, the one kept back takes its place.
@MainActor
final class MergedSource: ItemSource {
    private let sources: [any ItemSource]
    private var handler: (@MainActor (ItemSourceEvent) -> Void)?
    /// What each source has delivered and not taken back, to take it back when that source starts over.
    private var delivered: [[URL]]
    /// The place's own items, by URL, each with the name it is listed under.
    private var ownNames: [URL: String] = [:]
    /// The other sources' items that are shown, and the ones kept back for having a name the place has.
    private var shown: [URL: (item: FileItem, source: Int)] = [:]
    private var keptBack: [URL: (item: FileItem, source: Int)] = [:]
    private var finished: Set<Int> = []
    private var saidFinished = false
    /// Goes up with every start and stop, so a source's late event is dropped.
    private var generation = 0

    /// True when every folder's items are all listed, same names or not (the Trash folders of several
    /// disks: two items of one name are two items).
    private let listsEveryName: Bool

    init(_ sources: [any ItemSource], listsEveryName: Bool = false) {
        self.sources = sources
        self.listsEveryName = listsEveryName
        delivered = Array(repeating: [], count: sources.count)
    }

    func start(_ handler: @escaping @MainActor (ItemSourceEvent) -> Void) {
        // The folders' own listings are started once and never stopped first: a listing that was stopped
        // does not start again.
        forgetAll()
        self.handler = handler
        generation += 1
        let token = generation
        handler(.reset)
        for (index, source) in sources.enumerated() {
            source.start { [weak self] event in
                guard let self, self.generation == token else { return }
                self.take(event, from: index)
            }
        }
    }

    func stop() {
        generation += 1
        handler = nil
        for source in sources { source.stop() }
        forgetAll()
    }

    private func forgetAll() {
        delivered = Array(repeating: [], count: sources.count)
        ownNames = [:]
        shown = [:]
        keptBack = [:]
        finished = []
        saidFinished = false
    }

    /// The name two items are the same item under: letters compared as Finder lists them, without regard
    /// to case or to how an accent is stored.
    static func key(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    private func take(_ event: ItemSourceEvent, from index: Int) {
        guard let handler else { return }
        switch event {
        case .reset:
            // Only this source starts over: what it had delivered is taken back.
            let gone = delivered[index]
            delivered[index] = []
            if index == 0 {
                ownNames = [:]
            } else {
                shown = shown.filter { $0.value.source != index }
                keptBack = keptBack.filter { $0.value.source != index }
            }
            if !gone.isEmpty { handler(.removed(gone)) }
            if index == 0 { showWhatWasKeptBack() }
        case .added(let items):
            if index == 0 {
                for item in items { ownNames[item.url] = Self.key(item.name) }
                // Another folder's item under one of these names gives way.
                let names = listsEveryName ? [] : Set(items.map { Self.key($0.name) })
                let giving = shown.filter { names.contains(Self.key($0.value.item.name)) }
                if !giving.isEmpty {
                    for (url, entry) in giving {
                        shown[url] = nil
                        keptBack[url] = entry
                        delivered[entry.source].removeAll { $0 == url }
                    }
                    handler(.removed(Array(giving.keys)))
                }
                delivered[0].append(contentsOf: items.map(\.url))
                handler(.added(items))
            } else {
                let own = listsEveryName ? [] : Set(ownNames.values)
                var visible: [FileItem] = []
                for item in items {
                    if own.contains(Self.key(item.name)) {
                        keptBack[item.url] = (item, index)
                    } else {
                        shown[item.url] = (item, index)
                        visible.append(item)
                    }
                }
                delivered[index].append(contentsOf: visible.map(\.url))
                if !visible.isEmpty { handler(.added(visible)) }
            }
        case .removed(let urls):
            let gone = Set(urls)
            if index == 0 {
                for url in urls { ownNames[url] = nil }
                delivered[0].removeAll { gone.contains($0) }
                handler(.removed(urls))
                showWhatWasKeptBack()
            } else {
                for url in urls { keptBack[url] = nil }
                let visible = urls.filter { shown[$0] != nil }
                for url in visible { shown[url] = nil }
                delivered[index].removeAll { gone.contains($0) }
                if !visible.isEmpty { handler(.removed(visible)) }
            }
        case .updated(let items):
            if index == 0 {
                handler(.updated(items))
            } else {
                var visible: [FileItem] = []
                for item in items {
                    if keptBack[item.url] != nil {
                        keptBack[item.url] = (item, index)
                    } else if shown[item.url] != nil {
                        shown[item.url] = (item, index)
                        visible.append(item)
                    }
                }
                if !visible.isEmpty { handler(.updated(visible)) }
            }
        case .finishedInitialLoad:
            finish(index)
        case .failed(let failure):
            if index == 0 {
                handler(.failed(failure))
            } else {
                finish(index)
            }
        case .relocated(let url):
            if index == 0 { handler(.relocated(url)) }
        }
    }

    /// Shows the items that were kept back for a name the place itself no longer has.
    private func showWhatWasKeptBack() {
        let own = Set(ownNames.values)
        let free = keptBack.filter { !own.contains(Self.key($0.value.item.name)) }
        guard !free.isEmpty else { return }
        for (url, entry) in free {
            keptBack[url] = nil
            shown[url] = entry
            delivered[entry.source].append(url)
        }
        handler?(.added(free.values.map(\.item)))
    }

    private func finish(_ index: Int) {
        finished.insert(index)
        guard !saidFinished, finished.count == sources.count else { return }
        saidFinished = true
        handler?(.finishedInitialLoad)
    }
}

/// A place with nothing in it (a search for no words).
@MainActor
private final class EmptySource: ItemSource {
    func start(_ handler: @escaping @MainActor (ItemSourceEvent) -> Void) {
        handler(.reset)
        handler(.finishedInitialLoad)
    }

    func stop() {}
}

/// A smart folder: its file is read off the main thread, then its search runs as the file says (Finder's
/// two options as the file has them). A file that holds no search yet (Finder's template) lists nothing; a
/// file that cannot be read fails as a place that is not there.
@MainActor
final class SavedSearchSource: ItemSource {
    private let file: URL
    private var inner: (any ItemSource)?
    /// Goes up with every start and stop, so a late reading is dropped.
    private var generation = 0

    init(file: URL) {
        self.file = file
    }

    private enum Reading: Sendable {
        case search(SpotlightRequest)
        case nothing
        case unreadable
    }

    func start(_ handler: @escaping @MainActor (ItemSourceEvent) -> Void) {
        generation += 1
        let token = generation
        let file = self.file
        Task { [weak self] in
            let reading = await Task.detached { () -> Reading in
                guard let saved = try? SavedSearch(contentsOf: file) else { return .unreadable }
                return saved.request.map { .search($0) } ?? .nothing
            }.value
            guard let self, self.generation == token else { return }
            switch reading {
            case .search(let request):
                let inner = SpotlightSource(LiveSources.withDateLastOpened(request))
                self.inner = inner
                inner.start(handler)
            case .nothing:
                handler(.reset)
                handler(.finishedInitialLoad)
            case .unreadable:
                handler(.failed(.notFound(file)))
            }
        }
    }

    func stop() {
        generation += 1
        inner?.stop()
        inner = nil
    }
}

/// The Trash as Finder shows it: the user's own Trash folder together with the Trash every other disk keeps
/// for them and iCloud Drive's. Which folders those are is asked off the main thread first; the user's own
/// is the place itself (its failure is the place's).
@MainActor
final class TrashSource: ItemSource {
    private let own: URL
    private let folders: @Sendable () async -> [URL]
    private var inner: MergedSource?
    /// Goes up with every start and stop, so a late answer is dropped.
    private var generation = 0

    init(own: URL, folders: @escaping @Sendable () async -> [URL]) {
        self.own = own
        self.folders = folders
    }

    func start(_ handler: @escaping @MainActor (ItemSourceEvent) -> Void) {
        generation += 1
        let token = generation
        let own = self.own
        let folders = self.folders
        Task { [weak self] in
            let others = await folders().filter { Location.key($0) != Location.key(own) }
            guard let self, self.generation == token else { return }
            let merged = MergedSource(([own] + others).map { DirectorySource(url: $0) }, listsEveryName: true)
            self.inner = merged
            merged.start(handler)
        }
    }

    func stop() {
        generation += 1
        inner?.stop()
        inner = nil
    }
}
