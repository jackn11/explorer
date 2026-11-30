import AppKit
import ExplorerCore
import ExplorerSystem
import UniformTypeIdentifiers

/// Network (Go > Network, the sidebar's row): the computers on the local network that share files, as
/// Finder's Network window lists them, each with the picture of its model. Opening one (a double-click,
/// Return, Command-O, Command-Down) connects to it with macOS's own sign-in and shows what it shares.
///
/// Nothing here is Finder's: the computers come from Bonjour (`NetworkBrowsing`), the connection from NetFS
/// through the window (`onConnect`), as Connect to Server's does. A page of its own, like AirDrop: the
/// computers are not files, so none of the file commands apply to them.
public final class NetworkViewController: NSViewController, BrowserContentView, NSCollectionViewDataSource,
    NSCollectionViewDelegate {
    enum Wording {
        static let none = "No computers sharing files were found on this network."
        static let notAllowed = "Explorer isn’t allowed to look for computers on your network."
        static let settings = "Open Local Network Settings…"
        static let failed = "The network can’t be looked at right now."
    }

    /// The Local Network pane of System Settings (Privacy & Security).
    public static let settingsAddress = "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork"

    public weak var delegate: (any BrowserContentDelegate)?
    public var viewController: NSViewController { self }
    public private(set) var location: Location = .network
    public var sort = SortRule(key: .name)
    public var showsHidden = false
    /// The computers are not files: nothing here is selected as far as file commands go.
    public var selectedItems: [FileItem] { [] }
    public var summary: ContentSummary {
        ContentSummary(state: .loaded, itemCount: computers.count, selectedCount: collection.selectionIndexPaths.count)
    }

    /// Asked to connect to a computer's address: the window does it, as for Connect to Server.
    var onConnect: ((URL) -> Void)?

    private let services: AppServices
    /// The computers shown, by name.
    private(set) var computers: [NetworkComputer] = []
    let collection = NetworkCollectionView()
    let scrollView = NSScrollView()
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    let settingsButton = NSButton(title: Wording.settings, target: nil, action: nil)
    private let layout = NSCollectionViewFlowLayout()
    private var browsing: Task<Void, Never>?

    public init(services: AppServices) {
        self.services = services
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }

    public override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 480))
        layout.itemSize = NetworkComputerItem.cellSize
        layout.minimumInteritemSpacing = 0
        layout.minimumLineSpacing = 0
        layout.sectionInset = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        collection.collectionViewLayout = layout
        collection.dataSource = self
        collection.delegate = self
        collection.isSelectable = true
        collection.allowsMultipleSelection = false
        collection.allowsEmptySelection = true
        collection.backgroundColors = [.clear]
        collection.register(NetworkComputerItem.self, forItemWithIdentifier: NetworkComputerItem.identifier)
        collection.setAccessibilityLabel("Network")
        collection.onOpen = { [weak self] in self?.connectToSelection() }
        collection.contextMenu = { [weak self] index in self?.menu(forComputerAt: index) }

        scrollView.documentView = collection
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scrollView)

        messageLabel.alignment = .center
        messageLabel.font = .systemFont(ofSize: 13)
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.isHidden = true
        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(messageLabel)
        settingsButton.bezelStyle = .rounded
        settingsButton.target = self
        settingsButton.action = #selector(openSettings(_:))
        settingsButton.isHidden = true
        settingsButton.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(settingsButton)

        let safe = root.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            // Above the bars along the window's foot, as the Semantic Search page: a page of Explorer's own
            // that takes the place of a folder's view gets none of the system's fade under the path strip,
            // and the names would show through it (found in review, 2026-11-27).
            scrollView.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            messageLabel.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            messageLabel.centerYAnchor.constraint(equalTo: safe.centerYAnchor, constant: -14),
            messageLabel.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 24),
            messageLabel.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -24),
            settingsButton.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            settingsButton.topAnchor.constraint(equalTo: messageLabel.bottomAnchor, constant: 10),
        ])
        view = root
    }

    // MARK: BrowserContentView

    public func show(_ location: Location, selecting urls: [URL]) {
        loadViewIfNeeded()
        self.location = .network
        startBrowsing()
        delegate?.contentSummaryDidChange(self)
    }

    public func select(_ urls: [URL]) {}
    public func focus() { view.window?.makeFirstResponder(collection) }
    public func screenFrame(for url: URL) -> NSRect? { nil }
    public func displayedIcon(for url: URL) -> NSImage? { nil }
    public func handleKey(_ event: NSEvent) -> Bool { false }

    public func close() {
        browsing?.cancel()
        browsing = nil
    }

    // MARK: The computers

    /// Looks at the network for as long as the page is shown: what is found now, and every change after.
    private func startBrowsing() {
        guard browsing == nil else { return }
        let network = services.network
        browsing = Task { [weak self] in
            for await update in network.updates() {
                guard let self, !Task.isCancelled else { return }
                self.take(update)
            }
        }
    }

    func take(_ update: NetworkUpdate) {
        switch update {
        case .computers(let found):
            show(found)
            say(found.isEmpty ? Wording.none : nil, offersSettings: false)
        case .notAllowed:
            show([])
            say(Wording.notAllowed, offersSettings: true)
        case .failed(let reason):
            show([])
            say(reason.isEmpty ? Wording.failed : Wording.failed + " " + reason, offersSettings: false)
        }
    }

    /// Shows these computers, keeping the one selected selected when it is still there.
    private func show(_ found: [NetworkComputer]) {
        guard found != computers else { return }
        let selected = collection.selectionIndexPaths.first.flatMap { computers.indices.contains($0.item) ? computers[$0.item].id : nil }
        computers = found
        collection.reloadData()
        if let selected, let index = found.firstIndex(where: { $0.id == selected }) {
            collection.selectionIndexPaths = [IndexPath(item: index, section: 0)]
        }
        delegate?.contentSummaryDidChange(self)
    }

    /// A line in the middle of the page (nil: none), with the way to the system's setting when that is
    /// what is missing.
    private func say(_ text: String?, offersSettings: Bool) {
        messageLabel.stringValue = text ?? ""
        messageLabel.isHidden = text == nil
        settingsButton.isHidden = !offersSettings
    }

    /// The selected computer, when one is.
    var selectedComputer: NetworkComputer? {
        guard let index = collection.selectionIndexPaths.first?.item, computers.indices.contains(index) else { return nil }
        return computers[index]
    }

    /// Connects to the selected computer: macOS's own sign-in, then what it shares is shown.
    @discardableResult
    func connectToSelection() -> Bool {
        guard let address = selectedComputer?.address else { return false }
        onConnect?(address)
        return true
    }

    /// Finder's two commands for a computer: "Connect As…" (macOS's own sign-in, which offers another name
    /// and password) and, for one that shares its screen, "Share Screen…". A right-click on a computer
    /// selects it and offers them, with Open first.
    func menu(forComputerAt index: Int) -> NSMenu? {
        guard computers.indices.contains(index) else { return nil }
        collection.selectionIndexPaths = [IndexPath(item: index, section: 0)]
        delegate?.contentSummaryDidChange(self)
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        add("Open", #selector(connectFromMenu(_:)))
        add("Connect As…", #selector(connectFromMenu(_:)))
        if computers[index].sharesScreen { add("Share Screen…", #selector(shareScreen(_:))) }
        return menu
    }

    @objc func connectFromMenu(_ sender: Any?) {
        connectToSelection()
    }

    /// Screen Sharing is handed the computer's address; it asks who to sign in as itself.
    @objc func shareScreen(_ sender: Any?) {
        guard let computer = selectedComputer, computer.sharesScreen, let address = computer.screenAddress else { return }
        services.workspace.open([address], withApplicationAt: nil)
    }

    @objc func openSettings(_ sender: Any?) {
        guard let url = URL(string: Self.settingsAddress) else { return }
        services.workspace.open([url], withApplicationAt: nil)
    }

    // MARK: NSCollectionViewDataSource

    public func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        computers.count
    }

    public func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let made = collectionView.makeItem(withIdentifier: NetworkComputerItem.identifier, for: indexPath)
        if let item = made as? NetworkComputerItem, computers.indices.contains(indexPath.item) {
            item.show(computers[indexPath.item])
        }
        return made
    }

    // MARK: NSCollectionViewDelegate

    public func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        delegate?.contentSummaryDidChange(self)
    }

    public func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        delegate?.contentSummaryDidChange(self)
    }

    // MARK: Pictures

    /// The picture of a computer: its model's when it announces one the system has a picture for (an iMac,
    /// a MacBook Pro), else a plain Mac. Nothing is read here: the system hands out its own pictures.
    static func picture(for computer: NetworkComputer) -> NSImage {
        let modelCode = UTTagClass(rawValue: "com.apple.device-model-code")
        if let model = computer.model, let type = UTType(tag: model, tagClass: modelCode, conformingTo: nil), !type.isDynamic {
            return NSWorkspace.shared.icon(for: type)
        }
        if let mac = UTType("com.apple.mac") { return NSWorkspace.shared.icon(for: mac) }
        return NSImage(named: NSImage.computerName) ?? NSImage()
    }
}

/// The page's grid: a double-click or Return opens the computer under it.
final class NetworkCollectionView: NSCollectionView {
    var onOpen: (() -> Void)?
    /// Asked for the menu of a right-click on the computer at a place in the grid.
    var contextMenu: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return nil }
        return ContextMenus.shown(contextMenu?(path.item))
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard event.clickCount == 2 else { return }
        let point = convert(event.locationInWindow, from: nil)
        if indexPathForItem(at: point) != nil { onOpen?() }
    }

    override func keyDown(with event: NSEvent) {
        // Return and Enter open, as a double-click does.
        if event.keyCode == 36 || event.keyCode == 76, !selectionIndexPaths.isEmpty {
            onOpen?()
            return
        }
        super.keyDown(with: event)
    }
}

/// One computer: its picture with its name under it, as an icon view shows a file.
final class NetworkComputerItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("NetworkComputer")
    static let pictureSize: CGFloat = 64
    static let cellSize = NSSize(width: 150, height: 122)

    let pictureView = DisplayImageView()
    let nameLabel = NSTextField(wrappingLabelWithString: "")
    private let pictureBackdrop = NSView()
    private let nameBackdrop = NSView()

    override func loadView() {
        let root = NetworkComputerItemView(frame: NSRect(origin: .zero, size: Self.cellSize))
        root.onLayout = { [weak self] in self?.placeContents() }
        root.onAppearanceChange = { [weak self] in self?.showSelection() }
        for backdrop in [pictureBackdrop, nameBackdrop] {
            backdrop.wantsLayer = true
            backdrop.isHidden = true
            root.addSubview(backdrop)
        }
        pictureBackdrop.layer?.cornerRadius = 8
        nameBackdrop.layer?.cornerRadius = 4
        pictureView.imageScaling = .scaleProportionallyUpOrDown
        root.addSubview(pictureView)
        nameLabel.alignment = .center
        nameLabel.font = .systemFont(ofSize: 12)
        nameLabel.maximumNumberOfLines = 2
        nameLabel.lineBreakMode = .byTruncatingMiddle
        root.addSubview(nameLabel)
        view = root
    }

    func show(_ computer: NetworkComputer) {
        _ = view
        pictureView.image = NetworkViewController.picture(for: computer)
        nameLabel.stringValue = computer.name
        nameLabel.toolTip = computer.name
        view.setAccessibilityLabel(computer.name)
        showSelection()
        placeContents()
    }

    override var isSelected: Bool {
        didSet { showSelection() }
    }

    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { showSelection() }
    }

    /// A selected computer has a soft rounded square behind its picture and its name on the selection
    /// colour, as a selected icon has.
    private func showSelection() {
        let selected = isSelected || highlightState == .forSelection
        pictureBackdrop.isHidden = !selected
        nameBackdrop.isHidden = !selected
        pictureBackdrop.layer?.backgroundColor = NSColor.unemphasizedSelectedContentBackgroundColor.withAlphaComponent(0.6).cgColor
        nameBackdrop.layer?.backgroundColor = NSColor.selectedContentBackgroundColor.cgColor
        nameLabel.textColor = selected ? .alternateSelectedControlTextColor : .labelColor
    }

    private func placeContents() {
        let bounds = view.bounds
        guard bounds.width > 0 else { return }
        let side = Self.pictureSize
        // The item's view is flipped: y grows downwards.
        let picture = NSRect(x: ((bounds.width - side) / 2).rounded(), y: 10, width: side, height: side)
        pictureView.frame = picture
        pictureBackdrop.frame = picture.insetBy(dx: -6, dy: -6)
        let room = NSSize(width: bounds.width - 8, height: max(bounds.height - picture.maxY - 8, 0))
        let wanted = nameLabel.cell?.cellSize(forBounds: NSRect(origin: .zero, size: room)) ?? room
        let text = NSSize(width: min(wanted.width.rounded(.up), room.width), height: min(wanted.height.rounded(.up), room.height))
        nameLabel.frame = NSRect(x: ((bounds.width - text.width) / 2).rounded(), y: picture.maxY + 8, width: text.width, height: text.height)
        nameBackdrop.frame = nameLabel.frame.insetBy(dx: -3, dy: -1)
    }
}

/// The view of one computer: flipped, so its contents are placed from the top down.
private final class NetworkComputerItemView: NSView {
    var onLayout: (() -> Void)?
    var onAppearanceChange: (() -> Void)?
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}
