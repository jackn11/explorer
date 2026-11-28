import AppKit
import ExplorerApp
import Foundation

/// Stands in for the file view in a test window: it holds the keyboard, so that a window with a text field
/// in it does not start out editing that field (AppKit gives the keyboard to the first view that takes it).
final class KeyboardHolder: NSView {
    override var acceptsFirstResponder: Bool { true }
}

/// Shows the app's real windows where the user can never see them, for tests.
///
/// Rules this file enforces:
///  - The test process is an accessory app (no Dock icon) and is never activated, so keyboard focus stays
///    where it is. Keys are typed by sending events straight to the window.
///  - A window goes up fully transparent and ignoring the mouse. Only after the window server confirms it
///    is outside every display, or behind an opaque wallpaper window that covers it, is it made opaque.
///  - `checkNothingVisible()` fails a test if any window of this process could be seen.
enum HiddenWindows {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    struct ServerWindow {
        let id: Int
        let pid: pid_t
        let owner: String
        let layer: Int
        let bounds: CGRect
    }

    /// The wallpaper window found opaque over the main display: (window id, display bounds it was checked for).
    private static var verifiedCover: (id: Int, layer: Int, bounds: CGRect)?
    private static var shown: [NSWindow] = []
    private static var watchdog: Timer?
    /// What the watchdog saw, if a window of this process was ever where it could be seen.
    private static var breach: String?

    /// Pictures are taken only when asked for (scripts/uitest.sh sets EXPLORER_SNAPSHOT_DIR): they need a
    /// window on a display, behind the wallpaper, and standing test runs keep everything off the displays.
    nonisolated static var picturesRequested: Bool {
        !(ProcessInfo.processInfo.environment["EXPLORER_SNAPSHOT_DIR"] ?? "").isEmpty
    }

    /// Pictures also need a display that is on and a session that is not locked: with the screen locked the
    /// wallpaper cannot be checked, so nothing is put on a display at all.
    nonisolated static var picturesPossible: Bool {
        guard picturesRequested else { return false }
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let locked = (session?["CGSSessionScreenIsLocked"] as? Bool) ?? false
        return count > 0 && !locked
    }

    // MARK: Showing

    static func show(_ window: any HiddenPlaceable, _ placement: HiddenPlacement, size: NSSize? = nil) throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .accessory { app.setActivationPolicy(.accessory) }
        startWatchdog()
        let size = size ?? window.frame.size
        var level = NSWindow.Level.normal
        let frame: NSRect
        switch placement {
        case .offDisplay:
            let union = NSScreen.screens.reduce(NSRect.null) { $0.union($1.frame) }
            frame = NSRect(x: union.minX - 6000, y: union.minY - 6000, width: size.width, height: size.height)
        case .belowDesktop:
            guard let main = NSScreen.screens.first else { throw Failure(description: "no screen") }
            // Below every numbered layer that spans the main display; which of those windows is the opaque
            // wallpaper is decided from the real stacking order once the window is up (see `check`).
            let mainBounds = CGDisplayBounds(CGMainDisplayID())
            guard let lowest = serverWindows().filter({ $0.layer < 0 && $0.bounds.contains(mainBounds) }).map(\.layer).min() else {
                throw Failure(description: "no full-display window below the normal level")
            }
            level = NSWindow.Level(rawValue: lowest - 3)
            let w = min(size.width, main.frame.width - 80), h = min(size.height, main.frame.height - 80)
            frame = NSRect(x: main.frame.minX + 40, y: main.frame.maxY - 40 - h, width: w, height: h)
        }
        window.hiddenPlacement = placement
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.level = level
        window.collectionBehavior = [.transient, .ignoresCycle]
        window.isExcludedFromWindowsMenu = true
        window.isRestorable = false
        window.setFrame(frame, display: false)
        window.orderFrontRegardless()
        shown.append(window)
        do {
            // The window server may take a moment to report the new place, more so while other test runs
            // keep the Mac busy. Until it does, the window stays fully transparent and deaf to the mouse,
            // so waiting costs nothing; only a place that is still wrong after three seconds is refused.
            pump(0.3)
            var waited = 0.3
            while true {
                do {
                    try check(window, placement)
                    break
                } catch {
                    guard waited < 3 else { throw error }
                    // A window that is not where it was put is put there again (a panel that had been
                    // centred came up in the middle of the display on 2026-11-25; it was transparent, as
                    // every window is at this point, and was taken down). Still transparent meanwhile.
                    if window.frame != frame { window.setFrame(frame, display: false) }
                    pump(0.1)
                    waited += 0.1
                }
            }
            // What must never happen is this process coming to the front. Another app coming to the front
            // meanwhile is the user switching apps, which is none of the test's business.
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            guard !app.isActive, front != ProcessInfo.processInfo.processIdentifier else {
                throw Failure(description: "showing the window brought the test process to the front")
            }
        } catch {
            window.orderOut(nil)
            throw error
        }
        window.alphaValue = 1
        if placement == .offDisplay { window.ignoresMouseEvents = false }
    }

    /// Fails unless the window is where its placement says, as the window server sees it.
    private static func check(_ window: NSWindow, _ placement: HiddenPlacement) throws {
        let all = serverWindows()
        guard let index = all.firstIndex(where: { $0.id == window.windowNumber }) else {
            throw Failure(description: "the window server does not know the window")
        }
        let me = all[index]
        switch placement {
        case .offDisplay:
            if displays().contains(where: { $0.intersects(me.bounds) }) {
                throw Failure(description: "the window touches a display: \(me.bounds)")
            }
        case .belowDesktop:
            guard try isBehindWallpaper(index, in: all) else {
                let below = all.enumerated().filter { $0.element.layer < 0 }
                    .map { "#\($0.offset) \($0.element.owner) layer \($0.element.layer) \(Int($0.element.bounds.width))x\(Int($0.element.bounds.height))" }
                throw Failure(description: "the window is not behind the wallpaper (window #\(index) layer \(me.layer), bounds \(me.bounds); below-normal windows front to back: \(below))")
            }
        }
    }

    /// True when a window in front of `all[index]` in the real stacking order (the list is front to back;
    /// layer numbers alone are not: the window server keeps a backstop window behind everything whatever its
    /// number) covers it with a fully opaque picture. Each candidate is captured on its own and its pixels are
    /// checked, because the window server's alpha value is not enough (Finder's desktop-icon window reports
    /// 1.0 and is see-through). The window found opaque is remembered, so later checks cost nothing.
    private static func isBehindWallpaper(_ index: Int, in all: [ServerWindow]) throws -> Bool {
        let me = all[index]
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        if let cover = verifiedCover, cover.bounds == mainBounds,
           let coverIndex = all.firstIndex(where: { $0.id == cover.id }) {
            return coverIndex < index && all[coverIndex].bounds.contains(me.bounds)
        }
        for candidate in all[..<index].reversed() where candidate.layer < 0 && candidate.bounds.contains(mainBounds) {
            // A window that cannot be captured (some system windows cannot) is not proof of anything: skip it.
            guard let png = try? capturePNG(windowID: candidate.id), let rep = NSBitmapImageRep(data: png) else { continue }
            if isOpaque(rep) {
                verifiedCover = (id: candidate.id, layer: candidate.layer, bounds: mainBounds)
                return candidate.bounds.contains(me.bounds)
            }
        }
        return false
    }

    /// Fails if any window of this process that is ordered in could be seen: every one must be off all
    /// displays, or behind the wallpaper. Call it after anything that can open another window (a pop-up, a
    /// sheet, a menu). On failure every window is taken down first.
    static func checkNothingVisible() throws {
        if let seen = visibleWindow() {
            closeAll()
            throw Failure(description: "a window of the test process was visible: \(seen)")
        }
    }

    static func closeAll() {
        for window in NSApplication.shared.windows { window.orderOut(nil) }
        for window in shown { window.close() }
        shown = []
        pump(0.05)
    }

    /// The first window of this process that could be seen right now, if any.
    private static func visibleWindow() -> String? {
        let pid = ProcessInfo.processInfo.processIdentifier
        let all = serverWindows()
        let screens = displays()
        for (index, w) in all.enumerated() where w.pid == pid {
            let offDisplay = !screens.contains { $0.intersects(w.bounds) }
            var behindWallpaper = false
            if let cover = verifiedCover, let coverIndex = all.firstIndex(where: { $0.id == cover.id }) {
                behindWallpaper = coverIndex < index && all[coverIndex].bounds.contains(w.bounds)
            }
            if !offDisplay && !behindWallpaper { return "layer \(w.layer), bounds \(w.bounds)" }
        }
        return nil
    }

    /// Ten times a second while tests run, and at once when the displays or the desktop change: if a window
    /// of this process is where it could be seen, everything is taken down and the test fails.
    private static func startWatchdog() {
        guard watchdog == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { watch() }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { watch() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { watch() }
        }
    }

    private static func watch() {
        // A window that is still transparent (being placed) cannot be seen.
        guard NSApplication.shared.windows.contains(where: { $0.isVisible && $0.alphaValue > 0 }) else { return }
        if let seen = visibleWindow() {
            for window in NSApplication.shared.windows {
                window.alphaValue = 0
                window.orderOut(nil)
            }
            if breach == nil { breach = "a window of the test process was visible: \(seen)" }
        }
    }

    /// Called after every UI test (by the `NestedRunLoop` trait): takes every window down and returns what
    /// went wrong, if anything: a window that could be seen, or the test process having become the front app.
    static func finishTest() -> [String] {
        var problems: [String] = []
        if let seen = visibleWindow() { problems.append("a window of the test process was visible at the end of the test: \(seen)") }
        closeAll()
        if let breach {
            problems.append(breach)
            self.breach = nil
        }
        if NSApplication.shared.isActive { problems.append("the test process became the active app") }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            problems.append("the test process became the front app")
        }
        return problems
    }

    // MARK: The wallpaper

    private static func isOpaque(_ rep: NSBitmapImageRep) -> Bool {
        if !rep.hasAlpha { return true }
        let grid = 60
        for i in 0...grid {
            for j in 0...grid {
                let x = min(rep.pixelsWide - 1, rep.pixelsWide * i / grid), y = min(rep.pixelsHigh - 1, rep.pixelsHigh * j / grid)
                guard let color = rep.colorAt(x: x, y: y), color.alphaComponent >= 0.999 else { return false }
            }
        }
        return true
    }

    // MARK: Pictures

    /// The true picture of a window that is behind the wallpaper (inactive look: the app is never active).
    static func capturePNG(_ window: NSWindow) throws -> Data {
        window.displayIfNeeded()
        pump(0.15)
        // The window server now and then refuses a window it was told of a moment before (seen three times
        // in two runs on 2026-11-26, each time for one picture among many): asked again after a moment, it
        // gives the picture.
        var failure: Error?
        for attempt in 0..<3 {
            if attempt > 0 {
                window.displayIfNeeded()
                pump(0.4)
            }
            do {
                return try capturePNG(windowID: window.windowNumber)
            } catch {
                failure = error
            }
        }
        throw failure ?? Failure(description: "screencapture could not capture window \(window.windowNumber)")
    }

    private static func capturePNG(windowID: Int) throws -> Data {
        let path = NSTemporaryDirectory() + "explorer-capture-\(getpid())-\(windowID)-\(UUID().uuidString.prefix(8)).png"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l\(windowID)", "-t", "png", path]
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let data = FileManager.default.contents(atPath: path) else {
            throw Failure(description: "screencapture could not capture window \(windowID)")
        }
        return data
    }

    /// Saves a picture for review when EXPLORER_SNAPSHOT_DIR is set (scripts/uitest.sh sets it).
    static func saveSnapshot(_ window: NSWindow, named name: String) throws {
        let data = try capturePNG(window)
        guard let dir = ProcessInfo.processInfo.environment["EXPLORER_SNAPSHOT_DIR"], !dir.isEmpty else { return }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    // MARK: Input

    /// Types characters into the window through its own event path (the system keyboard focus is untouched).
    static func type(_ text: String, into window: NSWindow) {
        for character in text {
            key(String(character), keyCode: 0, in: window)
        }
    }

    static func key(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, characters: characters, charactersIgnoringModifiers: characters.lowercased(),
                                           isARepeat: false, keyCode: keyCode) else { return }
        window.sendEvent(event)
        pump(0.02)
    }

    /// Clicks a view at a point in its own coordinates, by handing it the events directly (no system input).
    /// The mouse-up is put in the app's own event queue first: controls that track the mouse until it is
    /// released (text views, buttons, tables) find it there at once instead of waiting forever.
    static func click(_ view: NSView, at point: NSPoint, clickCount: Int = 1, modifiers: NSEvent.ModifierFlags = []) {
        guard let window = view.window else { return }
        let location = view.convert(point, to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: location, modifierFlags: modifiers,
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: clickCount, pressure: type == .leftMouseDown ? 1 : 0)
        }
        guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
        nested {
            NSApplication.shared.postEvent(up, atStart: false)
            view.mouseDown(with: down)
            // Whatever did not consume the mouse-up must not find it later.
            while NSApplication.shared.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true) != nil {}
        }
    }

    /// Runs `body` inside a run loop of its own. Used where a test posts to the app's event queue: the stop
    /// that AppKit issues then ends this small loop at once instead of a turn of the host's (`HostRunLoop`).
    static func nested(_ body: @escaping () -> Void) {
        var done = false
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
            body()
            done = true
        }
        while !done {
            CFRunLoopRunInMode(.defaultMode, 0.05, true)
        }
    }

    /// Waits without holding the main thread, so work queued for it (results coming back from other queues,
    /// main-actor tasks) can run. The run loop keeps drawing and firing timers meanwhile.
    static func settle(_ seconds: TimeInterval) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// Waits, as `settle` does, until `condition` holds or `timeout` passes. Returns whether it held.
    static func waitUntil(_ timeout: TimeInterval = 3, _ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !condition() && Date() < end {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// Lets the run loop work for a while (layout, drawing, timers). It does not let queued main-thread work
    /// run (see `settle`), so tests use it only where they wait on the window server.
    static func pump(_ seconds: TimeInterval) {
        let until = Date().addingTimeInterval(seconds)
        while Date() < until { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    }

    // MARK: The window server's view

    /// Every window that is ordered in, front to back (no titles are read).
    static func serverWindows() -> [ServerWindow] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? Int, let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary, let bounds = CGRect(dictionaryRepresentation: dict) else { return nil }
            return ServerWindow(id: id, pid: pid, owner: info[kCGWindowOwnerName as String] as? String ?? "?",
                                layer: info[kCGWindowLayer as String] as? Int ?? 0, bounds: bounds)
        }
    }

    static func displays() -> [CGRect] {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetActiveDisplayList(16, &ids, &count)
        return (0..<Int(count)).map { CGDisplayBounds(ids[$0]) }
    }
}
