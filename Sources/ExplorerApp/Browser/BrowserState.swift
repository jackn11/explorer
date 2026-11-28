import ExplorerCore
import Foundation

/// What one tab shows and how: the place, the Back and Forward lists, the view style, the sort, whether
/// hidden files show, and what the file view last reported as selected.
///
/// It has no views. The window controller changes it and listens to it; the session file is written from
/// it. Every change of place goes through `go(to:selecting:as:)`, which is where Finder's history rules
/// live.
public final class BrowserState {
    /// The ways the place shown can change.
    public nonisolated enum Move: Sendable, Equatable {
        /// The user asked for the place (a double-click, Command-Down, the address bar, the sidebar, a Go
        /// command): one step is added to the history.
        case explicit
        /// The file view moved through folders by itself, as column view does when a folder is selected.
        /// Moves that follow each other within `foldInterval` are one step; after a pause the next one
        /// starts a new step.
        case browsed
        /// Back and Forward: the place is one that is already in the history. Nothing is added.
        case history
        /// The folder shown was renamed or moved, or the place is the same one under another address:
        /// the current entry is replaced.
        case relocated
    }

    /// What observers are told.
    public nonisolated enum Change: Sendable, Equatable {
        /// The place changed. `selecting` is what should be selected there: what was asked for, or what
        /// was selected when the user left a place Back or Forward returns to.
        case location(Move, selecting: [URL])
        case viewStyle
        case sort
        /// What the items are grouped by (Finder's Use Groups and Group By).
        case group
        case hiddenFiles
        case selection
    }

    /// Browsing moves closer together than this (seconds) are one history step.
    public static let foldInterval: TimeInterval = 1

    public private(set) var history: NavigationHistory
    public private(set) var viewStyle: ViewStyle
    /// The order of every place but Recents.
    public private(set) var placeSort: SortRule
    /// Recents has an order of its own, as in Finder: by the date each file was last opened, newest first,
    /// until the user picks another one there.
    public private(set) var recentsSort: SortRule
    /// The order of the place shown.
    public var sort: SortRule { usesRecentsSort ? recentsSort : placeSort }
    /// Recents has an order of its own in list and icon view (newest opened first). In column view Finder
    /// lists it by name like any other place (seen side by side, 2026-11-25).
    private var usesRecentsSort: Bool { location == .recents && viewStyle != .column }
    /// Finder's order for Recents.
    public nonisolated static let defaultRecentsSort = SortRule(key: .dateLastOpened, ascending: false, foldersFirst: false)
    public private(set) var showsHidden: Bool
    /// What the items are grouped by: Finder's View > Use Groups and Group By. `.none`: no groups.
    public private(set) var group: GroupKey = .none
    /// What Use Groups groups by when it is switched on: the key last used, Finder's Kind at first.
    public private(set) var lastGroup: GroupKey = .kind
    /// The selection the file view last reported, in the order the view shows it.
    public private(set) var selection: [URL]

    private let now: () -> TimeInterval
    /// When the last browsing move happened; nil when the last move was of another kind.
    private var lastBrowse: TimeInterval?
    private var observers: [(Change) -> Void] = []

    /// The place shown.
    public var location: Location { history.current.location }
    public var canGoBack: Bool { history.canGoBack }
    public var canGoForward: Bool { history.canGoForward }

    /// - Parameter now: the clock browsing moves are timed with, in seconds. Tests pass their own so that
    ///   they do not have to wait.
    public init(history: NavigationHistory, viewStyle: ViewStyle, sort: SortRule = SortRule(),
                recentsSort: SortRule = BrowserState.defaultRecentsSort, showsHidden: Bool = false,
                selection: [URL] = [], now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.history = history
        self.viewStyle = viewStyle
        placeSort = sort
        self.recentsSort = recentsSort
        self.showsHidden = showsHidden
        self.selection = selection
        self.now = now
    }

    public convenience init(location: Location, viewStyle: ViewStyle, sort: SortRule = SortRule(), showsHidden: Bool = false,
                            now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.init(history: NavigationHistory(location), viewStyle: viewStyle, sort: sort, showsHidden: showsHidden, now: now)
    }

    /// Calls `observer` after every change, for as long as this state lives.
    public func observe(_ observer: @escaping (Change) -> Void) {
        observers.append(observer)
    }

    private func notify(_ change: Change) {
        for observer in observers { observer(change) }
    }

    // MARK: The place

    /// Changes the place shown. Returns false, and tells nobody, when nothing changed: the place is the one
    /// already shown, or (for `.history`) it is not in the history.
    @discardableResult
    public func go(to location: Location, selecting urls: [URL] = [], as move: Move) -> Bool {
        var selecting = urls
        switch move {
        case .explicit:
            guard location != self.location else { return false }
            history.rememberSelection(selection)
            history.visit(location)
            lastBrowse = nil
        case .browsed:
            guard location != self.location else { return false }
            let time = now()
            if let last = lastBrowse, time - last < Self.foldInterval {
                if history.back.last?.location == location {
                    // Back where the browsing started: no step is left behind, and the next move
                    // starts a step of its own.
                    history.retreat()
                    lastBrowse = nil
                } else {
                    history.replaceCurrent(location)
                    lastBrowse = time
                }
            } else {
                history.rememberSelection(selection)
                history.visit(location)
                lastBrowse = time
            }
        case .history:
            guard let steps = stepsToNearest(location) else { return false }
            history.rememberSelection(selection)
            guard let entry = history.jump(by: steps) else { return false }
            if selecting.isEmpty { selecting = entry.selection }
            lastBrowse = nil
        case .relocated:
            guard location != self.location else { return false }
            history.replaceCurrent(location)
        }
        selection = []
        notify(.location(move, selecting: selecting))
        return true
    }

    /// Back (negative) or Forward (positive) by a number of steps, as when a place is picked from a history
    /// menu. Stops at the end of the list. Returns false when there was nowhere to go.
    @discardableResult
    public func jump(by steps: Int) -> Bool {
        guard steps != 0 else { return false }
        history.rememberSelection(selection)
        guard let entry = history.jump(by: steps) else { return false }
        lastBrowse = nil
        selection = []
        notify(.location(.history, selecting: entry.selection))
        return true
    }

    @discardableResult public func goBack() -> Bool { jump(by: -1) }
    @discardableResult public func goForward() -> Bool { jump(by: 1) }

    /// How far the nearest history entry for a place is: negative in the Back list, positive in the Forward
    /// list (Back wins a tie). Nil when the place is in neither.
    private func stepsToNearest(_ location: Location) -> Int? {
        let back = history.backList.firstIndex { $0.location == location }
        let forward = history.forwardList.firstIndex { $0.location == location }
        switch (back, forward) {
        case (let back?, let forward?): return back <= forward ? -(back + 1) : forward + 1
        case (let back?, nil): return -(back + 1)
        case (nil, let forward?): return forward + 1
        case (nil, nil): return nil
        }
    }

    // MARK: How it is shown

    public func setViewStyle(_ style: ViewStyle) {
        guard style != viewStyle else { return }
        viewStyle = style
        notify(.viewStyle)
    }

    /// Changes the order of the place shown: Recents' own order while Recents is shown, otherwise the
    /// order of every other place.
    public func setSort(_ rule: SortRule) {
        guard rule != sort else { return }
        if usesRecentsSort {
            recentsSort = rule
        } else {
            placeSort = rule
        }
        notify(.sort)
    }

    /// Finder's "Keep folders on top" setting changed: it applies to the order of ordinary places, whichever
    /// place is shown.
    public func setFoldersFirst(_ foldersFirst: Bool) {
        guard placeSort.foldersFirst != foldersFirst else { return }
        placeSort.foldersFirst = foldersFirst
        // (Recents in column view is listed in this order too.)
        if !usesRecentsSort { notify(.sort) }
    }

    /// What choosing a key from Sort By does: another key sorts by it in the direction Finder starts that
    /// key with; the key already in use flips the direction.
    public func chooseSort(by key: SortKey) {
        if key == sort.key {
            setSort(SortRule(key: key, ascending: !sort.ascending, foldersFirst: sort.foldersFirst))
        } else {
            setSort(SortRule(key: key, foldersFirst: sort.foldersFirst))
        }
    }

    /// Groups the items by `key` (`.none` takes the groups away). Grouping by name is Finder's plain list
    /// in the order of the names: the sort becomes by name with it.
    public func setGroup(_ key: GroupKey) {
        guard key != group else { return }
        group = key
        if key != .none { lastGroup = key }
        notify(.group)
        if key == .name, sort.key != .name { setSort(SortRule(key: .name, foldersFirst: sort.foldersFirst)) }
    }

    /// View > Use Groups: on, by the key last used; off again.
    public func toggleGroups() {
        setGroup(group == .none ? lastGroup : .none)
    }

    public func setShowsHidden(_ shows: Bool) {
        guard shows != showsHidden else { return }
        showsHidden = shows
        notify(.hiddenFiles)
    }

    /// The file view reported a new selection.
    public func noteSelection(_ urls: [URL]) {
        guard urls != selection else { return }
        selection = urls
        notify(.selection)
    }
}
