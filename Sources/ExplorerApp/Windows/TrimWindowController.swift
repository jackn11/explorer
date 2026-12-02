import AppKit
import AVKit
import ExplorerCore

/// Quick Actions > Trim: a window with the movie (or the sound) in the system's own player, in its trimming
/// mode with the yellow handles. "Trim" there keeps the part between the handles: as a new clip beside the
/// file, or in the file's place (the whole file then goes to the Trash), as the question that follows says.
/// "Cancel", and closing the window, leave everything as it is. Nothing is played unless the user plays it.
final class TrimWindowController: NSObject, NSWindowDelegate {
    /// The trimming windows that are open: each keeps itself here until it closes.
    private(set) static var open: [TrimWindowController] = []

    let url: URL
    private let services: AppServices
    let window: ExplorerWindow
    let playerView = AVPlayerView()
    private var readiness: NSKeyValueObservation?
    /// The question and the cutting under way (for tests).
    private(set) var task: Task<Void, Never>?
    /// True once the player has put up its trimming handles.
    private(set) var isTrimming = false
    /// True when the file turned out to be one the player cannot read or cannot trim.
    private(set) var couldNotTrim = false

    /// Opens the trimming window for a file.
    @discardableResult
    static func begin(_ url: URL, services: AppServices) -> TrimWindowController {
        let controller = TrimWindowController(url: url, services: services)
        open.append(controller)
        controller.show()
        return controller
    }

    init(url: URL, services: AppServices) {
        self.url = url
        self.services = services
        window = ExplorerWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 460),
                                styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: true)
        super.init()
        window.title = FileNames.shown(url.lastPathComponent)
        window.isReleasedWhenClosed = false
        window.delegate = self
        playerView.controlsStyle = .inline
        playerView.player = AVPlayer(url: url)
        window.contentView = playerView
    }

    private func show() {
        services.windows.show(window)
        // The handles come up as soon as the player has read the file.
        readiness = playerView.player?.currentItem?.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.playerBecameReady() }
        }
    }

    private func playerBecameReady() {
        guard readiness != nil, let item = playerView.player?.currentItem, item.status != .unknown else { return }
        readiness = nil
        guard item.status == .readyToPlay, playerView.canBeginTrimming else {
            // A file the player cannot read, or cannot trim: said with the alert sound.
            couldNotTrim = true
            services.feedback.errorSound()
            close()
            return
        }
        isTrimming = true
        playerView.beginTrimming { [weak self] result in
            // (The player calls this on the main thread, when Trim or Cancel is clicked; it does not say
            // so in a way the compiler can read.)
            MainActor.assumeIsolated {
                self?.isTrimming = false
                self?.trimmingEnded(kept: result == .okButton)
            }
        }
    }

    private func trimmingEnded(kept: Bool) {
        guard kept, let item = playerView.player?.currentItem else {
            close()
            return
        }
        let start = item.reversePlaybackEndTime.isNumeric ? item.reversePlaybackEndTime.seconds : 0
        let end = item.forwardPlaybackEndTime.isNumeric ? item.forwardPlaybackEndTime.seconds : item.duration.seconds
        keep(from: start, to: end)
    }

    /// The question before the part is written (Explorer's own words): a new clip, or in the file's place.
    static func question(for url: URL) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Keep the trimmed part as a new clip, or replace “\(FileNames.shown(url.lastPathComponent))”?"
        alert.informativeText = "A new clip is written beside the file. Replace puts the trimmed part in the file’s place and moves the whole file to the Trash."
        alert.addButton(withTitle: "New Clip")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Replace")
        return alert
    }

    /// The part from `start` to `end` (seconds) is to be kept. Asks how, writes it, and closes the window.
    /// Cancel leaves the window as it is, to trim again or to close.
    func keep(from start: Double, to end: Double) {
        task = Task { [weak self] in
            guard let self else { return }
            let answer = await self.services.windows.ask(Self.question(for: self.url), in: self.window)
            guard answer != .alertSecondButtonReturn else { return }
            do throws(FileChangeError) {
                try await self.services.operations.trim(self.url, from: start, to: end, replacing: answer == .alertThirdButtonReturn)
            } catch {
                self.services.feedback.errorSound()
            }
            self.close()
        }
    }

    func close() {
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        readiness = nil
        playerView.player?.pause()
        playerView.player = nil
        Self.open.removeAll { $0 === self }
    }
}
