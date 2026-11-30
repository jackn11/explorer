import AppKit
import Collaboration
import ExplorerCore
import ExplorerSystem

/// The AirDrop page: what a window shows for the AirDrop place, laid out as Finder's AirDrop view is
/// (measured in a Finder window on macOS 27.0, 2026-11-25): at the top the user's picture with "Use AirDrop
/// as" and their name, a line, a heading with round things under it, and at the bottom, under a second
/// line, what AirDrop is and who may discover this Mac.
///
/// Finder's round things are the devices and people nearby, onto which files are dragged. Listing them, and
/// changing who may discover this Mac, take two entitlements only Apple's own apps hold
/// (`com.apple.private.airdrop.discovery` and `com.apple.private.airdrop.settings`, read from Finder's
/// signature). So the page does what is open to any app: its one round thing is a place to drop files, which
/// go to the system's own AirDrop window (that window lists the people nearby and sends), and the discovery
/// setting opens in System Settings. Nothing on the page opens Finder.
///
/// The wording is Finder's where Finder has it (`AirDropInfoView.strings`, `LocalizableMerged` MR18, MR19).
public final class AirDropViewController: NSViewController, BrowserContentView {
    /// The AirDrop pane of System Settings ("AirDrop & Handoff"; identifier read from the extension's
    /// Info.plist on macOS 27.0).
    public static let settingsAddress = "x-apple.systempreferences:com.apple.AirDrop-Handoff-Settings.extension"

    enum Wording {
        static let useAs = "Use AirDrop as"
        static let about = "AirDrop lets you share instantly with people nearby."
        static let discovery = "Allow me to be discovered by:"
        static let addShortcut = "To let Explorer change this, add “Explorer AirDrop Receiving” in the Shortcuts window."
        static let notChanged = "AirDrop’s setting couldn’t be changed. Check the shortcut “Explorer AirDrop Receiving” in Shortcuts."
        static let heading = "Send with AirDrop"
        static let drop = "Drop files here"
        static let release = "Release to choose who"
        static let refused = "AirDrop can’t send these items right now. Check that Wi‑Fi and Bluetooth are on."
    }

    /// Finder's measures, in points.
    enum Metrics {
        static let margin: CGFloat = 16
        static let pictureSide: CGFloat = 48
        static let circleSide: CGFloat = 64
        static let circleInset: CGFloat = 12
        /// From the bottom line to the bottom of the page.
        static let footHeight: CGFloat = 62
    }

    /// Who the page says AirDrop is used as: the full name and the account's picture.
    public struct Account {
        public var name: String
        public var picture: NSImage?

        public init(name: String, picture: NSImage?) {
            self.name = name
            self.picture = picture
        }

        /// The user who runs the app, as the system knows them. The picture is the account's own (read
        /// from the user record through AppKit's sharing-free route: the login picture kept with the
        /// account), or nil.
        public static func current() -> Account {
            Account(name: NSFullUserName(), picture: AccountPicture.current())
        }
    }

    public weak var delegate: (any BrowserContentDelegate)?
    public var viewController: NSViewController { self }
    public private(set) var location: Location = .airDrop
    public var sort = SortRule(key: .name)
    public var showsHidden = false
    public var selectedItems: [FileItem] { [] }
    public var summary: ContentSummary { ContentSummary(state: .loaded, itemCount: 0, selectedCount: 0) }

    private let services: AppServices
    private let account: Account
    let page = AirDropPageView()
    let pictureView = DisplayImageView()
    let badge = AirDropGlyphView()
    let useAsLabel = NSTextField(labelWithString: Wording.useAs)
    let nameLabel = NSTextField(labelWithString: "")
    let headingLabel = NSTextField(labelWithString: Wording.heading)
    let circle = AirDropTargetView()
    let hintLabel = NSTextField(labelWithString: Wording.drop)
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    let aboutLabel = NSTextField(labelWithString: Wording.about)
    /// "Allow me to be discovered by:", in the link colour, as in Finder.
    let discoveryLabel = NSTextField(labelWithString: Wording.discovery)
    /// Finder's choice of who may discover this Mac ("Contacts Only" with its arrows).
    let discoveryButton = DiscoveryModeButton()
    /// The choice being put in place while the shortcut is being added (`chooseDiscoveryMode`).
    private(set) var discoveryChange: Task<Void, Never>?

    static let discoveryKey = "AirDropDiscoveryMode"

    /// Who may discover this Mac, as last chosen in Explorer (no app can read the setting itself); at
    /// first macOS's own default, Contacts Only.
    var discoveryMode: AirDropReceiving {
        services.store.string(forKey: Self.discoveryKey).flatMap(AirDropReceiving.init(rawValue:)) ?? .contactsOnly
    }
    let topLine = NSBox()
    let bottomLine = NSBox()

    public init(services: AppServices) {
        self.services = services
        account = services.account()
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }

    public override func loadView() {
        page.frame = NSRect(x: 0, y: 0, width: 800, height: 500)
        page.onDrop = { [weak self] urls in self?.send(urls) ?? false }
        page.onHover = { [weak self] hovering in self?.showHover(hovering) }
        page.setAccessibilityLabel("AirDrop")

        pictureView.image = account.picture ?? NSImage(systemSymbolName: "person.crop.circle.fill", accessibilityDescription: nil)
        pictureView.imageScaling = .scaleAxesIndependently
        pictureView.contentTintColor = .secondaryLabelColor
        pictureView.wantsLayer = true
        pictureView.layer?.cornerRadius = Metrics.pictureSide / 2
        pictureView.layer?.masksToBounds = true
        pictureView.setAccessibilityElement(false)
        useAsLabel.font = .systemFont(ofSize: 13)
        useAsLabel.textColor = .secondaryLabelColor
        nameLabel.stringValue = account.name
        nameLabel.font = .systemFont(ofSize: 15, weight: .bold)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        headingLabel.font = .systemFont(ofSize: 15, weight: .bold)
        headingLabel.textColor = .secondaryLabelColor
        hintLabel.font = .systemFont(ofSize: 13, weight: .medium)
        hintLabel.textColor = .labelColor
        hintLabel.alignment = .center
        messageLabel.font = .systemFont(ofSize: 13)
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.isHidden = true
        aboutLabel.font = .systemFont(ofSize: 13)
        aboutLabel.textColor = .labelColor
        aboutLabel.lineBreakMode = .byTruncatingTail
        discoveryLabel.font = .systemFont(ofSize: 13)
        discoveryLabel.textColor = .linkColor
        discoveryButton.mode = discoveryMode
        discoveryButton.target = self
        discoveryButton.action = #selector(showDiscoveryModes(_:))
        discoveryButton.setAccessibilityLabel(Wording.discovery)
        for line in [topLine, bottomLine] {
            line.boxType = .separator
        }

        let names = NSStackView(views: [useAsLabel, nameLabel])
        names.orientation = .vertical
        names.alignment = .leading
        names.spacing = 1
        let all: [NSView] = [pictureView, badge, names, topLine, headingLabel, circle, hintLabel, messageLabel, bottomLine, aboutLabel,
                             discoveryLabel, discoveryButton]
        for view in all {
            view.translatesAutoresizingMaskIntoConstraints = false
            page.addSubview(view)
        }
        let safe = page.safeAreaLayoutGuide
        let margin = Metrics.margin
        NSLayoutConstraint.activate([
            pictureView.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: margin),
            pictureView.topAnchor.constraint(equalTo: safe.topAnchor, constant: margin),
            pictureView.widthAnchor.constraint(equalToConstant: Metrics.pictureSide),
            pictureView.heightAnchor.constraint(equalToConstant: Metrics.pictureSide),
            // The small AirDrop mark at the picture's lower right.
            badge.widthAnchor.constraint(equalToConstant: AirDropGlyphView.side),
            badge.heightAnchor.constraint(equalToConstant: AirDropGlyphView.side),
            badge.trailingAnchor.constraint(equalTo: pictureView.trailingAnchor, constant: 1),
            badge.bottomAnchor.constraint(equalTo: pictureView.bottomAnchor, constant: 1),
            names.leadingAnchor.constraint(equalTo: pictureView.trailingAnchor, constant: 7),
            names.centerYAnchor.constraint(equalTo: pictureView.centerYAnchor),
            names.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -margin),

            topLine.topAnchor.constraint(equalTo: pictureView.bottomAnchor, constant: margin),
            topLine.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: margin),
            topLine.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -margin),
            topLine.heightAnchor.constraint(equalToConstant: 1),

            headingLabel.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: margin - 2),
            headingLabel.topAnchor.constraint(equalTo: topLine.bottomAnchor, constant: 8),
            circle.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: margin + Metrics.circleInset),
            circle.topAnchor.constraint(equalTo: headingLabel.bottomAnchor, constant: 20),
            circle.widthAnchor.constraint(equalToConstant: Metrics.circleSide),
            circle.heightAnchor.constraint(equalToConstant: Metrics.circleSide),
            hintLabel.centerXAnchor.constraint(equalTo: circle.centerXAnchor),
            hintLabel.topAnchor.constraint(equalTo: circle.bottomAnchor, constant: 7),
            hintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 4),
            messageLabel.leadingAnchor.constraint(equalTo: circle.trailingAnchor, constant: 40),
            messageLabel.centerYAnchor.constraint(equalTo: circle.centerYAnchor),
            messageLabel.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -margin),
            messageLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 360),

            bottomLine.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            bottomLine.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            bottomLine.heightAnchor.constraint(equalToConstant: 1),
            bottomLine.topAnchor.constraint(equalTo: safe.bottomAnchor, constant: -Metrics.footHeight),
            aboutLabel.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: margin - 2),
            aboutLabel.topAnchor.constraint(equalTo: bottomLine.bottomAnchor, constant: 12),
            aboutLabel.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -margin),
            // Finder's second line: 19 points under the first, and the choice 7 points after the words, in a
            // box 20 points high centred on them.
            discoveryLabel.leadingAnchor.constraint(equalTo: aboutLabel.leadingAnchor),
            discoveryLabel.topAnchor.constraint(equalTo: aboutLabel.bottomAnchor, constant: 3),
            // (Constraints place a label by its words, without the 2 points it keeps free at each side.)
            discoveryButton.leadingAnchor.constraint(equalTo: discoveryLabel.trailingAnchor, constant: 7),
            discoveryButton.centerYAnchor.constraint(equalTo: discoveryLabel.centerYAnchor, constant: -0.5),
            discoveryButton.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -margin),
        ])
        view = page
    }

    // MARK: BrowserContentView

    public func show(_ location: Location, selecting urls: [URL]) {
        self.location = .airDrop
        delegate?.contentSummaryDidChange(self)
    }

    public func select(_ urls: [URL]) {}
    public func focus() { view.window?.makeFirstResponder(view) }
    public func screenFrame(for url: URL) -> NSRect? { nil }
    public func displayedIcon(for url: URL) -> NSImage? { nil }
    public func handleKey(_ event: NSEvent) -> Bool { false }
    public func close() {
        // (A shortcut still being added keeps nothing waiting once the page is gone.)
        discoveryChange?.cancel()
    }

    // MARK: Sending

    /// Hands files to AirDrop: the system's AirDrop window comes up with the people nearby. Returns
    /// whether AirDrop took them; when it does not, the page says why that can be.
    @discardableResult
    public func send(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty else { return false }
        let taken = services.workspace.sendWithAirDrop(urls)
        messageLabel.stringValue = taken ? "" : Wording.refused
        messageLabel.isHidden = taken
        if !taken { services.feedback.errorSound() }
        return taken
    }

    private func showHover(_ hovering: Bool) {
        hintLabel.stringValue = hovering ? Wording.release : Wording.drop
        circle.isLit = hovering
    }

    // MARK: Who may discover this Mac

    /// A click on the choice: Finder's three, the one in force ticked.
    @objc func showDiscoveryModes(_ sender: Any?) {
        let menu = NSMenu(title: Wording.discovery)
        for mode in AirDropReceiving.allCases {
            let item = NSMenuItem(title: mode.rawValue, action: #selector(discoveryModeChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = mode == discoveryMode ? .on : .off
            menu.addItem(item)
        }
        services.windows.popUp(menu, at: NSPoint(x: 0, y: discoveryButton.bounds.maxY + 4), in: discoveryButton)
    }

    @objc func discoveryModeChosen(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = AirDropReceiving(rawValue: raw) else { return }
        chooseDiscoveryMode(mode)
    }

    /// Puts a choice in place through Explorer's shortcut. The first time, the shortcut is put in front of
    /// the user to be added (Shortcuts' own window); the choice is made as soon as it is there.
    func chooseDiscoveryMode(_ mode: AirDropReceiving) {
        discoveryChange?.cancel()
        let setting = services.airDropReceiving
        discoveryChange = Task { [weak self] in
            guard let self else { return }
            if !(await setting.isInstalled()) {
                guard await setting.install() else {
                    self.say(Wording.notChanged)
                    return
                }
                self.say(Wording.addShortcut)
                // Waits for the user to add it (two minutes at most).
                var added = false
                for _ in 0..<240 {
                    try? await Task.sleep(for: .milliseconds(500))
                    if Task.isCancelled { return }
                    if await setting.isInstalled() {
                        added = true
                        break
                    }
                }
                guard added else { return }
            }
            if await setting.set(mode) {
                self.services.store.set(mode.rawValue, forKey: Self.discoveryKey)
                self.discoveryButton.mode = mode
                self.say(nil)
            } else {
                self.say(Wording.notChanged)
                self.services.feedback.errorSound()
            }
        }
    }

    /// A line of the page's own under the round thing (nil: none).
    private func say(_ text: String?) {
        messageLabel.stringValue = text ?? ""
        messageLabel.isHidden = text == nil
    }
}

/// The picture of the account that runs the app.
enum AccountPicture {
    /// The user's login picture, or nil. Read from the user's record through the Collaboration framework,
    /// the public way to it; nothing is asked of the user.
    static func current() -> NSImage? {
        CBIdentity(name: NSUserName(), authority: .local())?.image
    }
}

/// The round place files are dropped on: where Finder's page has a device or a person.
final class AirDropTargetView: NSView {
    /// Brighter while files are held over the page.
    var isLit = false {
        didSet { if isLit != oldValue { needsDisplay = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
        (isLit ? NSColor.controlAccentColor : NSColor.quaternaryLabelColor).setFill()
        circle.fill()
        // An arrow into a tray: "put it here".
        let color: NSColor = isLit ? .white : .secondaryLabelColor
        let configuration = NSImage.SymbolConfiguration(pointSize: 24, weight: .medium).applying(.init(paletteColors: [color]))
        guard let symbol = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { return }
        let size = symbol.size
        symbol.draw(in: NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height))
    }
}

/// The page itself: takes files that are dropped on it.
final class AirDropPageView: NSView {
    /// Called with the files dropped; returns whether they were taken.
    var onDrop: (([URL]) -> Bool)?
    /// Called when a drag with files enters (true) and when it leaves or ends (false).
    var onHover: ((Bool) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { true }

    /// The files a drag carries.
    static func files(on pasteboard: NSPasteboard) -> [URL] {
        let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ?? []
        return objects.compactMap { $0 as? URL }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard !Self.files(on: sender.draggingPasteboard).isEmpty else { return [] }
        onHover?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        Self.files(on: sender.draggingPasteboard).isEmpty ? [] : .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onHover?(false)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        onHover?(false)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = Self.files(on: sender.draggingPasteboard)
        onHover?(false)
        guard !urls.isEmpty else { return false }
        return onDrop?(urls) ?? false
    }
}

/// The small AirDrop mark on the account's picture: white rings around a point, open at the bottom, on a
/// blue rounded square. Drawn here because the system's own AirDrop symbol is not among the public ones
/// (`NSImage(systemSymbolName: "airdrop")` is nil on macOS 27.0).
final class AirDropGlyphView: NSView {
    static let side: CGFloat = 17

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: Self.side, height: Self.side) }

    /// The rings, as fractions of half the side: where each ring's line runs, and how thick it is.
    static let rings: [CGFloat] = [0.70, 0.42]
    static let lineWidth: CGFloat = 0.13
    /// Half of the opening at the bottom, in degrees.
    static let opening: CGFloat = 34

    override func draw(_ dirtyRect: NSRect) {
        let side = min(bounds.width, bounds.height)
        let box = NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: box, xRadius: side * 0.26, yRadius: side * 0.26).fill()
        let half = side / 2
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        NSColor.white.setStroke()
        NSColor.white.setFill()
        // Straight down is 270 degrees in a view whose y grows upwards, 90 in a flipped one.
        let down: CGFloat = isFlipped ? 90 : 270
        for ring in Self.rings {
            let path = NSBezierPath()
            path.appendArc(withCenter: center, radius: half * ring, startAngle: down + Self.opening, endAngle: down - Self.opening + 360)
            path.lineWidth = half * Self.lineWidth
            path.lineCapStyle = .round
            path.stroke()
        }
        let dot = half * 0.16
        NSBezierPath(ovalIn: NSRect(x: center.x - dot, y: center.y - dot, width: dot * 2, height: dot * 2)).fill()
    }
}

/// Finder's choice of who may discover this Mac: the choice's name in the link colour and the up-and-down
/// arrows, on a faint rounded box of the link colour. As wide as the longest choice, so that it never changes
/// width.
final class DiscoveryModeButton: NSControl {
    var mode: AirDropReceiving = .contactsOnly {
        didSet {
            setAccessibilityValue(mode.rawValue)
            needsDisplay = true
        }
    }

    static let font = NSFont.systemFont(ofSize: 13)
    static let height: CGFloat = 20
    static let wordsInset: CGFloat = 10.5
    static let arrowsInset: CGFloat = 8
    static let arrowsWidth: CGFloat = 6.5
    static let gap: CGFloat = 16

    private static var arrows: NSImage? {
        NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
    }

    /// True while the mouse is held down on it.
    private(set) var isPressed = false {
        didSet { needsDisplay = true }
    }

    // (A plain control, not a button: a button keeps room of its own round what it draws, and the box is
    // to be exactly Finder's.)
    convenience init() {
        self.init(frame: NSRect(x: 0, y: 0, width: 114, height: Self.height))
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
    }

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        defer { isPressed = false }
        sendAction(action, to: target)
    }

    /// A click, as the mouse would make it (tests and Accessibility).
    override func performClick(_ sender: Any?) {
        sendAction(action, to: target)
    }

    override func accessibilityPerformPress() -> Bool {
        sendAction(action, to: target)
        return true
    }

    /// Finder's box, measured: 114 points for its widest choice, "Contacts Only"; it keeps that width for
    /// every choice.
    static let width: CGFloat = 114

    override var intrinsicContentSize: NSSize { NSSize(width: Self.width, height: Self.height) }

    override func draw(_ dirtyRect: NSRect) {
        let box = bounds
        NSColor.linkColor.withAlphaComponent(isPressed ? 0.12 : 0.05).setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        let words = NSAttributedString(string: mode.rawValue, attributes: [.font: Self.font, .foregroundColor: NSColor.linkColor])
        let size = words.size()
        words.draw(at: NSPoint(x: Self.wordsInset, y: ((box.height - size.height) / 2).rounded()))
        if let arrows = Self.arrows {
            let tinted = NSImage(size: arrows.size, flipped: false) { rect in
                arrows.draw(in: rect)
                NSColor.linkColor.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            let side = arrows.size
            tinted.draw(in: NSRect(x: box.maxX - Self.arrowsInset - side.width, y: ((box.height - side.height) / 2).rounded(),
                                   width: side.width, height: side.height))
        }
    }
}
