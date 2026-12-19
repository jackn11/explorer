import AppKit
import ExplorerCore
import UniformTypeIdentifiers

/// The preview of the selection, as Finder's preview pane and the last pane of its column view show it.
///
/// One item (read from a Finder window, 2026-11-25; the numbers are in `PreviewMetrics`): its picture in a
/// box at the top, its name, kind and size under it, then "Information" with the dates it was created and
/// modified and the lines the system keeps for that kind of file (a few while "Show More" is offered, all
/// of them while "Show Less" is), then "Tags". All of that scrolls when the pane is too low for it: the
/// picture keeps its size, as Finder's does, and nothing in here can hold a window open. Under it, always
/// in view, the row of actions (Rotate Left, Markup, More…).
///
/// A summary stands for several items, an empty state for none.
///
/// What a listing already knows about an item is shown at once. Its details are then read again off the
/// main thread (the dates, the size, and what only Spotlight knows) and filled in when they arrive, if the
/// item is still the one shown.
public final class PreviewViewController: NSViewController, PreviewComponent {
    /// What the preview shows.
    enum Mode: Equatable {
        case empty
        case single(URL)
        case summary(count: Int)
    }

    /// The preview is its own view controller.
    public var viewController: NSViewController { self }

    private let services: AppServices
    private let reader: any PreviewDetailsReading
    private let makeSurface: () -> any PreviewSurface
    /// The preview view, made when the first item is shown. One per preview, never reused after `close()`.
    private var surface: (any PreviewSurface)?
    private(set) var mode = Mode.empty
    private var isClosed = false
    /// Raised by every `show`, so details that arrive for an earlier selection are dropped.
    private var generation = 0
    private var detailsTask: Task<Void, Never>?
    /// The item shown, in the one-item state.
    private var shownItem: FileItem?

    let scrollView = PreviewScrollView()
    /// Where a sideways scroll over the preview goes (in column view: to the columns beside it).
    var onSidewaysScroll: ((NSEvent) -> Void)? {
        get { scrollView.sideways }
        set { scrollView.sideways = newValue }
    }
    let content = PreviewContentView()
    let actionsBar = PreviewActionsBar()
    /// Stands in for the preview of an item that is not handed to the preview view (see `showSingle`).
    private let placeholderIcon = DisplayImageView()
    /// The lines under "Information", as in Finder's preview: a caption at the left, the value at the right.
    let createdRow = PreviewInfoRow(caption: "Created")
    let modifiedRow = PreviewInfoRow(caption: "Modified")
    /// "Show More" / "Show Less" beside "Information".
    var showMoreButton: NSButton { content.toggle }
    /// Whether the full list of lines is shown: a setting, as Finder's is (every preview follows it, and it
    /// is kept from one launch to the next).
    var showsMore: Bool {
        get { services.settings.current.previewShowsMore }
        set { services.settings.update { $0.previewShowsMore = newValue } }
    }
    /// True until the item shown has been filled in once (its dates are then its own, not the last item's).
    private var isFirstFill = true
    /// The state the lines were last built for (another window's preview may have changed the setting).
    private var rowsShowMore = false
    /// The lines after the two dates in each state.
    private var briefLines: [PreviewDetails.Line] = []
    private var fullLines: [PreviewDetails.Line] = []
    private(set) var moreRows: [PreviewInfoRow] = []
    /// The actions of the item shown, in Finder's order.
    private(set) var actions: [PreviewAction] = []
    private let summaryTitle = NSTextField(labelWithString: "")
    private let summarySize = NSTextField(labelWithString: "")
    private let summaryStack = NSStackView()
    private let emptyLabel = NSTextField(labelWithString: "No Selection")
    private var dates: (created: Date?, modified: Date?, lastOpened: Date?) = (nil, nil, nil)

    /// Finder's wording for a value that is not known.
    static let unknown = "--"
    /// The system's name for the date last opened.
    static let lastOpenedCaption = "Last opened"

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .full
        formatter.timeStyle = .short
        return formatter
    }()

    private static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    /// - Parameter services: the app's gateway (tag colours come from it).
    public convenience init(services: AppServices) {
        self.init(services: services, reader: FilePreviewDetails(), makeSurface: { QuickLookPreviewSurface() })
    }

    init(services: AppServices, reader: any PreviewDetailsReading, makeSurface: @escaping () -> any PreviewSurface) {
        self.services = services
        self.reader = reader
        self.makeSurface = makeSurface
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: What tests read

    var nameText: String { content.name }
    var kindText: String { content.kindLabel.stringValue }
    /// The dates written out in full (what a line shows when it has the room).
    var createdText: String { Self.dateText(dates.created) }
    var modifiedText: String { Self.dateText(dates.modified) }
    var lastOpenedText: String { Self.dateText(dates.lastOpened) }
    var summaryTitleText: String { summaryTitle.stringValue }
    var summarySizeText: String { summarySize.stringValue }
    /// The item's tags, each with the label number of its colour.
    var shownTags: [(name: String, labelNumber: Int)] { content.tags.shown.map { ($0.name, $0.labelNumber) } }
    /// The file the preview view shows, or nil.
    var previewedURL: URL? { surface?.item }
    var showsEmptyState: Bool { isViewLoaded && !emptyLabel.isHidden }
    /// Whether the item's icon stands where its preview would be.
    var showsPlaceholderIcon: Bool { isViewLoaded && !scrollView.isHidden && !placeholderIcon.isHidden }
    /// The picture that stands there.
    var placeholderImage: NSImage? { placeholderIcon.image }
    /// The box the preview is drawn in, in the preview's own view.
    var previewBox: NSRect { content.box.convert(content.box.bounds, to: view) }
    /// Where the name stands, in the preview's own view.
    var nameFrame: NSRect { content.convert(content.nameFrame, to: view) }
    /// The captions of the lines under "Information", top to bottom.
    var informationCaptions: [String] { content.rows.map(\.captionLabel.stringValue) }
    /// What those lines say, top to bottom.
    var informationValues: [String] { content.rows.map(\.shownText) }
    var showsDetails: Bool { isViewLoaded && !scrollView.isHidden }
    var showsSummary: Bool { isViewLoaded && !summaryStack.isHidden }
    /// The words under the buttons of the row of actions, left to right.
    var actionTitles: [String] { actionsBar.buttons.map(\.title) }
    /// How high everything above the row of actions is, and how much of it the pane shows at once.
    var contentHeight: CGFloat { content.frame.height }
    var visibleHeight: CGFloat { scrollView.contentView.bounds.height }
    /// Waits until the details asked for by the last `show` have arrived. For tests.
    func waitForDetails() async {
        await detailsTask?.value
    }

    static func dateText(_ date: Date?) -> String {
        date.map(dateFormatter.string(from:)) ?? unknown
    }

    static func sizeText(_ size: Int64?) -> String {
        size.map(sizeFormatter.string(fromByteCount:)) ?? unknown
    }

    /// "Kind - Size", as under the name in Finder's preview; the size is left out for a folder.
    static func kindText(kind: String?, size: Int64?) -> String {
        switch (kind, size) {
        case (let kind?, let size?): return "\(kind) - \(sizeText(size))"
        case (let kind?, nil): return kind
        case (nil, let size?): return sizeText(size)
        case (nil, nil): return unknown
        }
    }

    // MARK: Views

    /// Builds the three states: one item (everything that scrolls, and the row of actions), a summary, empty.
    public override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 250, height: 420))

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        content.frame = NSRect(x: 0, y: 0, width: 250, height: 300)
        scrollView.documentView = content
        root.addSubview(scrollView)

        placeholderIcon.imageScaling = .scaleProportionallyUpOrDown
        placeholderIcon.isHidden = true
        content.box.addSubview(placeholderIcon)
        content.downloadButton.target = self
        content.downloadButton.action = #selector(downloadClicked(_:))
        content.toggle.target = self
        content.toggle.action = #selector(toggleMore(_:))
        content.tags.onChange = { [weak self] names in self?.tagsEdited(names) }

        actionsBar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(actionsBar)

        summaryTitle.font = .systemFont(ofSize: NSFont.systemFontSize + 2, weight: .semibold)
        summarySize.textColor = .secondaryLabelColor
        summaryStack.orientation = .vertical
        summaryStack.alignment = .centerX
        summaryStack.spacing = 4
        summaryStack.translatesAutoresizingMaskIntoConstraints = false
        summaryStack.addArrangedSubview(summaryTitle)
        summaryStack.addArrangedSubview(summarySize)
        root.addSubview(summaryStack)

        emptyLabel.textColor = .tertiaryLabelColor
        emptyLabel.font = .systemFont(ofSize: NSFont.systemFontSize + 2)
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(emptyLabel)

        // The pane's own parts are tied to it; what scrolls is set out by frame (`layoutContent`).
        let safe = root.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: safe.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: actionsBar.topAnchor),
            actionsBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            actionsBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            actionsBar.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            actionsBar.heightAnchor.constraint(equalToConstant: PreviewMetrics.barHeight),
            summaryStack.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            summaryStack.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            summaryStack.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -20),
            emptyLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor),
        ])
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)), name: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView)
        view = root
        showRows()
        applyMode()
        // "Show More" pressed in another window's preview shows more here too.
        services.settings.observe(self) { [weak self] settings in
            guard let self else { return }
            // Lines switched on or off in Preview Options: the item shown is filled in again.
            if let last = self.lastFill, Set(last.details.kind.flatMap { settings.previewHiddenLines[$0] } ?? []) != self.hiddenShown {
                self.fill(name: last.name, details: last.details)
            }
            guard settings.previewShowsMore != self.rowsShowMore else { return }
            self.showRows()
        }
    }

    public override func viewDidLayout() {
        super.viewDidLayout()
        layoutContent()
    }

    /// Sets out everything that scrolls, for the pane's width and height now.
    private func layoutContent() {
        guard isViewLoaded, !scrollView.isHidden else { return }
        let width = scrollView.contentView.bounds.width
        let scale = view.window?.backingScaleFactor ?? 2
        // (The whole pane's height, the part behind the toolbar included, is what Finder's box follows.)
        let height = content.arrange(width: width, paneHeight: view.bounds.height, scale: scale)
        let wanted = NSSize(width: width, height: height)
        if content.frame.size != wanted { content.setFrameSize(wanted) }
        placeholderIcon.frame = content.box.bounds
        showLineOverActions()
    }

    @objc private func scrolled(_ notification: Notification) {
        showLineOverActions()
    }

    /// The thin line over the row of actions is there while lines of "Information" run under the row's
    /// edge. (Finder's is: with only "Tags" under the edge its window showed none, with lines cut it did.)
    private func showLineOverActions() {
        let clip = scrollView.contentView
        let linesEnd = content.rows.last?.frame.maxY ?? 0
        actionsBar.line.isHidden = linesEnd - clip.bounds.maxY < 0.5
    }

    /// Shows the parts that belong to the mode and hides the others.
    private func applyMode() {
        guard isViewLoaded else { return }
        var showsSingle = false
        var showsSeveral = false
        switch mode {
        case .empty: break
        case .single: showsSingle = true
        case .summary: showsSeveral = true
        }
        scrollView.isHidden = !showsSingle
        actionsBar.isHidden = !showsSingle
        summaryStack.isHidden = !showsSeveral
        emptyLabel.isHidden = showsSingle || showsSeveral
        if showsSingle { view.needsLayout = true }
    }

    // MARK: PreviewComponent

    /// Whether the pane shows the gallery's form (see `PreviewContentView.isGalleryForm`).
    var isGalleryForm: Bool { content.isGalleryForm }

    public func setGalleryForm(_ isGallery: Bool) {
        guard isGallery != content.isGalleryForm else { return }
        content.isGalleryForm = isGallery
        guard !isClosed else { return }
        // What is shown is shown again in the other form.
        if let item = shownItem, case .single = mode {
            mode = .empty
            showSingle(item)
        }
        view.needsLayout = true
    }

    /// Replaces what is shown: one item's preview and details, a summary for several, the empty state
    /// for none. Does nothing once the preview has been closed.
    public func show(_ items: [FileItem]) {
        guard !isClosed else { return }
        _ = view
        generation += 1
        detailsTask?.cancel()
        detailsTask = nil
        if items.count == 1, let item = items.first {
            showSingle(item)
        } else if items.isEmpty {
            mode = .empty
            shownItem = nil
            surface?.item = nil
            applyMode()
            forgetLines()
        } else {
            showSummary(items)
            forgetLines()
        }
    }

    /// Nothing, or several items, are shown: Preview Options has nothing to offer.
    private func forgetLines() {
        lastFill = nil
        hiddenShown = []
        offer(nil)
    }

    /// Says what Show Preview Options offers now, when that changed.
    private func offer(_ options: (kind: String, captions: [String])?) {
        guard options?.kind != previewOptions?.kind || options?.captions != previewOptions?.captions else { return }
        previewOptions = options
        NotificationCenter.default.post(name: .previewOptionsDidChange, object: self)
    }

    /// Lets go of the preview view for good. The first call closes it; later calls, and every `show`
    /// after, do nothing.
    public func close() {
        guard !isClosed else { return }
        isClosed = true
        generation += 1
        detailsTask?.cancel()
        detailsTask = nil
        surface?.item = nil
        surface?.close()
    }

    private func showSingle(_ item: FileItem) {
        let isNewItem = mode != .single(item.url)
        mode = .single(item.url)
        shownItem = item
        // A file that is only in the cloud is not handed to the preview view: a preview is made by
        // reading the file, and reading it would fetch it. Its icon stands in, as in Finder.
        let isOnlyInCloud = item.cloud?.download == .notDownloaded
        if content.isGalleryForm {
            // The item is large in the gallery itself: here only its icon, beside its name.
            surface?.item = nil
            let icons = services.icons
            let scale = view.window?.backingScaleFactor ?? 2
            // (The icon loaded before is shown at once: the kind's icon first made every application flash
            // the generic one while moving along the strip.)
            content.headerIcon.image = icons.cachedIcon(for: item, pointSize: PreviewMetrics.galleryIcon, scale: scale) ?? icons.typeIcon(for: item)
            let wanted = item.url
            Task { [weak self] in
                let icon = await icons.icon(for: item, pointSize: PreviewMetrics.galleryIcon, scale: scale)
                guard let self, let icon, self.shownItem?.url == wanted, self.content.isGalleryForm else { return }
                self.content.headerIcon.image = icon
            }
        } else if isOnlyInCloud {
            surface?.item = nil
            // Its kind's icon at once, then the picture of its contents that the system keeps for files
            // in iCloud (the one its row shows), as large as the box: Finder shows that picture too.
            // (Explorer showed only the icon: every PDF and photo that was not on the Mac looked alike.)
            placeholderIcon.imageScaling = .scaleProportionallyDown
            placeholderIcon.image = services.icons.typeIcon(for: item)
            showThumbnail(of: item)
        } else {
            let surface = installedSurface()
            if surface.item != item.url {
                surface.item = item.url
            }
        }
        surface?.view.isHidden = isOnlyInCloud || content.isGalleryForm
        placeholderIcon.isHidden = !isOnlyInCloud || content.isGalleryForm
        content.downloadButton.isHidden = !isOnlyInCloud || content.isGalleryForm
        showActions(PreviewAction.actions(for: item))
        if isNewItem {
            // Another item starts at its top, and with the lines it has itself.
            briefLines = []
            fullLines = []
            isFirstFill = true
            showRows()
            content.scroll(.zero)
        }
        fill(name: item.displayName, details: PreviewDetails(kind: item.kind, size: item.size, created: item.created,
                                                             modified: item.modified, lastOpened: item.lastOpened, tags: item.tags,
                                                             brief: briefLines, full: fullLines))
        applyMode()

        let asked = generation
        let reader = self.reader
        let url = item.url
        let name = item.displayName
        let known = item
        detailsTask = Task { [weak self] in
            let read = await reader.details(of: url)
            guard let self, self.generation == asked else { return }
            // What the disk says now replaces what the listing knew; what could not be read stays.
            var details = PreviewDetails(
                kind: read.kind ?? known.kind, size: read.size ?? known.size, created: read.created ?? known.created,
                modified: read.modified ?? known.modified, lastOpened: read.lastOpened ?? known.lastOpened,
                tags: read.tags ?? known.tags, brief: read.brief, full: read.full)
            self.fill(name: name, details: details)
            // A bundle (a framework, an application) has its files added up, as Finder's preview shows
            // "Folder - 3 KB" for a framework (2026-11-26): after everything else, remembered, and stopped
            // when another item is shown.
            guard details.size == nil, known.isDirectory, known.contentType?.conforms(to: .bundle) == true else { return }
            let size = await reader.bundleSize(of: known)
            guard self.generation == asked, let size else { return }
            details.size = size
            self.fill(name: name, details: details)
        }
    }

    private func showSummary(_ items: [FileItem]) {
        mode = .summary(count: items.count)
        shownItem = nil
        // No preview view per item: several items get words only.
        surface?.item = nil
        summaryTitle.stringValue = "\(items.count) items"
        // The sizes the listing knows are added up at once; only files it has no size for are read.
        let files = items.filter { !$0.isDirectory }
        let known = files.compactMap(\.size)
        let knownTotal = known.reduce(0, +)
        summarySize.stringValue = known.isEmpty ? Self.unknown : Self.sizeText(knownTotal)
        applyMode()

        let unread = files.filter { $0.size == nil }.map(\.url)
        guard !unread.isEmpty else { return }
        let asked = generation
        let reader = self.reader
        detailsTask = Task { [weak self] in
            let read = await reader.totalSize(ofFilesAmong: unread)
            guard let self, self.generation == asked, let read else { return }
            self.summarySize.stringValue = Self.sizeText(knownTotal + read)
        }
    }

    /// What Show Preview Options offers for the item previewed (`PreviewComponent`).
    public private(set) var previewOptions: (kind: String, captions: [String])?
    /// What was last filled in, and the lines that were switched off then.
    private var lastFill: (name: String, details: PreviewDetails)?
    private var hiddenShown: Set<String> = []

    private func fill(name: String, details: PreviewDetails) {
        content.name = name
        content.kindLabel.stringValue = Self.kindText(kind: details.kind, size: details.size)
        // The same file with another date of change: it was written again (turned, marked up, saved by
        // its app), and its picture is drawn again.
        if let before = dates.modified, let now = details.modified, before != now, !isFirstFill {
            surface?.refresh()
        }
        isFirstFill = false
        dates = (details.created, details.modified, details.lastOpened)
        createdRow.date = details.created
        modifiedRow.date = details.modified
        // The date last opened is one of the system's lines; a reader that gives only the date (a listing,
        // a volume Spotlight does not index) gets the line all the same.
        var brief = details.brief, full = details.full
        if let opened = details.lastOpened {
            let line = PreviewDetails.Line(caption: Self.lastOpenedCaption, date: opened)
            if !brief.contains(where: { $0.caption == line.caption }) { brief.insert(line, at: 0) }
            if !full.contains(where: { $0.caption == line.caption }) { full.insert(line, at: 0) }
        }
        // View > Show Preview Options: what it offers for this kind of file, and the lines switched off.
        lastFill = (name, details)
        offer(full.isEmpty ? nil : details.kind.map { (kind: $0, captions: full.map(\.caption)) })
        let hidden = Set(details.kind.flatMap { services.settings.current.previewHiddenLines[$0] } ?? [])
        if !hidden.isEmpty {
            brief.removeAll { hidden.contains($0.caption) }
            full.removeAll { hidden.contains($0.caption) }
        }
        hiddenShown = hidden
        if brief != briefLines || full != fullLines || content.rows.isEmpty {
            briefLines = brief
            fullLines = full
            showRows()
        }
        showTags(details.tags ?? [])
        view.needsLayout = true
    }

    /// The picture the system keeps of a file that is only in iCloud, in place of its kind's icon.
    private func showThumbnail(of item: FileItem) {
        let asked = generation
        let icons = services.icons
        let side = max(content.box.bounds.width, 256)
        let scale = view.window?.backingScaleFactor ?? 2
        Task { [weak self] in
            let picture = await icons.thumbnail(for: item, pointSize: CGSize(width: side, height: side), scale: scale)
            guard let self, self.generation == asked, let picture else { return }
            self.placeholderIcon.imageScaling = .scaleProportionallyUpOrDown
            self.placeholderIcon.image = picture
        }
    }

    /// The lines of the state shown: Created and Modified, then the system's short list for the kind
    /// ("Show More" offered) or its full one ("Show Less" offered). The toggle is offered only when the
    /// full list has something the short one has not.
    private func showRows() {
        let offersMore = fullLines != briefLines
        let lines = showsMore && offersMore ? fullLines : briefLines
        rowsShowMore = showsMore
        moreRows = lines.map(PreviewInfoRow.init(line:))
        content.hasOnlyTheDates = lines.allSatisfy { $0.caption == Self.lastOpenedCaption }
        content.setRows([createdRow, modifiedRow] + moreRows)
        content.toggleTitle = showsMore ? "Show Less" : "Show More"
        content.showsToggle = offersMore
        if isViewLoaded { view.needsLayout = true }
    }

    @objc private func toggleMore(_ sender: Any?) {
        showsMore.toggle()
        showRows()
    }

    // MARK: Tags

    /// The item's tags, each in its colour.
    private func showTags(_ names: [String]) {
        content.tags.shown = names.map { PreviewTagsView.Tag(name: $0, labelNumber: services.tagColors.labelNumber(forTag: $0)) }
    }

    /// The field under "Tags" was changed: the item gets the tags it holds.
    private func tagsEdited(_ names: [String]) {
        guard case .single(let url) = mode, names != content.tags.shown.map(\.name) else { return }
        showTags(names)
        let operations = services.operations
        let feedback = services.feedback
        Task {
            do throws(FileChangeError) {
                try await operations.changeTags(.set(names), of: [url])
            } catch {
                feedback.errorSound()
            }
        }
    }

    // MARK: Actions

    /// The places in `actions` of the ones with a button of their own in the row: the first two, not
    /// counting what Finder keeps under "More…" (a PDF's row is Markup and More…, as measured in Finder).
    private static func buttonPlaces(in actions: [PreviewAction]) -> [Int] {
        Array(actions.indices.filter { !actions[$0].staysUnderMore }.prefix(2))
    }

    /// The row of actions: the first two of the item's, then "More…", which lists the others.
    private func showActions(_ new: [PreviewAction]) {
        // While Option is held, Rotate Left is Rotate Right, as in Finder's row.
        let turnsRight = turnsRight
        func title(_ action: PreviewAction) -> String { action == .rotateLeft && turnsRight ? "Rotate Right" : action.title }
        func symbol(_ action: PreviewAction) -> String { action == .rotateLeft && turnsRight ? "rotate.right" : action.symbol }
        let places = Self.buttonPlaces(in: new)
        let titles = places.map { title(new[$0]) } + ["More…"]
        actions = new
        guard titles != actionsBar.buttons.map(\.title) else { return }
        var buttons: [PreviewActionButton] = []
        for index in places {
            let action = new[index]
            let button = PreviewActionButton(title: title(action), symbol: symbol(action))
            button.target = self
            button.action = #selector(actionClicked(_:))
            button.tag = index
            buttons.append(button)
        }
        let more = PreviewActionButton(title: "More…", symbol: "ellipsis.circle")
        more.target = self
        more.action = #selector(moreClicked(_:))
        buttons.append(more)
        actionsBar.setButtons(buttons)
    }

    /// True while the Option key is held: Rotate Left turns to the right instead.
    private(set) var turnsRight = false

    /// The window tells the preview when the Option key goes down or up (`PreviewComponent`).
    public func optionKeyChanged(_ isHeld: Bool) {
        guard isHeld != turnsRight else { return }
        turnsRight = isHeld
        showActions(actions)
    }

    /// The menu of "More…": the item's further actions, and "Customize…".
    func moreMenu() -> NSMenu {
        let menu = NSMenu()
        let withButtons = Self.buttonPlaces(in: actions)
        for (index, action) in actions.enumerated() where !withButtons.contains(index) {
            let item = NSMenuItem(title: action.title, action: #selector(actionClicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            menu.addItem(item)
        }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        let customize = NSMenuItem(title: "Customize…", action: #selector(customizeClicked(_:)), keyEquivalent: "")
        customize.target = self
        menu.addItem(customize)
        return menu
    }

    @objc private func moreClicked(_ sender: Any?) {
        guard let button = sender as? NSView else { return }
        services.windows.popUp(moreMenu(), at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
    }

    @objc private func customizeClicked(_ sender: Any?) {
        services.workspace.openQuickActionSettings()
    }

    @objc func actionClicked(_ sender: Any?) {
        guard case .single(let url) = mode, let index = (sender as? any NSValidatedUserInterfaceItem)?.tag ?? (sender as? NSControl)?.tag,
              actions.indices.contains(index) else { return }
        let action = actions[index]
        guard shownItem?.cloud?.download == .notDownloaded else {
            perform(action, on: url)
            return
        }
        // A file that is only in iCloud is fetched first, as Finder does; the action follows when it is here.
        let workspace = services.workspace
        let feedback = services.feedback
        workspace.startDownloading(url)
        actionTask = Task { [weak self] in
            guard await workspace.whenDownloaded(url) else {
                feedback.errorSound()
                return
            }
            // Still the file shown: the action was asked of this one.
            guard let self, case .single(let shown) = self.mode, shown == url else { return }
            self.perform(action, on: url)
        }
    }

    /// The action waiting for its file to arrive from iCloud (for tests).
    private(set) var actionTask: Task<Void, Never>?

    /// Does one of the actions to the file shown.
    func perform(_ action: PreviewAction, on url: URL) {
        let operations = services.operations
        let feedback = services.feedback
        switch action {
        case .rotateLeft:
            let clockwise = turnsRight
            Task {
                do throws(FileChangeError) {
                    try await operations.rotate([url], clockwise: clockwise)
                } catch {
                    feedback.errorSound()
                }
            }
        case .createPDF:
            Task {
                do throws(FileChangeError) {
                    _ = try await operations.createPDF(from: [url])
                } catch {
                    feedback.errorSound()
                }
            }
        case .markup:
            if !services.workspace.markUp(url, over: view.window) { feedback.errorSound() }
        case .convertImage:
            let window = view.window
            let services = services
            Task {
                guard let choice = await ConvertImageSheet.ask(services: services, in: window) else { return }
                do throws(FileChangeError) {
                    _ = try await operations.convertPictures([url], to: choice.format, size: choice.size, keepsDetails: choice.keepsDetails)
                } catch {
                    feedback.errorSound()
                }
            }
        case .removeBackground:
            Task {
                do throws(FileChangeError) {
                    _ = try await operations.removeBackgrounds(of: [url])
                } catch {
                    feedback.errorSound()
                }
            }
        case .trim:
            TrimWindowController.begin(url, services: services)
        case .addPassword:
            let window = view.window
            let services = services
            Task {
                guard let password = await PasswordSheet.ask(services: services, in: window) else { return }
                do throws(FileChangeError) {
                    _ = try await operations.lockPDFs([url], password: password)
                } catch {
                    feedback.errorSound()
                }
            }
        }
    }

    /// The cloud beside the name: the file is fetched from iCloud.
    @objc private func downloadClicked(_ sender: Any?) {
        guard case .single(let url) = mode else { return }
        services.workspace.startDownloading(url)
    }

    /// The preview view, made on first use and put into its box.
    private func installedSurface() -> any PreviewSurface {
        if let surface { return surface }
        let made = makeSurface()
        content.box.content = made.view
        surface = made
        return made
    }
}

/// What can be done to the file shown from under its preview: Finder's Quick Actions that Explorer has.
/// (Finder's own, in its order: Rotate Left, Markup, Trim, Create PDF, Convert Image, Remove Background.
/// For a PDF also Add Password, the system's own "Encrypt PDF Documents".)
enum PreviewAction: Equatable {
    case rotateLeft
    case markup
    case trim
    case createPDF
    case convertImage
    case removeBackground
    case addPassword

    var title: String {
        switch self {
        case .rotateLeft: return "Rotate Left"
        case .markup: return "Markup"
        case .createPDF: return "Create PDF"
        case .convertImage: return "Convert Image"
        case .removeBackground: return "Remove Background"
        case .trim: return "Trim"
        case .addPassword: return "Add Password"
        }
    }

    /// True for an action that has no button of its own in the row under a preview: it is under "More…".
    var staysUnderMore: Bool { self == .addPassword }

    var symbol: String {
        switch self {
        case .rotateLeft: return "rotate.left"
        case .markup: return "pencil.tip.crop.circle"
        case .createPDF: return "doc"
        case .convertImage: return "photo.on.rectangle.angled"
        case .removeBackground: return "circle.rectangle.filled.pattern.diagonalline"
        case .trim: return "timeline.selection"
        case .addPassword: return "lock.doc"
        }
    }

    /// The actions for an item, in Finder's order: a picture can be turned, marked up and made into a PDF,
    /// a PDF can be marked up. The same for a file that is only in iCloud (it is fetched when one is chosen).
    static func actions(for item: FileItem) -> [PreviewAction] {
        guard !item.isDirectory, let type = item.contentType else { return [] }
        if type.conforms(to: .image) { return [.rotateLeft, .markup, .createPDF, .convertImage, .removeBackground] }
        if type.conforms(to: .pdf) { return [.markup, .addPassword] }
        // A movie can be turned and trimmed, a sound trimmed: the kinds that can be written again without
        // encoding them anew (.mov, .mp4, .m4v; .m4a).
        if MovieEdits.writableType(of: item.url) != nil {
            if type.conforms(to: .movie) || type.conforms(to: .video) { return [.rotateLeft, .trim] }
            if type.conforms(to: .audio) { return [.trim] }
        }
        return []
    }
}
