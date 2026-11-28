import ExplorerCore
import Foundation

/// The items of the Computer window (Go > Computer): the mounted volumes Finder shows, kept current.
///
/// The list of volumes comes from a `VolumeProviding` (the app's one `VolumeMonitor`); each volume's item
/// is read from disk off the main thread, like any other item.
@MainActor
public final class VolumesSource: ItemSource {
    private let volumes: any VolumeProviding
    private var handler: (@MainActor (ItemSourceEvent) -> Void)?
    private var token: VolumeChangeToken?
    /// The items delivered so far, by their URL.
    private var shown: [URL: FileItem] = [:]
    private var hasFinishedFirstLoad = false
    /// Raised for every reading, so one that was overtaken by a newer list is dropped.
    private var generation = 0

    public init(volumes: any VolumeProviding) {
        self.volumes = volumes
    }

    public func start(_ handler: @escaping @MainActor (ItemSourceEvent) -> Void) {
        guard self.handler == nil, token == nil else { return }
        self.handler = handler
        handler(.reset)
        token = volumes.addChangeHandler { [weak self] list in self?.show(list) }
        show(volumes.volumes)
    }

    public func stop() {
        handler = nil
        generation += 1
        if let token { volumes.removeChangeHandler(token) }
        token = nil
    }

    private func show(_ list: [Volume]) {
        generation += 1
        let asked = generation
        let urls = list.map(\.url)
        Task { [weak self] in
            let items = await Self.read(urls)
            guard let self, asked == self.generation, let handler = self.handler else { return }
            let now = Dictionary(items.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
            let removed = self.shown.keys.filter { now[$0] == nil }
            let added = items.filter { self.shown[$0.url] == nil }
            let updated = items.filter { item in self.shown[item.url].map { $0 != item } ?? false }
            self.shown = now
            if !removed.isEmpty { handler(.removed(removed)) }
            if !added.isEmpty { handler(.added(added)) }
            if !updated.isEmpty { handler(.updated(updated)) }
            if !self.hasFinishedFirstLoad {
                self.hasFinishedFirstLoad = true
                handler(.finishedInitialLoad)
            }
        }
    }

    /// Reads each volume's item away from the main thread. A volume that cannot be read is left out.
    @concurrent private nonisolated static func read(_ urls: [URL]) async -> [FileItem] {
        urls.compactMap { try? FileItemReader.read($0) }
    }
}
