import AppKit
import ExplorerCore
import ExplorerSystem

/// What a sidebar shows, and how it hears that this changed.
///
/// The app's is `SidebarModel`, which follows Finder's own lists; tests feed fixtures. Every window's
/// sidebar, the places for column view (`SidebarPlaces`) and the tag colours (`FinderTagColors`) read the
/// same one.
public protocol SidebarContentProviding: AnyObject {
    /// Finder's sidebar as last read. No sections until the first read has finished.
    var snapshot: SidebarSnapshot { get }
    /// Finder's whole tag list in its own order, with the tags that are not shown in the sidebar. Empty
    /// until it has been read.
    var allTags: [SidebarTag] { get }
    /// Calls `handler` after `snapshot` or `allTags` changed, for as long as `owner` is alive.
    func observe(_ owner: AnyObject, handler: @escaping () -> Void)
}

/// The live sidebar contents: one `SidebarStore` shared by every window.
///
/// The store reports to a single listener and publishes only the tags Finder shows in its sidebar. This
/// object passes each new snapshot on to any number of listeners, reads Finder's whole tag list next to it
/// (for "All Tags…" and for the colours of tags that are not in the sidebar), and asks the store to compare
/// its lists' change counters whenever Explorer becomes the active app.
public final class SidebarModel: SidebarContentProviding {
    /// Finder's sidebar as the store last read it.
    public private(set) var snapshot: SidebarSnapshot
    /// Finder's whole tag list as last read; empty until the first read has finished.
    public private(set) var allTags: [SidebarTag] = []

    private let store: SidebarStore
    private let activation: NotificationCenter
    private let readTags: @Sendable ([String]) -> [SidebarTag]
    private let standardLabels: () -> [String]
    private var observers: [(owner: () -> AnyObject?, handler: () -> Void)] = []
    private var activationObserver: (any NSObjectProtocol)?
    private var isStarted = false
    private var tagReadRequested = false
    private var tagReadTask: Task<Void, Never>?
    /// How many times the tag list has been read; tests use it to see that something led to a read.
    private(set) var tagReadCount = 0

    /// Creates the model.
    ///
    /// - Parameters:
    ///   - store: Finder's sidebar (not yet started; `start()` starts it).
    ///   - activation: where `NSApplication.didBecomeActiveNotification` is posted.
    ///   - standardLabels: the system's names for the seven colour labels, by label number.
    ///   - readTags: reads Finder's whole tag list, given those names; called off the main thread.
    public init(store: SidebarStore, activation: NotificationCenter = .default,
                standardLabels: @escaping () -> [String] = { NSWorkspace.shared.fileLabels },
                readTags: @escaping @Sendable ([String]) -> [SidebarTag] = { labels in
                    SidebarTags.load(folder: SidebarTags.finderFolder, labels: labels)
                }) {
        self.store = store
        self.activation = activation
        self.standardLabels = standardLabels
        self.readTags = readTags
        snapshot = store.snapshot
    }

    isolated deinit {
        if let activationObserver {
            activation.removeObserver(activationObserver)
        }
    }

    /// Starts following Finder's lists: the first snapshot arrives through `observe`.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        store.onChange = { [weak self] snapshot in
            self?.storeChanged(snapshot)
        }
        activationObserver = activation.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                    queue: .main) { [weak self] _ in
            // Posted on the main thread, which is where this object lives.
            MainActor.assumeIsolated { self?.applicationDidBecomeActive() }
        }
        store.start()
        requestTagRead()
    }

    /// Calls `handler` after the snapshot or the tag list changed, for as long as `owner` is alive.
    public func observe(_ owner: AnyObject, handler: @escaping () -> Void) {
        observers.append((owner: { [weak owner] in owner }, handler: handler))
    }

    /// Explorer became the active app. Finder's lists may have changed while it was not looking (a change
    /// whose notification was missed): the store compares their change counters and reads again if they
    /// moved. The tag list is edited in Finder Settings, so it is read again as well.
    private func applicationDidBecomeActive() {
        store.applicationDidBecomeActive()
        requestTagRead()
    }

    private func storeChanged(_ snapshot: SidebarSnapshot) {
        self.snapshot = snapshot
        notifyObservers()
        // The store read the tag file for this snapshot; the hidden tags may have changed with it.
        requestTagRead()
    }

    private func notifyObservers() {
        observers.removeAll { $0.owner() == nil }
        for observer in observers {
            observer.handler()
        }
    }

    private func requestTagRead() {
        tagReadRequested = true
        guard tagReadTask == nil else { return }
        tagReadTask = Task { [weak self] in
            await self?.runTagReads()
        }
    }

    /// Reads until no further request came in while reading.
    private func runTagReads() async {
        while tagReadRequested {
            tagReadRequested = false
            let labels = standardLabels()
            let read = readTags
            let tags = await BackgroundWork.run { read(labels) }
            tagReadCount += 1
            if tags != allTags {
                allTags = tags
                notifyObservers()
            }
        }
        tagReadTask = nil
    }

    /// Waits until the tag list has been read as far as it was asked for. For tests.
    func waitForTags() async {
        while let task = tagReadTask {
            await task.value
        }
    }
}
