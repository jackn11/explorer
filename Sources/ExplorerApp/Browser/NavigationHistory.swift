import ExplorerCore
import Foundation

/// A tab's Back and Forward lists.
public nonisolated struct NavigationHistory: Equatable, Sendable {
    /// One place in the history, with what was selected there when the user left it (selected again on
    /// the way back).
    public struct Entry: Equatable, Sendable {
        public var location: Location
        public var selection: [URL]

        public init(location: Location, selection: [URL] = []) {
            self.location = location
            self.selection = selection
        }
    }

    /// How many places Back remembers.
    public static let limit = 100

    /// Oldest first; the last one is where Back goes.
    public private(set) var back: [Entry] = []
    public private(set) var current: Entry
    /// Nearest first; the first one is where Forward goes.
    public private(set) var forward: [Entry] = []

    public init(_ location: Location) {
        current = Entry(location: location)
    }

    /// A history put back together from its parts (a saved session). Lists longer than the limit lose
    /// their farthest entries.
    public init(back: [Entry], current: Entry, forward: [Entry]) {
        self.back = Array(back.suffix(Self.limit))
        self.current = current
        self.forward = Array(forward.prefix(Self.limit))
    }

    public var canGoBack: Bool { !back.isEmpty }
    public var canGoForward: Bool { !forward.isEmpty }

    /// The Back list as a history menu shows it: nearest first.
    public var backList: [Entry] { back.reversed() }
    /// The Forward list as a history menu shows it: nearest first.
    public var forwardList: [Entry] { forward }

    /// A new place: the one shown goes on the Back list and the Forward list is dropped. Visiting the
    /// place already shown changes nothing.
    public mutating func visit(_ location: Location) {
        guard location != current.location else { return }
        back.append(current)
        if back.count > Self.limit { back.removeFirst(back.count - Self.limit) }
        current = Entry(location: location)
        forward = []
    }

    /// Swaps the place shown without adding a step (a folder that moved; browsing that folds into one step).
    public mutating func replaceCurrent(_ location: Location) {
        current = Entry(location: location)
    }

    /// Takes back the last `visit`: the place before it is shown again and no step is left behind. Used
    /// when browsing that folds into one step comes back to the place it started from. Nil when there is
    /// nothing before the place shown.
    @discardableResult
    public mutating func retreat() -> Entry? {
        guard let previous = back.popLast() else { return nil }
        current = previous
        return current
    }

    /// Notes what is selected in the place shown, before leaving it.
    public mutating func rememberSelection(_ urls: [URL]) {
        current.selection = urls
    }

    @discardableResult
    public mutating func goBack() -> Entry? {
        guard let previous = back.popLast() else { return nil }
        forward.insert(current, at: 0)
        current = previous
        return current
    }

    @discardableResult
    public mutating func goForward() -> Entry? {
        guard !forward.isEmpty else { return nil }
        back.append(current)
        current = forward.removeFirst()
        return current
    }

    /// Several steps at once, as when a place is picked from a history menu: negative is back.
    /// Stops at the end of the list. Returns the place arrived at, or nil when nothing moved.
    @discardableResult
    public mutating func jump(by steps: Int) -> Entry? {
        var moved = false
        for _ in 0..<abs(steps) {
            guard (steps < 0 ? goBack() : goForward()) != nil else { break }
            moved = true
        }
        return moved ? current : nil
    }
}
