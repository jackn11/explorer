import ExplorerCore
import Foundation

/// A source whose symbolic links say whether they lead to a folder (`FileItem.linksToFolder`): column view
/// browses into those, as Finder's does. The listing itself never follows a link: a link to a network share
/// that does not answer, or to an automounted place, would hold up the whole folder (found in review,
/// 2026-11-26). Instead each link the inner source delivers is looked at afterwards, one at a time, off the
/// main thread, and delivered again when it leads to a folder. Answers are kept for each link as it is
/// (same modification date), so a link delivered again keeps its answer at once.
@MainActor
final class LinkTargetSource: ItemSource {
    typealias Resolve = @Sendable (URL) async -> Bool

    private let inner: any ItemSource
    private let resolve: Resolve
    private var handler: (@MainActor (ItemSourceEvent) -> Void)?
    /// The links not looked at yet, oldest first, and each link's latest state.
    private var waiting: [URL] = []
    private var links: [URL: FileItem] = [:]
    /// What each link was found to lead to, for the link as it was then.
    private var answers: [URL: (modified: Date?, leadsToFolder: Bool)] = [:]
    private var isResolving = false
    private var generation = 0

    init(_ inner: any ItemSource, resolve: @escaping Resolve = { url in
        await BackgroundWork.run { FileItemReader.leadsToFolder(url) }
    }) {
        self.inner = inner
        self.resolve = resolve
    }

    func start(_ handler: @escaping @MainActor (ItemSourceEvent) -> Void) {
        forgetAll()
        self.handler = handler
        generation += 1
        let token = generation
        inner.start { [weak self] event in
            guard let self, self.generation == token else { return }
            self.take(event)
        }
    }

    func stop() {
        generation += 1
        handler = nil
        inner.stop()
        forgetAll()
    }

    private func forgetAll() {
        waiting = []
        links = [:]
        isResolving = false
    }

    private func take(_ event: ItemSourceEvent) {
        guard let handler else { return }
        switch event {
        case .reset:
            forgetAll()
            handler(.reset)
        case .added(let items):
            handler(.added(answered(items)))
            resolveNext()
        case .updated(let items):
            handler(.updated(answered(items)))
            resolveNext()
        case .removed(let urls):
            for url in urls { links[url] = nil }
            let gone = Set(urls)
            waiting.removeAll { gone.contains($0) }
            handler(.removed(urls))
        case .finishedInitialLoad, .failed, .relocated:
            handler(event)
        }
    }

    /// Fills in what is known of each link and notes the links still to be looked at.
    private func answered(_ items: [FileItem]) -> [FileItem] {
        items.map { item in
            guard item.isSymbolicLink else { return item }
            var item = item
            links[item.url] = item
            if let answer = answers[item.url], answer.modified == item.modified {
                item.linksToFolder = answer.leadsToFolder
            } else if !waiting.contains(item.url) {
                waiting.append(item.url)
            }
            return item
        }
    }

    /// Looks at the next link: one at a time, so a link that hangs holds up only the links after it.
    private func resolveNext() {
        guard !isResolving, !waiting.isEmpty else { return }
        let url = waiting.removeFirst()
        guard let asked = links[url] else {
            resolveNext()
            return
        }
        isResolving = true
        let token = generation
        let resolve = self.resolve
        Task { [weak self] in
            let leadsToFolder = await resolve(url)
            guard let self, token == self.generation else { return }
            self.isResolving = false
            self.answers[url] = (asked.modified, leadsToFolder)
            // The link as it is now (it may have been delivered again meanwhile), told where it leads.
            if var item = self.links[url], item.modified == asked.modified {
                if leadsToFolder, !item.linksToFolder {
                    item.linksToFolder = true
                    self.links[url] = item
                    self.handler?(.updated([item]))
                }
            } else if self.links[url] != nil, !self.waiting.contains(url) {
                self.waiting.append(url)
            }
            self.resolveNext()
        }
    }
}
