import AppKit
import ExplorerCore

/// Gallery view (View > as Gallery, Command-4), as Finder's: the selected item large, over a strip of
/// thumbnails of everything in the folder. Left and Right move along the strip; the large preview follows.
///
/// The strip is the icon view in its strip style (`IconViewController.Style.strip`), so selecting,
/// keys, Quick Look, dragging, drops, menus and live updates are the icon view's own. The large preview is
/// the system's preview view, the one the preview column is made of: a picture or a page large, a movie
/// that plays when asked, a folder's icon. As in Finder, the first item is selected when the folder opens
/// and nothing else was asked for, so there is always something to see.
public final class GalleryViewController: NSViewController, BrowserContentView, BrowserContentDelegate {
    public weak var delegate: (any BrowserContentDelegate)?
    public var viewController: NSViewController { self }

    let strip: IconViewController
    private let services: AppServices
    private let makeSurface: () -> any PreviewSurface
    private(set) var surface: (any PreviewSurface)?
    /// The place of the large preview.
    let stage = NSView()
    /// The part of the stage the large preview takes: all of it, or less for an item drawn as an icon
    /// (`iconInsets`). The system's preview view and the stand-in for a file only in iCloud fill it.
    let previewRoom = NSView()
    /// A file only in iCloud is not handed to the preview view, which would fetch it to draw it: its kind's
    /// icon stands here instead, then the picture of it the system keeps, as in the preview pane.
    let cloudPlaceholder = DisplayImageView()
    /// The item the large preview shows.
    public private(set) var shownItem: URL?
    /// True once the first item has been selected for a place with nothing else asked for.
    private var hasChosenFirst = false
    private var isClosed = false
    /// The strip's height: its thumbnails' row, and under it the scroll bar's room while scroll bars are
    /// always shown (`stripHeight(for:)`).
    private var stripHeightConstraint: NSLayoutConstraint?

    /// How tall the strip is. With a mouse (scroll bars always shown) Finder's strip is 17 points taller,
    /// its thumbnails lifted above the scroll bar; with a trackpad the bar comes and goes over them
    /// (measured pixel by pixel in both, 2026-11-26).
    static func stripHeight(for style: NSScroller.Style, thumbnail: CGFloat = IconViewController.stripThumbnail) -> CGFloat {
        IconViewController.stripHeight(thumbnail: thumbnail) + (style == .legacy ? legacyScrollBarRoom : 0)
    }

    static let legacyScrollBarRoom: CGFloat = 17

    /// Where the large preview's room starts under the toolbar and ends above the window's foot.
    static let roomUnderToolbar: CGFloat = 30
    static let roomAboveFoot: CGFloat = 93
    /// A folder (the system's preview view draws its icon) is drawn in a smaller room, as Finder's are:
    /// 12.65 points lower at the top and 16.75 higher at the foot (a folder's icon 455 points wide in a
    /// window 700 high, 363 in one 600 high, both centred where Finder's are; the preview view draws an
    /// icon half a point above its room's middle). So are applications and links to folders, also drawn as
    /// icons; a document kept as a folder (an .rtfd) is drawn as its pages and takes the whole room.
    static let iconInsets = NSEdgeInsets(top: 12.65, left: 0, bottom: 16.75, right: 0)

    static func isDrawnAsIcon(_ item: FileItem) -> Bool {
        item.isFolder || item.isApplication || item.linksToFolder
    }

    /// The preview room's edges in the stage, set for each item (`showSelected`).
    private var roomEdges: (top: NSLayoutConstraint, bottom: NSLayoutConstraint)?

    public convenience init(services: AppServices) {
        self.init(services: services, makeSurface: { QuickLookPreviewSurface() })
    }

    init(services: AppServices, makeSurface: @escaping () -> any PreviewSurface) {
        strip = IconViewController(services: services, style: .strip)
        self.services = services
        self.makeSurface = makeSurface
        super.init(nibName: nil, bundle: nil)
        strip.delegate = self
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }

    public override func loadView() {
        // Finder's gallery is one dark ground from under the toolbar to the window's foot, with no line
        // under the toolbar (its picture's ground is the list's, 28 levels; Explorer's showed the window's
        // lighter ground behind the toolbar with a line along its lower edge, 2026-11-26).
        let root = GalleryGround(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        stage.translatesAutoresizingMaskIntoConstraints = false
        stage.setAccessibilityLabel("Preview")
        addChild(strip)
        let stripView = strip.view
        stripView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stage)
        root.addSubview(stripView)
        // The large preview's room, as Finder's (measured pixel by pixel in windows 700 and 600 high,
        // 2026-11-26): from 30 points under the toolbar to 93 points above the window's foot (above the path
        // and status bars when they are shown, which stand over the view's lower edge), whatever the
        // strip's height; a square picture there is as high as the room (525 points in a window 700 high),
        // centred 505 points from the window's left edge. The system's preview view draws what it is given
        // as large as its room allows (a folder's icon at most 512 points), so its room is Finder's; a
        // folder's is smaller (`iconInsets`).
        let roomBottom = stage.bottomAnchor.constraint(equalTo: root.safeAreaLayoutGuide.bottomAnchor, constant: -Self.roomAboveFoot)
        roomBottom.priority = .defaultHigh
        let roomTop = stage.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: Self.roomUnderToolbar)
        roomTop.priority = NSLayoutConstraint.Priority(999)
        NSLayoutConstraint.activate([
            stage.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 26),
            stage.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            roomTop,
            roomBottom,
            // (In a window too low for that, the room ends above the strip.)
            stage.bottomAnchor.constraint(lessThanOrEqualTo: stripView.topAnchor, constant: -8),
            stage.heightAnchor.constraint(greaterThanOrEqualToConstant: 0),
            stripView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stripView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            // Above the path bar and the status bar, which stand over the view's lower edge when shown.
            stripView.bottomAnchor.constraint(equalTo: root.safeAreaLayoutGuide.bottomAnchor),
        ])
        previewRoom.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(previewRoom)
        let top = previewRoom.topAnchor.constraint(equalTo: stage.topAnchor)
        let bottom = previewRoom.bottomAnchor.constraint(equalTo: stage.bottomAnchor)
        top.priority = NSLayoutConstraint.Priority(999)
        bottom.priority = NSLayoutConstraint.Priority(999)
        NSLayoutConstraint.activate([
            previewRoom.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            previewRoom.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            top, bottom,
            previewRoom.heightAnchor.constraint(greaterThanOrEqualToConstant: 0),
        ])
        roomEdges = (top, bottom)
        cloudPlaceholder.frame = previewRoom.bounds
        cloudPlaceholder.autoresizingMask = [.width, .height]
        cloudPlaceholder.isHidden = true
        previewRoom.addSubview(cloudPlaceholder)
        let height = stripView.heightAnchor.constraint(equalToConstant: Self.stripHeight(for: NSScroller.preferredScrollerStyle,
                                                                                         thumbnail: thumbnailSize))
        height.isActive = true
        stripHeightConstraint = height
        // View Options' Thumbnail size (the place's own, or the general one): the strip is as tall as its
        // thumbnails need.
        services.settings.observe(self) { [weak self] _ in
            self?.fitStrip(to: NSScroller.preferredScrollerStyle)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(scrollBarsChanged(_:)),
                                               name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        view = root
    }

    /// A mouse was plugged in or taken away: the strip makes room for the scroll bar, or gives it back.
    @objc private func scrollBarsChanged(_ notification: Notification) {
        fitStrip(to: NSScroller.preferredScrollerStyle)
    }

    /// The thumbnail size in force for the place shown.
    private var thumbnailSize: CGFloat {
        services.settings.inForce(at: strip.location, in: .gallery).galleryThumbnailSize
    }

    /// The strip as tall as scroll bars of that style want it.
    func fitStrip(to style: NSScroller.Style) {
        let wanted = Self.stripHeight(for: style, thumbnail: thumbnailSize)
        if stripHeightConstraint?.constant != wanted { stripHeightConstraint?.constant = wanted }
    }

    // MARK: The large preview

    /// Shows the first selected item large, or nothing.
    private func showSelected() {
        guard !isClosed else { return }
        let selected = strip.selectedItems.first
        let wanted = selected?.url
        // The same file shown again only when what it is drawn from has changed: whether it is on this
        // Mac (a file that has arrived from iCloud is shown in place of its cloud), its size and date (a
        // file written again is drawn again).
        let facts = selected.map { ShownFacts(url: $0.url, download: $0.cloud?.download, size: $0.size, modified: $0.modified) }
        guard facts != shownFacts else { return }
        let isSameFile = wanted != nil && wanted == shownItem
        shownFacts = facts
        shownItem = wanted
        let insets = selected.map(Self.isDrawnAsIcon) == true ? Self.iconInsets : NSEdgeInsets()
        roomEdges?.top.constant = insets.top
        roomEdges?.bottom.constant = -insets.bottom
        // A file only in iCloud: reading it to draw it would fetch it (the preview pane does the same).
        let onlyInCloud = selected?.cloud?.download == .notDownloaded
        if wanted != nil, !onlyInCloud, surface == nil {
            let made = makeSurface()
            made.view.translatesAutoresizingMaskIntoConstraints = false
            previewRoom.addSubview(made.view, positioned: .below, relativeTo: cloudPlaceholder)
            NSLayoutConstraint.activate([
                made.view.leadingAnchor.constraint(equalTo: previewRoom.leadingAnchor),
                made.view.trailingAnchor.constraint(equalTo: previewRoom.trailingAnchor),
                made.view.topAnchor.constraint(equalTo: previewRoom.topAnchor),
                made.view.bottomAnchor.constraint(equalTo: previewRoom.bottomAnchor),
            ])
            surface = made
        }
        surface?.item = onlyInCloud ? nil : wanted
        if isSameFile, !onlyInCloud { surface?.refresh() }
        surface?.view.isHidden = wanted == nil || onlyInCloud
        if let selected, onlyInCloud {
            showCloudPlaceholder(for: selected)
        } else {
            cloudPlaceholder.isHidden = true
            cloudPlaceholder.image = nil
        }
    }

    /// The kind's icon of a file only in iCloud at once, then the picture of its contents the system keeps
    /// for it (made without fetching the file), as large as the room.
    private func showCloudPlaceholder(for item: FileItem) {
        let icons = services.icons
        cloudPlaceholder.imageScaling = .scaleProportionallyDown
        cloudPlaceholder.image = icons.typeIcon(for: item)
        cloudPlaceholder.isHidden = false
        let wanted = item.url
        let side = max(previewRoom.bounds.width, previewRoom.bounds.height, 256)
        let scale = view.window?.backingScaleFactor ?? 2
        Task { [weak self] in
            let picture = await icons.thumbnail(for: item, pointSize: CGSize(width: side, height: side), scale: scale)
            guard let self, let picture, self.shownItem == wanted, !self.cloudPlaceholder.isHidden else { return }
            self.cloudPlaceholder.imageScaling = .scaleProportionallyUpOrDown
            self.cloudPlaceholder.image = picture
        }
    }

    /// The first item is selected once the folder is listed, when nothing else was asked for.
    private func chooseFirstIfNothingSelected() {
        guard !hasChosenFirst, strip.selectedItems.isEmpty, strip.summary.state == .loaded,
              let first = strip.firstShownItem, strip.canSelectItem?(first) ?? true else { return }
        hasChosenFirst = true
        strip.select([first.url])
        // (A selection made by code is not reported back by the strip.)
        showSelected()
        delegate?.contentSelectionDidChange(self)
    }

    // MARK: BrowserContentView

    public var location: Location { strip.location }

    public var sort: SortRule {
        get { strip.sort }
        set { strip.sort = newValue }
    }

    public var showsHidden: Bool {
        get { strip.showsHidden }
        set { strip.showsHidden = newValue }
    }

    public var canSelectItem: ((FileItem) -> Bool)? {
        get { strip.canSelectItem }
        set { strip.canSelectItem = newValue }
    }

    /// Finder's Use Groups: the strip's thumbnails stand group after group, each group's heading before it.
    public var group: GroupKey {
        get { strip.group }
        set { strip.group = newValue }
    }

    public func show(_ location: Location, selecting urls: [URL]) {
        guard !isClosed else { return }
        loadViewIfNeeded()
        hasChosenFirst = !urls.isEmpty
        strip.show(location, selecting: urls)
        // (Another place may have a thumbnail size of its own.)
        fitStrip(to: NSScroller.preferredScrollerStyle)
        showSelected()
    }

    public var selectedItems: [FileItem] { strip.selectedItems }
    public func select(_ urls: [URL]) {
        strip.select(urls)
        showSelected()
        // (The strip does not report a selection made by code: the window is told here, so that its preview
        // pane shows the item the stage shows. It went on showing the first item: seen in a picture, 2026-11-27.)
        delegate?.contentSelectionDidChange(self)
    }
    public var summary: ContentSummary { strip.summary }
    public func focus() { strip.focus() }
    public func screenFrame(for url: URL) -> NSRect? { strip.screenFrame(for: url) }
    public func displayedIcon(for url: URL) -> NSImage? { strip.displayedIcon(for: url) }
    public func handleKey(_ event: NSEvent) -> Bool { strip.handleKey(event) }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        strip.close()
        surface?.close()
        surface = nil
    }

    // (Renaming is not offered in the gallery: its strip has no names to edit. Finder's gallery names the
    // selected item in its preview pane.)
    public func beginRename(with text: String?) -> Bool { false }
    public func renameEnded(for url: URL, at newURL: URL?) { strip.renameEnded(for: url, at: newURL) }
    public func reveal(_ url: URL, renaming: Bool) { strip.reveal(url, renaming: false) }

    /// The large preview draws its item again (it changed on disk).
    func refreshPreview() { surface?.refresh() }

    /// What of the selected file the large preview was last set up for.
    private struct ShownFacts: Equatable {
        var url: URL
        var download: CloudState.Download?
        var size: Int64?
        var modified: Date?
    }
    private var shownFacts: ShownFacts?

    // MARK: BrowserContentDelegate (the strip's, passed on as this view's)

    public func contentSelectionDidChange(_ content: any BrowserContentView) {
        showSelected()
        delegate?.contentSelectionDidChange(self)
    }

    public func contentSummaryDidChange(_ content: any BrowserContentView) {
        chooseFirstIfNothingSelected()
        // (What was asked for when the place was shown is selected once it is listed, by code: the summary
        // says so, the selection does not.)
        showSelected()
        delegate?.contentSummaryDidChange(self)
    }

    public func content(_ content: any BrowserContentView, didMoveTo location: Location, because reason: LocationChangeReason) {
        delegate?.content(self, didMoveTo: location, because: reason)
    }

    public func content(_ content: any BrowserContentView, open items: [FileItem], modifiers: NSEvent.ModifierFlags) {
        delegate?.content(self, open: items, modifiers: modifiers)
    }

    public func content(_ content: any BrowserContentView, menuFor items: [FileItem]) -> NSMenu? {
        delegate?.content(self, menuFor: items)
    }

    public func content(_ content: any BrowserContentView, beginPathEntryWith text: String) {
        delegate?.content(self, beginPathEntryWith: text)
    }

    public func contentToggleQuickLook(_ content: any BrowserContentView) {
        delegate?.contentToggleQuickLook(self)
    }

    public func content(_ content: any BrowserContentView, rename item: FileItem, to name: String) {
        delegate?.content(self, rename: item, to: name)
    }

    public func content(_ content: any BrowserContentView, drop urls: [URL], into folder: URL, action: DropAction) {
        delegate?.content(self, drop: urls, into: folder, action: action)
    }

    public func content(_ content: any BrowserContentView, open urls: [URL], withApplication app: URL) {
        delegate?.content(self, open: urls, withApplication: app)
    }

    public func content(_ content: any BrowserContentView, receivedPromisedFiles urls: [URL]) {
        delegate?.content(self, receivedPromisedFiles: urls)
    }

    public func content(_ content: any BrowserContentView, dragSprangOpen item: FileItem) {
        delegate?.content(self, dragSprangOpen: item)
    }

    public func content(_ content: any BrowserContentView, dragSprangOpenInPlace undo: @escaping () -> Void) {
        delegate?.content(self, dragSprangOpenInPlace: undo)
    }

    public func content(_ content: any BrowserContentView, dragEndedWithDrop dropped: Bool) {
        delegate?.content(self, dragEndedWithDrop: dropped)
    }

    public func content(_ content: any BrowserContentView, draggedToTrash urls: [URL]) {
        delegate?.content(self, draggedToTrash: urls)
    }
}


/// The gallery's ground: the list's own colour, under the toolbar too.
private final class GalleryGround: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        dirtyRect.fill()
    }
}
