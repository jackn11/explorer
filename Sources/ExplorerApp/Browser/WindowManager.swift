import AppKit
import ExplorerCore
import ExplorerSystem

/// Makes the app's browser windows and tabs, keeps them until they close, and knows how they stand: which
/// tabs share a window and which window was used last. The session file is written from that.
public final class WindowManager {
    /// Set in `services.store` once the first launch (the explanation about Full Disk Access) has been
    /// dealt with. Until then new windows open on the home folder, which needs no permission.
    public static let firstLaunchKey = "HasFinishedFirstLaunch"

    public let services: AppServices
    public let places: SystemPlaces

    /// Told about every change to the windows and tabs, and asked for the record to write.
    public var session: SessionStore? {
        didSet { session?.snapshot = { [weak self] in self?.snapshot() ?? SessionSnapshot() } }
    }
    /// Called for every window that is made, before it is shown: the place to give it its menus
    /// (`contextMenuProvider`, `actionMenuProvider`) and other hooks.
    public var configureWindow: ((BrowserWindowController) -> Void)?
    /// Hears every place the user asked for in any window (for the Go menu's Recent Folders).
    public var onExplicitNavigation: ((Location) -> Void)?
    /// The folders opened last, newest first (what the address bar offers while its field is empty).
    public var recentFolders: () -> [URL] = { [] }
    /// Finder's "When performing a search" setting: where a search that starts in a folder looks.
    public var initialSearchScope: SearchScope = .thisMac

    /// The tabs of one window. AppKit moves tabs between windows without telling the app, so this is
    /// what the manager did, and AppKit's own tab group is asked when it knows better (see `arrangement`).
    private final class TabGroup {
        var tabs: [BrowserWindowController]
        var selected: BrowserWindowController?
        /// True once AppKit was seen to hold these windows as tabs of each other.
        var isHeldByAppKit = false

        init(_ first: BrowserWindowController) {
            tabs = [first]
            selected = first
        }
    }

    /// From the window used longest ago to the one used last.
    private var groups: [TabGroup] = []

    public init(services: AppServices, places: SystemPlaces = .system()) {
        self.services = services
        self.places = places
    }

    /// Every tab of every window: windows from back to front, the tabs of each in order.
    public var controllers: [BrowserWindowController] { groups.flatMap { $0.tabs } }

    /// The tab in front of the window used last.
    public var frontController: BrowserWindowController? {
        guard let group = groups.last else { return nil }
        return group.selected ?? group.tabs.last
    }

    /// Go > Recent Folders: opens the folder where the user is working. A folder dialog that has the
    /// keyboard (`keyWindow` is its window) goes there itself, as it does for the Go menu's other commands;
    /// else the tab in front of the window used last does; with no window, a new one opens.
    public func goToRecentFolder(_ url: URL, keyWindow: NSWindow?) {
        if let dialog = keyWindow?.windowController as? BrowserWindowController, dialog.isFolderDialog {
            dialog.open(.folder(url))
        } else if let front = frontController {
            front.open(.folder(url))
        } else {
            newWindow(at: .folder(url))
        }
    }

    /// What a new window or tab shows when no place is given: Finder's "New Finder windows show", or the
    /// home folder until the first launch has been dealt with.
    public var defaultLocation: Location {
        guard services.store.bool(forKey: Self.firstLaunchKey) else { return .folder(places.home) }
        return places.location(for: services.settings.current.newWindowTarget)
    }

    // MARK: Making windows and tabs

    private func makeController(at location: Location, selecting urls: [URL]) -> BrowserWindowController {
        let settings = services.settings.current
        let state = BrowserState(history: NavigationHistory(location), viewStyle: settings.viewStyle,
                                 sort: SortRule(key: .name, foldersFirst: settings.keepsFoldersOnTop),
                                 showsHidden: settings.showsHiddenFiles, selection: urls)
        return adopt(BrowserWindowController(services: services, state: state, places: places))
    }

    @discardableResult
    private func adopt(_ controller: BrowserWindowController) -> BrowserWindowController {
        controller.manager = self
        controller.onClose = { [weak self] closed in self?.didClose(closed) }
        controller.initialSearchScope = { [weak self] in self?.initialSearchScope ?? .thisMac }
        controller.onExplicitNavigation = { [weak self] location in self?.onExplicitNavigation?(location) }
        configureWindow?(controller)
        return controller
    }

    /// A new window: on `location`, or on what new windows show.
    @discardableResult
    public func newWindow(at location: Location? = nil, selecting urls: [URL] = []) -> BrowserWindowController {
        let controller = makeController(at: location ?? defaultLocation, selecting: urls)
        place(controller, asWindowWithFrame: nil)
        if let location { onExplicitNavigation?(location) }
        controller.content.focus()
        return controller
    }

    /// A new tab in the window of `existing`, right after it.
    @discardableResult
    public func newTab(in existing: BrowserWindowController, at location: Location? = nil, selecting urls: [URL] = []) -> BrowserWindowController {
        let controller = makeController(at: location ?? defaultLocation, selecting: urls)
        place(controller, asTabAfter: existing)
        if let location { onExplicitNavigation?(location) }
        controller.content.focus()
        return controller
    }

    private func place(_ controller: BrowserWindowController, asWindowWithFrame frame: CGRect?) {
        if let window = controller.window {
            if let frame {
                // A window saved on a display that is gone now comes back on one that is there.
                window.setFrame(WindowFrames.onScreen(frame, screens: services.windows.screenFrames), display: false)
            } else {
                // A new window is always the default size, whatever size the last one was left at (the
                // place the system remembers for the window is kept: its top left corner stays put).
                let size = BrowserWindowController.defaultWindowSize
                if window.frame.size != size {
                    window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - size.height, width: size.width, height: size.height),
                                    display: false)
                }
                if let last = frontController?.window {
                    // Each new window a little down and to the right of the last, as windows usually open.
                    window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: last.frame.minX, y: last.frame.maxY)))
                }
                // On a screen it does not fit on, or with its remembered place on a display that is gone,
                // it is made to fit on a screen that is there.
                window.setFrame(WindowFrames.onScreen(window.frame, screens: services.windows.screenFrames), display: false)
            }
            services.windows.show(window)
        }
        groups.append(TabGroup(controller))
        sessionChanged()
    }

    private func place(_ controller: BrowserWindowController, asTabAfter existing: BrowserWindowController) {
        guard let group = groups.first(where: { $0.tabs.contains { $0 === existing } }) else {
            place(controller, asWindowWithFrame: nil)
            return
        }
        if let window = controller.window, let host = existing.window {
            services.windows.addTab(window, to: host)
            if host.tabGroup?.windows.contains(window) == true { group.isHeldByAppKit = true }
        }
        let index = group.tabs.firstIndex { $0 === existing } ?? group.tabs.count - 1
        group.tabs.insert(controller, at: index + 1)
        group.selected = controller
        sessionChanged()
    }

    /// Opens what another app (or the Dock, or `open`) handed over: a folder in a new window, or in a tab
    /// of the window in front when "Open folders in tabs" is on; a file as its folder with the file
    /// selected. What each URL is gets read off the main thread; the returned task ends when all are open.
    @discardableResult
    public func open(_ urls: [URL]) -> Task<Void, Never> {
        Task { [weak self] in
            for url in urls {
                guard let self else { return }
                switch await self.places.kind(url) {
                case .folder:
                    self.openFolder(.folder(url), selecting: [])
                case .file:
                    self.openFolder(.folder(url.deletingLastPathComponent()), selecting: [url])
                case .missing:
                    self.services.feedback.errorSound()
                }
            }
        }
    }

    /// Shows items where they are, as "Show in Finder" does: the folder each is in, with the items of that
    /// folder selected (a folder too is selected in the folder it is in, not opened). Items in the same
    /// folder share a window. Items that are not there are left out; with none left, the alert sound.
    @discardableResult
    public func reveal(_ urls: [URL]) -> Task<Void, Never> {
        Task { [weak self] in
            guard let self else { return }
            var folders: [URL] = []
            var chosen: [String: [URL]] = [:]
            for url in urls {
                guard await self.places.kind(url) != .missing else { continue }
                // (A disk's own top folder has no folder around it: it is opened.)
                let isTop = url.standardizedFileURL.pathComponents.count <= 1
                let folder = isTop ? url : url.deletingLastPathComponent()
                let key = Location.key(folder)
                if chosen[key] == nil {
                    folders.append(folder)
                    chosen[key] = []
                }
                if !isTop { chosen[key]?.append(url) }
            }
            guard !folders.isEmpty else {
                self.services.feedback.errorSound()
                return
            }
            for folder in folders {
                self.openFolder(.folder(folder), selecting: chosen[Location.key(folder)] ?? [])
            }
        }
    }

    private func openFolder(_ location: Location, selecting urls: [URL]) {
        if services.settings.current.opensFoldersInTabs, let front = frontController {
            newTab(in: front, at: location, selecting: urls)
        } else {
            newWindow(at: location, selecting: urls)
        }
    }

    // MARK: What the windows report

    private func didClose(_ controller: BrowserWindowController) {
        guard let group = groups.first(where: { $0.tabs.contains { $0 === controller } }),
              let index = group.tabs.firstIndex(where: { $0 === controller }) else { return }
        group.tabs.remove(at: index)
        if group.tabs.isEmpty {
            groups.removeAll { $0 === group }
        } else if group.selected === controller {
            // The tab to the right comes forward, or the last one.
            group.selected = group.tabs[min(index, group.tabs.count - 1)]
        }
        sessionChanged()
    }

    /// A window got the keyboard: it is the window used last, and its tab the one in front.
    func didComeForward(_ controller: BrowserWindowController) {
        guard let group = groups.first(where: { $0.tabs.contains { $0 === controller } }) else { return }
        group.selected = controller
        if groups.last !== group {
            groups.removeAll { $0 === group }
            groups.append(group)
        }
        sessionChanged()
    }

    /// Something the session file records changed.
    func sessionChanged() {
        session?.noteChange()
    }

    // MARK: The session

    /// The windows and tabs as they stand, for the session file.
    public func snapshot() -> SessionSnapshot {
        var windows: [SessionSnapshot.Window] = []
        var recorded = Set<ObjectIdentifier>()
        for group in groups {
            for tab in group.tabs where !recorded.contains(ObjectIdentifier(tab)) {
                let (tabs, selected) = arrangement(of: tab, in: group)
                for member in tabs { recorded.insert(ObjectIdentifier(member)) }
                let front = selected ?? tabs.first
                windows.append(SessionSnapshot.Window(
                    tabs: tabs.map { $0.state.sessionTab },
                    selectedTab: front.flatMap { front in tabs.firstIndex { $0 === front } } ?? 0,
                    frame: front?.window.map { SessionSnapshot.Frame($0.frame) }))
            }
        }
        return SessionSnapshot(windows: windows)
    }

    /// The tabs that share a window with `tab`, in order, and the one in front. AppKit lets the user drag
    /// tabs out of a window, into another and into another order without telling the app, so its own tab
    /// group is the truth wherever windows really are tabs of each other; where they are not (a window by
    /// itself, or tabs that were never put on screen) it is what the manager did.
    private func arrangement(of tab: BrowserWindowController, in group: TabGroup) -> ([BrowserWindowController], BrowserWindowController?) {
        if let tabGroup = tab.window?.tabGroup, group.isHeldByAppKit || tabGroup.windows.count > 1 {
            let all = controllers
            let tabs = tabGroup.windows.compactMap { window in all.first { $0.window === window } }
            if !tabs.isEmpty {
                let selected = tabGroup.selectedWindow.flatMap { window in tabs.first { $0.window === window } }
                return (tabs, selected)
            }
        }
        return (group.tabs, group.selected)
    }

    /// Opens the windows and tabs of a saved session: the first tab of each window as a window, the others
    /// as its tabs, then the tab that was in front. A folder that is gone gives way to the nearest folder
    /// above it that is still there (looked up off the main thread, with nothing mounted). Returns whether
    /// any window was opened.
    @discardableResult
    public func restore(_ snapshot: SessionSnapshot) async -> Bool {
        var found: [[Location?]] = []
        for window in snapshot.windows {
            var locations: [Location?] = []
            for tab in window.tabs {
                if case .folder(let url)? = tab.place.location {
                    locations.append(await places.nearestExistingFolder(url).map { Location.folder($0) })
                } else {
                    locations.append(tab.place.location)
                }
            }
            found.append(locations)
        }
        var restoredAny = false
        for (window, locations) in zip(snapshot.windows, found) {
            var first: BrowserWindowController?
            var last: BrowserWindowController?
            var made: [BrowserWindowController?] = []
            for (tab, location) in zip(window.tabs, locations) {
                guard let location, let state = BrowserState(restoring: tab, at: location) else {
                    made.append(nil)
                    continue
                }
                let controller = adopt(BrowserWindowController(services: services, state: state, places: places))
                if let last {
                    place(controller, asTabAfter: last)
                } else {
                    place(controller, asWindowWithFrame: window.frame?.rect)
                    first = controller
                }
                last = controller
                made.append(controller)
            }
            guard let first else { continue }
            restoredAny = true
            let front = (made.indices.contains(window.selectedTab) ? made[window.selectedTab] : nil) ?? first
            if let frontWindow = front.window { services.windows.selectTab(frontWindow) }
            groups.first { $0.tabs.contains { $0 === front } }?.selected = front
            front.content.focus()
        }
        if restoredAny { sessionChanged() }
        return restoredAny
    }
}
