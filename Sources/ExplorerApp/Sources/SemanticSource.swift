import ExplorerCore
import ExplorerSearch
import ExplorerSystem
import Foundation

/// The files a search by meaning finds, as the items of a place, so that such a search is shown in the same
/// views as every other place: the index's closest files for the words, in the scope searched, each read
/// from the disk into an item that carries its place among them (`FileItem.rank`, 0 the closest), so that a
/// view sorted by relevance lists the best match first.
///
/// The index is not always ready. An empty one is built the first time a search needs it (one that is being
/// built already, by another window or by itself, is waited for and not built twice); while the first index
/// is being made nothing is listed, and the listing still counts as loaded. Whenever the index holds
/// something new while the place is shown and no build is running, the words are looked for again and only
/// the difference is reported: what is no longer found goes, what is newly found comes, and a file whose
/// place among them (or anything else about it) changed is updated. A search does not bring the index up to
/// date: the index keeps itself up to date.
///
/// Each time the files found are listed, `didList` is posted.
@MainActor
final class SemanticSource: ItemSource {
    /// Posted on the main thread each time the files found are listed (the first time, and after every
    /// search again), and when there is nothing to search (no words, no index, the network, no model), with
    /// the source as its object and `placeKey`, `countKey` and `farKey` in its user info. Not while the
    /// first index is being made: the files found are listed when it is done.
    nonisolated static let didList = Notification.Name("ExplorerSemanticSourceDidList")
    /// The place listed: a `Location`.
    nonisolated static let placeKey = "place"
    /// How many files are listed: an `Int`.
    nonisolated static let countKey = "count"
    /// Whether the best match is only the nearest there is, not close to what was asked: a `Bool`. True when
    /// anything is listed, the model's scores tell what is close (`SemanticIndexStatus.closeScore`), and
    /// the first file listed scores under that without having been asked for by its name.
    nonisolated static let farKey = "far"
    /// The most files listed: the best matches, not every file with a score.
    nonisolated static let limit = 40

    /// The search listed.
    let place: Location
    private let words: String
    private let area: SearchArea
    private let service: (any SemanticSearching)?
    private let center: NotificationCenter

    private var started = false
    private var handler: (@MainActor (ItemSourceEvent) -> Void)?
    /// Goes up with every search, so that the answer to an older one is dropped.
    private var generation = 0
    /// What the index held when last heard from.
    private var status = SemanticIndexStatus()
    /// The revision of the index the words were last looked for in; nil before the first search.
    private var searchedRevision: Int?
    /// Whether `.finishedInitialLoad` has been sent.
    private var loaded = false
    /// The items listed, by path, as they were delivered.
    private var listed: [String: FileItem] = [:]
    /// Follows the index as it changes.
    private var listening: Task<Void, Never>?
    /// The build of the first index, when this source started it.
    private var building: Task<Void, Never>?

    /// `place` is a search by meaning (`Location.search` of kind `.semantic`); any other place lists
    /// nothing. Without a service nothing is found.
    init(_ place: Location, service: (any SemanticSearching)?, center: NotificationCenter = .default) {
        self.place = place
        self.service = service
        self.center = center
        if case .search(let words, let area, _, .semantic) = place {
            self.words = words.trimmingCharacters(in: .whitespacesAndNewlines)
            self.area = area
        } else {
            words = ""
            area = .thisMac
        }
    }

    isolated deinit {
        // (A source let go without being stopped stops following the index.)
        listening?.cancel()
    }

    func start(_ handler: @escaping @MainActor (ItemSourceEvent) -> Void) {
        guard !started else { return }
        started = true
        self.handler = handler
        handler(.reset)
        var nowhere = false
        if case .network = area { nowhere = true }
        // Nothing to look for, nothing to look in, or a scope the index never reads (other computers' disks).
        guard let service, !words.isEmpty, !nowhere else {
            finishLoading()
            announce(count: 0, far: false)
            return
        }
        listen(to: service)
        Task { [weak self] in
            let status = await service.status()
            // (A change heard meanwhile has been searched for already, with what the index holds now.)
            guard let self, self.handler != nil, self.searchedRevision == nil else { return }
            self.status = status
            guard status.passages == 0 else {
                // (While an index is being made anew, the one it replaces answers.)
                self.search(with: service)
                return
            }
            // No index yet: nothing to list until it is made. One being made is heard of when it is done;
            // otherwise it is made now, when there is a model to make it with.
            self.finishLoading()
            if !status.isBuilding {
                if status.modelAvailable {
                    self.build(with: service)
                } else {
                    self.announce(count: 0, far: false)
                }
            }
        }
    }

    func stop() {
        handler = nil
        generation += 1
        listening?.cancel()
        listening = nil
        // (A build that was started goes on: the index is made all the same, for the next search.)
        building?.cancel()
        building = nil
    }

    /// Where a search in a scope looks: in everything the index holds for This Mac, else in the folder or
    /// the places searched. (The network is never searched.)
    nonisolated static func folders(in area: SearchArea) -> [URL]? {
        switch area {
        case .thisMac, .network: return nil
        case .folder(let url): return [url]
        case .places(let urls): return urls
        }
    }

    // MARK: The index

    /// Follows the index as it changes: when it holds something other than what was searched, and no build
    /// is running, the words are looked for again. (Progress while a build runs looks for nothing; the end of
    /// the build is heard as well.)
    private func listen(to service: any SemanticSearching) {
        let changes = service.changes()
        listening = Task { [weak self] in
            for await status in changes {
                guard let self, self.handler != nil else { return }
                self.status = status
                if !status.isBuilding, self.building == nil, status.revision != self.searchedRevision {
                    self.search(with: service)
                }
            }
        }
    }

    /// Makes the first index. A build that is running already is joined by the service, not run twice.
    private func build(with service: any SemanticSearching) {
        guard building == nil else { return }
        building = Task { [weak self] in
            let done = await service.build(fresh: false) { _ in }
            guard let self, self.handler != nil else { return }
            self.building = nil
            self.status = done
            // (The end of the build may have been heard already and searched for: then not again.)
            if done.revision != self.searchedRevision { self.search(with: service) }
        }
    }

    // MARK: Searching

    /// Looks for the words in the scope and lists what is found, best first.
    private func search(with service: any SemanticSearching) {
        generation += 1
        let asked = generation
        searchedRevision = status.revision
        let words = self.words, folders = Self.folders(in: area), limit = Self.limit
        Task { [weak self] in
            let matches = await service.search(words, limit: limit, within: folders)
            let items = await Task.detached(priority: .userInitiated) { SemanticSource.read(matches) }.value
            guard let self, self.handler != nil, self.generation == asked else { return }
            self.list(items, from: matches)
        }
    }

    /// Reads the files found, off the main thread: an item each, carrying its place among them and the date
    /// it was last opened (a list of a search shows Date Last Opened, and asks no one else for it). A file
    /// that is gone, or may not be read, is left out; the others keep their places.
    nonisolated static func read(_ matches: [SemanticMatch]) -> [FileItem] {
        let opened = LastOpenedDates.read(matches.map(\.url))
        return matches.enumerated().compactMap { place, match in
            guard var item = try? FileItemReader.read(match.url) else { return nil }
            item.rank = place
            item.lastOpened = opened[match.url]
            return item
        }
    }

    /// Reports what changed since the last listing (all of it, the first time), then says the listing is
    /// loaded and posts `didList`.
    private func list(_ items: [FileItem], from matches: [SemanticMatch]) {
        guard let handler else { return }
        var now: [String: FileItem] = [:]
        for item in items { now[item.url.path] = item }
        let gone = listed.filter { now[$0.key] == nil }.map(\.value.url)
        let new = items.filter { listed[$0.url.path] == nil }
        let changed = items.filter { item in listed[item.url.path].map { $0 != item } ?? false }
        listed = now
        if !gone.isEmpty { handler(.removed(gone)) }
        if !new.isEmpty { handler(.added(new)) }
        if !changed.isEmpty { handler(.updated(changed)) }
        finishLoading()
        // The best match listed, and whether it is only the nearest there is (as the page greyed it).
        let best = items.first.flatMap { item in item.rank.flatMap { matches.indices.contains($0) ? matches[$0] : nil } }
        let far = best.map { match in status.closeScore.map { !match.byName && match.score < $0 } ?? false } ?? false
        announce(count: items.count, far: far)
    }

    private func finishLoading() {
        guard !loaded, let handler else { return }
        loaded = true
        handler(.finishedInitialLoad)
    }

    private func announce(count: Int, far: Bool) {
        guard handler != nil else { return }
        center.post(name: Self.didList, object: self, userInfo: [Self.placeKey: place, Self.countKey: count, Self.farKey: far])
    }
}
