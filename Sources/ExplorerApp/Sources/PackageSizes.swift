import ExplorerCore
import Foundation
import os

/// The sizes of packages (applications and other bundles that show as one item).
///
/// A folder has no size of its own, and a package is a folder. Finder's Size column shows one for a package
/// all the same: the sizes of the files in it, added up (checked against a Finder window on 2026-11-25:
/// Calculator's files add up to 4,954,666 bytes and Finder shows 5 MB; they take 2.3 MB on disk). Adding
/// them up reads the whole package, so it is done off the main thread, once per package and state of it.
nonisolated final class PackageSizes: Sendable {
    private struct Entry {
        var modified: Date?
        var size: Int64
    }

    private let known = OSAllocatedUnfairLock<[String: Entry]>(initialState: [:])

    /// The sizes worked out so far, for every window and the preview alike.
    static let shared = PackageSizes()

    /// The size worked out before for the package as it is now (same modification date), or nil.
    func remembered(for item: FileItem) -> Int64? {
        known.withLock { entries in
            guard let entry = entries[item.url.path], entry.modified == item.modified else { return nil }
            return entry.size
        }
    }

    func remember(_ size: Int64, for item: FileItem) {
        known.withLock { $0[item.url.path] = Entry(modified: item.modified, size: size) }
    }

    /// Adds up the sizes of the files in a package. Reads the disk: call it off the main thread. Nil when
    /// the package cannot be read at all, or when `stop` says to stop (it is asked between files; on a
    /// thread of a dispatch queue `Task.isCancelled` is always false, so work run there passes its own).
    static func measure(_ url: URL, stop: () -> Bool = { Task.isCancelled }) -> Int64? {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileSizeKey, .fileSizeKey, .linkCountKey, .fileResourceIdentifierKey]
        guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else {
            return nil
        }
        var total: Int64 = 0
        // A file that has several names in the package (hard links) is one file and counts once, as in
        // Finder, where an application with such links shows the smaller figure.
        let seen = NSMutableSet()
        for case let file as URL in files {
            if stop() { return nil }
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            if (values.linkCount ?? 1) > 1, let identity = values.fileResourceIdentifier {
                if seen.contains(identity) { continue }
                seen.add(identity)
            }
            total += Int64(values.totalFileSize ?? values.fileSize ?? 0)
        }
        return total
    }
}

/// A source whose packages get their sizes: each package it delivers without one is measured, a few at a
/// time, off the main thread, and delivered again with its size (an update like any other, so a list sorted
/// by size puts it in its place). A size that was worked out before is filled in at once.
@MainActor
final class PackageSizingSource: ItemSource {
    typealias Measure = @Sendable (URL) async -> Int64?

    private let inner: any ItemSource
    private let sizes: PackageSizes
    private let measure: Measure
    private var handler: (@MainActor (ItemSourceEvent) -> Void)?
    /// The packages delivered without a size and not measured yet, oldest first, and each one's latest state.
    private var waiting: [URL] = []
    private var packages: [URL: FileItem] = [:]
    /// How many packages are being measured right now.
    private var measuring = 0
    private var generation = 0
    /// Finder's "Calculate all sizes" (a list view's option): plain folders get a size too, the sizes of
    /// everything in them added up. Off unless `setSizesFolders` says otherwise.
    private(set) var sizesFolders = false
    /// The plain folders delivered so far, each as the folder's listing last gave it (without a size), and
    /// the size last worked out for each (shown again at once while it is being worked out anew).
    private var folders: [URL: FileItem] = [:]
    private var folderSizes: [URL: Int64] = [:]

    init(_ inner: any ItemSource, sizes: PackageSizes, measure: @escaping Measure = { url in PackageSizes.measure(url) }) {
        self.inner = inner
        self.sizes = sizes
        self.measure = measure
    }

    func start(_ handler: @escaping @MainActor (ItemSourceEvent) -> Void) {
        // The folder's own listing is started once and never stopped first: a listing that was stopped
        // does not start again (every folder came up empty when this called `stop()` here, 2026-11-25).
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
        packages = [:]
        folders = [:]
        folderSizes = [:]
    }

    /// Switches the sizes of plain folders on or off. On: every folder already delivered is measured and
    /// delivered again with its size. Off: the ones that had a size are delivered again without one, and
    /// nothing more is measured for folders.
    func setSizesFolders(_ on: Bool) {
        guard on != sizesFolders else { return }
        sizesFolders = on
        guard let handler else { return }
        if on {
            for (url, item) in folders where packages[url] == nil {
                packages[url] = item
                if !waiting.contains(url) { waiting.append(url) }
            }
            measureNext()
        } else {
            waiting.removeAll { folders[$0] != nil }
            for url in folders.keys { packages[url] = nil }
            let shown = folderSizes.keys.compactMap { folders[$0] }
            folderSizes = [:]
            if !shown.isEmpty { handler(.updated(shown)) }
        }
    }

    private func take(_ event: ItemSourceEvent) {
        guard let handler else { return }
        switch event {
        case .reset:
            forgetAll()
            handler(.reset)
        case .added(let items):
            handler(.added(sized(items)))
            measureNext()
        case .updated(let items):
            handler(.updated(sized(items)))
            measureNext()
        case .removed(let urls):
            for url in urls {
                packages[url] = nil
                folders[url] = nil
                folderSizes[url] = nil
            }
            let gone = Set(urls)
            waiting.removeAll { gone.contains($0) }
            handler(.removed(urls))
        case .finishedInitialLoad, .failed, .relocated:
            handler(event)
        }
    }

    /// Fills in the sizes already known and notes the packages still to be measured.
    private func sized(_ items: [FileItem]) -> [FileItem] {
        items.map { item in
            // A plain folder: noted, and measured when all sizes are asked for. (Its size is not kept
            // between listings as a package's is: what is deep inside can change without the folder's
            // own date changing.)
            if item.isDirectory, !item.isPackage, item.size == nil {
                folders[item.url] = item
                guard sizesFolders else { return item }
                packages[item.url] = item
                if !waiting.contains(item.url) { waiting.append(item.url) }
                var item = item
                item.size = folderSizes[item.url]
                return item
            }
            guard item.isPackage, item.size == nil else { return item }
            var item = item
            packages[item.url] = item
            if let size = sizes.remembered(for: item) {
                item.size = size
            } else if !waiting.contains(item.url) {
                waiting.append(item.url)
            }
            return item
        }
    }

    /// How many packages are measured at the same time. One very large application then holds up one
    /// place of three, not every size after it (Xcode has 130,000 files; with one at a time the
    /// applications listed after it showed no size for many seconds; seen in the app, 2026-11-25).
    private static let width = 3

    private func measureNext() {
        while measuring < Self.width, !waiting.isEmpty {
            let url = waiting.removeFirst()
            guard let asked = packages[url] else { continue }
            measuring += 1
            let token = generation
            let measure = self.measure
            let sizes = self.sizes
            Task { [weak self] in
                let size = await Task.detached(priority: .utility) { await measure(url) }.value
                // The size holds for the package as it was when asked about, whoever still wants it: a
                // listing that was stopped meanwhile (the view was changed) does not make it be read again.
                if let size, asked.isPackage { sizes.remember(size, for: asked) }
                guard let self else { return }
                self.measuring -= 1
                if token == self.generation, let size {
                    // The package as it is now (it may have been delivered again meanwhile), with its size.
                    if var item = self.packages[url], item.modified == asked.modified {
                        item.size = size
                        if self.folders[url] != nil { self.folderSizes[url] = size }
                        self.handler?(.updated([item]))
                    } else if self.packages[url] != nil, !self.waiting.contains(url) {
                        self.waiting.append(url)
                    }
                }
                self.measureNext()
            }
        }
    }
}
