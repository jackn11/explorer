import AppKit
import ExplorerCore

/// The small window that shows a copy which takes a while, as Finder's does: what is being copied, how far
/// it is, and a button to stop it.
///
/// A copy that is over quickly (most are: on the same disk a copy takes no time at all) never shows it:
/// the window comes up only when the copy is still going after `delay`.
final class CopyProgressController {
    /// How long a copy runs before the window is shown.
    static let defaultDelay: TimeInterval = 0.8

    private let services: AppServices
    private let delay: TimeInterval
    private var control: CopyControl?
    private var follower: Task<Void, Never>?
    private(set) var panel: ExplorerPanel?
    let titleLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(labelWithString: "")
    let bar = NSProgressIndicator()
    let stopButton = NSButton()

    /// The time left is worked out from how the copy has gone so far; the clock is the system's uptime
    /// unless a test hands in its own.
    private var remaining = TimeRemaining()
    private let now: () -> TimeInterval

    init(services: AppServices, delay: TimeInterval = CopyProgressController.defaultDelay,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.services = services
        self.delay = delay
        self.now = now
    }

    /// True while the window is up.
    var isShown: Bool { panel != nil }

    /// The window's title and what its detail line says before anything is known ("Copy", "Preparing to
    /// copy…"; for Compress "Compress", "Preparing to compress…").
    private var panelTitle = "Copy"
    private var waiting = "Preparing to copy…"

    /// The progress windows of the work under way, shown or still waiting for their delay.
    private static var following: [ObjectIdentifier: CopyProgressController] = [:]

    /// Window > Show Progress Window: every piece of work under way shows its window now. False when
    /// there is none.
    @discardableResult
    static func showAll() -> Bool {
        let all = following.values
        for controller in all where controller.panel == nil {
            controller.show()
            controller.update()
        }
        for controller in all {
            if let panel = controller.panel { controller.services.windows.show(panel) }
        }
        return !all.isEmpty
    }

    /// Starts following a copy. `title` says what it is ("Copying “report.pdf”", "Copying 3 items").
    func begin(title: String, control: CopyControl, panelTitle: String = "Copy", waiting: String = "Preparing to copy…") {
        finish()
        Self.following[ObjectIdentifier(self)] = self
        self.control = control
        remaining = TimeRemaining()
        self.panelTitle = panelTitle
        self.waiting = waiting
        titleLabel.stringValue = title
        let delay = self.delay
        follower = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            while !Task.isCancelled {
                guard let self else { return }
                if self.panel == nil { self.show() }
                self.update()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// The copy is over (done, failed or stopped): the window goes away.
    func finish() {
        Self.following[ObjectIdentifier(self)] = nil
        follower?.cancel()
        follower = nil
        control = nil
        panel?.close()
        panel = nil
    }

    /// What the detail line says for a state of the copy: Finder's "64 MB of 1.33 GB – About a minute"
    /// (PW3), with "Estimating time remaining…" (PW2) until `timeLeft` is known. Without a time (`nil` and
    /// `estimates` false: work that is counted in items, not bytes) the line ends after the amounts.
    static func detail(for progress: CopyControl.Progress, timeLeft: TimeInterval? = nil, estimates: Bool = false) -> String {
        guard progress.bytesTotal > 0 else {
            return progress.filesDone > 0 ? "\(progress.filesDone) items copied" : "Preparing to copy…"
        }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let amounts = "\(formatter.string(fromByteCount: progress.bytesDone)) of \(formatter.string(fromByteCount: progress.bytesTotal))"
        if let timeLeft { return "\(amounts) – \(TimeRemaining.words(for: timeLeft))" }
        return estimates ? "\(amounts) – \(TimeRemaining.estimating)" : amounts
    }

    func update() {
        guard let control else { return }
        let progress = control.progress
        if progress.bytesTotal > 0 { remaining.note(bytesDone: progress.bytesDone, at: now()) }
        detailLabel.stringValue = control.isCancelled ? "Stopping…"
            : (progress.bytesTotal == 0 && progress.filesDone == 0 ? waiting
                : Self.detail(for: progress, timeLeft: remaining.secondsLeft(bytesTotal: progress.bytesTotal), estimates: true))
        if progress.bytesTotal > 0 {
            bar.isIndeterminate = false
            bar.maxValue = Double(progress.bytesTotal)
            bar.doubleValue = Double(min(progress.bytesDone, progress.bytesTotal))
        } else {
            bar.isIndeterminate = true
        }
    }

    private func show() {
        let panel = ExplorerPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 84),
                                  styleMask: [.titled, .utilityWindow], backing: .buffered, defer: true)
        panel.title = panelTitle
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 84))
        titleLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detailLabel.textColor = .secondaryLabelColor
        bar.style = .bar
        bar.minValue = 0
        bar.isIndeterminate = true
        stopButton.bezelStyle = .circular
        stopButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Stop")
        stopButton.imagePosition = .imageOnly
        stopButton.setAccessibilityLabel("Stop")
        stopButton.target = self
        stopButton.action = #selector(stop(_:))
        for view in [titleLabel, detailLabel, bar, stopButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            bar.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: stopButton.leadingAnchor, constant: -8),
            stopButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            stopButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            stopButton.widthAnchor.constraint(equalToConstant: 20),
            detailLabel.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 6),
            detailLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            detailLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
        ])
        panel.contentView = content
        panel.center()
        self.panel = panel
        bar.startAnimation(nil)
        services.windows.show(panel)
    }

    /// The Stop button: the copy ends at its next step and leaves nothing half-made behind.
    @objc func stop(_ sender: Any?) {
        control?.cancel()
        update()
    }
}
