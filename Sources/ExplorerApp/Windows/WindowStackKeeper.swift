import AppKit
import ExplorerCore

/// Keeps Explorer's other windows where they were when a launch from Spotlight opens a new one.
///
/// macOS raises every window of an app that Spotlight (or anything but a click on one of its windows) makes
/// the active app, before the app hears of it, so the raise cannot be refused. What Explorer does is put
/// the windows back: while it is in the background it notes every half second which window stands just
/// above each of its own; when a launch has opened a new window, each of the others goes back just below the
/// window that stood above it, front to back, so they end where they were. Windows on other desktops are
/// not on screen and are left as they are.
final class WindowStackKeeper: NSObject {
    private let windows: any WindowPresenting
    /// The windows on screen as they were last seen while Explorer was in the background, front to back.
    private(set) var record: [StackedWindow] = []
    /// When Explorer last became the active app, by the clock that stands still while the Mac sleeps.
    private(set) var becameActiveAt: TimeInterval?
    private var timer: Timer?
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Whether Explorer is the active app (the order is noted only while it is not).
    var isActive: () -> Bool = { NSApp.isActive }
    /// How soon after Explorer became active a new window counts as the launch that made it active.
    static let launchWindow: TimeInterval = 3

    init(windows: any WindowPresenting) {
        self.windows = windows
    }

    /// Notes the order every half second, from launch on, whenever Explorer is not the active app. (It
    /// first started only when Explorer went to the background, and a copy started in the background, as
    /// an install starts it, had never noted anything when Spotlight brought it forward: 2026-11-27.)
    func start() {
        guard timer == nil else { return }
        let made = Timer(timeInterval: 0.5, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        made.tolerance = 0.1
        RunLoop.main.add(made, forMode: .common)
        timer = made
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Explorer went to the background: the order is noted at once.
    func appResignedActive() {
        note()
    }

    /// Explorer is becoming the active app: what was noted last is how things stood before.
    func appWillBecomeActive() {
        becameActiveAt = now()
    }

    @objc private func tick() {
        if !isActive() { note() }
    }

    /// For tests: how things stood.
    func replaceRecord(_ stack: [StackedWindow]) { record = stack }

    func note() {
        let stack = windows.windowStack
        // All of Explorer's windows standing in front of every other: the raise that comes with becoming
        // active has already happened (the half-second note fell between the raise and the news of it),
        // or the app in front has no window here. Either way the last note says more.
        guard !Self.isRaised(stack) || record.isEmpty else { return }
        record = stack
    }

    static func isRaised(_ stack: [StackedWindow]) -> Bool {
        let ours = stack.filter(\.isExplorer).count
        return ours > 0 && stack.count > ours && stack.prefix(ours).allSatisfy(\.isExplorer)
    }

    /// A launch's new window that came before Explorer became the active app, and until when the
    /// activation that goes with it is waited for.
    private var waiting: (window: Int, until: TimeInterval)?

    /// After a launch opened `window`: the others go back where they were. Only right after the launch
    /// made Explorer active: a window opened while Explorer was already in front leaves the others alone.
    /// The request for the window can come before Explorer becomes active, and the raise with it after
    /// (2026-11-27: the log said "became active too long ago", nothing was put back, and the window that
    /// had stood behind another app's came forward); then the others go back once Explorer has become
    /// active, if that is within `launchWindow`. Done at once and once more a moment later, in case the
    /// system was still bringing windows forward.
    func putBack(except window: NSWindow) {
        guard !record.isEmpty else {
            Log.app.info("windows left where they are after a launch: nothing noted")
            return
        }
        if !isActive() {
            waiting = (window.windowNumber, now() + Self.launchWindow)
            Log.app.info("a launch's window came before Explorer became active; the others go back once it has")
            return
        }
        guard let at = becameActiveAt, now() - at < Self.launchWindow else {
            let why = becameActiveAt == nil ? "never became active" : "became active too long ago"
            Log.app.info("windows left where they are after a launch: \(why, privacy: .public)")
            return
        }
        putBackSoon(except: window.windowNumber)
    }

    /// Explorer has become the active app (the system has raised its windows): a launch's window that came
    /// first sends the others back now.
    func appDidBecomeActive() {
        guard let waiting else { return }
        self.waiting = nil
        guard now() < waiting.until else {
            Log.app.info("windows left where they are after a launch: became active too late after it")
            return
        }
        putBackSoon(except: waiting.window)
    }

    private func putBackSoon(except kept: Int) {
        apply(except: kept)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.apply(except: kept)
        }
    }

    /// How the windows were last put back: just below the windows they stood behind, or (when the system
    /// would not order them against another app's window) behind every window.
    enum Outcome: Equatable { case nothingToDo, inPlace, atTheBack }
    private(set) var lastOutcome: Outcome = .nothingToDo

    @discardableResult
    func apply(except kept: Int) -> Outcome {
        let moves = Self.moves(record: record, now: windows.windowStack, keeping: kept)
        guard !moves.isEmpty else {
            lastOutcome = .nothingToDo
            Log.app.info("no window to put back after a launch (\(self.record.filter(\.isExplorer).count, privacy: .public) of Explorer's were noted)")
            return lastOutcome
        }
        for move in moves {
            guard let window = NSApp.window(withWindowNumber: move.window) else { continue }
            windows.order(window, below: move.below)
        }
        // Each one now behind the window it was to go behind? The window server may refuse to order a
        // window against another app's (seen in a test process, 2026-11-27): then all of them go behind
        // every window, the front one first, so they keep their order among themselves.
        // Right behind it, that is: "somewhere behind it" is also true of a window already at the back.
        let after = windows.windowStack.map(\.number)
        let inPlace = moves.allSatisfy { move in
            guard let window = after.firstIndex(of: move.window), let above = after.firstIndex(of: move.below) else { return true }
            return window == above + 1
        }
        if inPlace {
            lastOutcome = .inPlace
        } else {
            for move in moves {
                NSApp.window(withWindowNumber: move.window).map { windows.orderBack($0) }
            }
            lastOutcome = .atTheBack
        }
        Log.app.info("put \(moves.count, privacy: .public) windows back after a launch: \(self.lastOutcome == .inPlace ? "where they were" : "behind every window", privacy: .public)")
        return lastOutcome
    }

    /// Which of Explorer's windows go just below which window to stand as they did in `record`: front to
    /// back, each below the nearest window that stood above it and is still on screen. The new window
    /// (`keeping`), windows that are gone, and a window that stood in front of all the others stay put.
    static func moves(record: [StackedWindow], now: [StackedWindow], keeping kept: Int) -> [(window: Int, below: Int)] {
        let present = Set(now.map(\.number))
        var moves: [(window: Int, below: Int)] = []
        for (place, entry) in record.enumerated() where entry.isExplorer && entry.number != kept && present.contains(entry.number) {
            guard let above = record[..<place].last(where: { present.contains($0.number) && $0.number != kept }) else { continue }
            moves.append((entry.number, above.number))
        }
        return moves
    }
}
