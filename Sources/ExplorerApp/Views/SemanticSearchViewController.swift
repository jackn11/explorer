import AppKit
import ExplorerCore
import ExplorerSystem

/// Semantic Search (the sidebar's row under Recents; an experiment, 2026-11-26): what is typed here is
/// looked for by meaning in the documents of a few folders, and the files whose passages come closest are
/// listed, best first, each with the start of the passage that matched.
///
/// A page of its own, like AirDrop and Network: the list is ranked by closeness, which no file view sorts
/// by. The selected matches are files to the rest of the window, so the preview, Quick Look, Get Info and
/// Copy Path work on them, and a double-click or Return opens them.
public final class SemanticSearchViewController: NSViewController, BrowserContentView, NSTableViewDataSource,
    NSTableViewDelegate, NSSearchFieldDelegate {
    enum Wording {
        static let placeholder = "Search by meaning"
        static let noService = "Semantic search isn’t set up in this copy of Explorer."
        static let noModel = "Apple’s language model isn’t on this Mac, so nothing can be searched by meaning."
        static let empty = "Type what you’re looking for, in your own words."
        static let nothing = "Nothing close to that was found."
        static let far = "No close matches"
        static let downloading = "Getting the search model, once. Semantic Search reads your documents as soon as it’s in."
    }

    public weak var delegate: (any BrowserContentDelegate)?
    public var viewController: NSViewController { self }
    public private(set) var location: Location = .semanticSearch
    public var sort = SortRule(key: .name)
    public var showsHidden = false

    private let services: AppServices
    private(set) var matches: [SemanticMatch] = []
    private(set) var status = SemanticIndexStatus()
    let field = NSSearchField()
    let statusLabel = NSTextField(labelWithString: "")
    /// Opens the window of the folders read, where they are chosen (`SemanticFoldersWindowController`).
    let foldersButton = NSButton(title: "Folders…", target: nil, action: nil)
    let table = SemanticTableView()
    let scrollView = NSScrollView()
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    /// The search or the build under way; tests wait for them.
    private(set) var searching: Task<Void, Never>?
    private(set) var building: Task<Void, Never>?
    private var pending: Task<Void, Never>?
    /// Hears the index change by itself (a background update, a transcript made).
    private var listening: Task<Void, Never>?
    /// What the index was when the matches listed were looked for.
    private var shownRevision = -1
    private var generation = 0
    /// How long typing has to pause before the search runs.
    var delay: Duration = .milliseconds(200)

    public init(services: AppServices) {
        self.services = services
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }

    public override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 760, height: 480))
        field.placeholderString = Wording.placeholder
        field.sendsWholeSearchString = true
        field.delegate = self
        field.target = self
        field.action = #selector(fieldCommitted(_:))
        field.setAccessibilityLabel("Semantic search")
        field.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        // Right of the name, where the file is: the full path of its folder, as the address bar writes paths.
        for (id, title, width) in [("name", "Name", 240.0), ("path", "Path", 260.0), ("passage", "Passage", 380.0), ("match", "Match", 56.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            column.minWidth = id == "match" ? 50 : 100
            // Name, path and passage share the room the page has; the score keeps its width.
            column.resizingMask = id == "match" ? .userResizingMask : [.autoresizingMask, .userResizingMask]
            table.addTableColumn(column)
        }
        table.style = .inset
        table.rowHeight = 24
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        // Matches can be dragged to other apps. (A table lets nothing leave the app until it is told to.)
        table.setDraggingSourceOperationMask(FileDrags.allowedOutsideTheApp, forLocal: false)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openClicked(_:))
        table.onOpen = { [weak self] in self?.openSelection() }
        table.onMenu = { [weak self] in
            guard let self, !self.selectedItems.isEmpty else { return nil }
            return self.delegate?.content(self, menuFor: self.selectedItems)
        }
        table.setAccessibilityLabel("Matches")
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        messageLabel.alignment = .center
        messageLabel.font = .systemFont(ofSize: 13)
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.translatesAutoresizingMaskIntoConstraints = false

        foldersButton.bezelStyle = .inline
        foldersButton.controlSize = .small
        foldersButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        foldersButton.target = self
        foldersButton.action = #selector(chooseFolders(_:))
        foldersButton.translatesAutoresizingMaskIntoConstraints = false
        for view in [field, statusLabel, foldersButton, scrollView, messageLabel] as [NSView] { root.addSubview(view) }
        let safe = root.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: safe.topAnchor, constant: 12),
            field.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            field.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            statusLabel.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 8),
            statusLabel.leadingAnchor.constraint(equalTo: field.leadingAnchor, constant: 2),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: foldersButton.leadingAnchor, constant: -8),
            foldersButton.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            foldersButton.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            // The list ends where the bars along the window's foot begin (the path strip, the status bar), as
            // the column view's does. Run on under them, its rows showed through the path strip, words over
            // words: the system fades a list under such a strip only when the window starts on the page,
            // never when the page replaces a folder's view, which is how it is reached (seen in hidden
            // pictures of both).
            scrollView.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            messageLabel.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            messageLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            messageLabel.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 24),
            messageLabel.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -24),
        ])
        view = root
        render()
    }

    /// The width the columns were last fitted to.
    private var fittedWidth: CGFloat = 0

    /// The columns fit the page's width, whatever the window's: Name, Path and Passage share it, the score
    /// keeps its own. (Their first widths add up to more than a window of the usual size has beside the
    /// sidebar, and the table, wider than the page, ran off its right edge: the passages cut by the window,
    /// the scores out of sight. Seen in a picture of the page, 2026-11-27.)
    public override func viewDidLayout() {
        super.viewDidLayout()
        let width = scrollView.contentView.bounds.width
        guard width > 0, abs(width - fittedWidth) > 0.5 else { return }
        fittedWidth = width
        table.sizeToFit()
    }

    // MARK: BrowserContentView

    public func show(_ location: Location, selecting urls: [URL]) {
        loadViewIfNeeded()
        self.location = .semanticSearch
        listen()
        refreshStatus(buildingIfEmpty: true)
        delegate?.contentSummaryDidChange(self)
    }

    /// The selected matches, as files.
    public var selectedItems: [FileItem] {
        table.selectedRowIndexes.compactMap { matches.indices.contains($0) ? Self.item(for: matches[$0].url) : nil }
    }

    static func item(for url: URL) -> FileItem {
        FileItem(url: url, name: url.lastPathComponent, displayName: FileNames.shown(url.lastPathComponent))
    }

    public var summary: ContentSummary {
        ContentSummary(state: .loaded, itemCount: matches.count, selectedCount: table.numberOfSelectedRows)
    }

    public func select(_ urls: [URL]) {}
    public func focus() { view.window?.makeFirstResponder(field) }

    /// Puts words into the field and looks for them: for whoever brings the user here with something
    /// already typed elsewhere (the toolbar's button beside the search field does, with what that field
    /// holds). Empty words leave the field as it is. The field takes the keyboard either way.
    public func take(query: String) {
        loadViewIfNeeded()
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty {
            pending?.cancel()
            field.stringValue = words
            search(words)
        }
        focus()
    }
    public func screenFrame(for url: URL) -> NSRect? { nil }
    public func displayedIcon(for url: URL) -> NSImage? { nil }
    public func handleKey(_ event: NSEvent) -> Bool { false }

    public func close() {
        generation += 1
        pending?.cancel()
        searching?.cancel()
        listening?.cancel()
        listening = nil
    }

    /// Follows the index as it changes by itself: the line under the field says what it holds and how far
    /// an update or the transcripts are, and when it holds something new the words are looked for again
    /// (what was selected stays selected where it is still listed).
    private func listen() {
        guard listening == nil, let service = services.semanticSearch else { return }
        let changes = service.changes()
        listening = Task { [weak self] in
            for await status in changes {
                guard let self else { return }
                self.heard(status)
            }
        }
    }

    func heard(_ new: SemanticIndexStatus) {
        status = new
        render()
        if !new.isBuilding, new.revision != shownRevision, !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            search(field.stringValue)
        }
    }

    // MARK: The index

    /// Reads what the index holds; an empty one is built at once (the first time the page is shown).
    private func refreshStatus(buildingIfEmpty: Bool) {
        guard let service = services.semanticSearch else {
            render()
            return
        }
        Task { [weak self] in
            let status = await service.status()
            guard let self else { return }
            self.status = status
            self.render()
            guard status.modelAvailable, self.building == nil else { return }
            // A build that is already running (another window started it) is joined, so that this page
            // shows how far it is; an empty index is built the first time the page is shown; and an index
            // that is there is brought up to date with what has changed in the folders since, quietly.
            if status.isBuilding || (buildingIfEmpty && status.passages == 0) {
                self.build(fresh: false)
            } else if buildingIfEmpty {
                self.build(fresh: false, quietly: true)
            }
        }
    }

    /// Brings the index up to date (or, with `fresh`, reads everything anew), saying how far it is; the
    /// words typed are searched for again when it is done. `quietly` leaves the line as it is until
    /// something turns out to have changed.
    func build(fresh: Bool, quietly: Bool = false) {
        guard let service = services.semanticSearch, building == nil else { return }
        if !quietly {
            status.isBuilding = true
            render()
        }
        // What the reading reports from its own threads is shown from the main one.
        let report: @Sendable (SemanticIndexStatus) -> Void = { [weak self] progress in
            Task { @MainActor in
                guard let self, self.building != nil else { return }
                self.status = progress
                self.render()
            }
        }
        let held = status.revision
        building = Task { [weak self] in
            let done = await service.build(fresh: fresh, onProgress: report)
            guard let self else { return }
            self.building = nil
            self.status = done
            self.render()
            // The words are looked for again only when the index is not what it was. (Every time the page
            // is shown the index is brought up to date; looking again after an update that changed nothing
            // reloaded the list a moment after it appeared, and what had been selected was not any more:
            // found in review, 2026-11-26.)
            if done.revision != held, done.revision != self.shownRevision { self.search(self.field.stringValue) }
        }
    }

    /// The line under the field: what is indexed, or how far the indexing is.
    /// The folders are chosen in a window of their own, which holds nothing else.
    @objc func chooseFolders(_ sender: Any?) {
        SemanticFoldersWindowController.show(services: services)
    }

    /// The line itself, kept short: how many documents are indexed, or how far the indexing is. The whole of
    /// it (`statusLine`: the folders, how long it took, what was left out, what is being transcribed) is its
    /// tooltip.
    static func shortStatus(_ status: SemanticIndexStatus) -> String {
        if let fraction = status.modelDownload { return "Getting the search model… \(Int(fraction * 100))%" }
        if status.isBuilding, !(status.changedOnly && status.filesFound == 0) {
            if status.filesFound == 0 { return "Looking for documents…" }
            return "Indexing \(status.filesRead.formatted(.number)) of \(status.filesFound.formatted(.number))…"
        }
        if let fraction = status.pictureModelDownload { return "Getting the picture model… \(Int(fraction * 100))%" }
        guard status.passages > 0 else { return "Nothing indexed yet" }
        return status.files == 1 ? "1 document" : "\(status.files.formatted(.number)) documents"
    }

    static func statusLine(_ status: SemanticIndexStatus, folders: [URL]) -> String {
        if let fraction = status.modelDownload {
            return "Downloading the search model, once (about 200 MB): \(Int(fraction * 100))%."
        }
        let fallback = status.modelDownloadFailed
            ? " The search model could not be downloaded, so Apple’s general model is used until Explorer starts again." : ""
        return statusSentence(status, folders: folders) + fallback + pictures(status)
    }

    /// What the tooltip says of pictures read by what they show: how far the picture model's download is,
    /// that it waits for a connection that does not cost, that it failed, or how many pictures and videos
    /// are read that way; "" when none are.
    static func pictures(_ status: SemanticIndexStatus) -> String {
        if let fraction = status.pictureModelDownload {
            return " Downloading the picture model, once (about 660 MB): \(Int(fraction * 100))%."
        }
        if status.pictureModelWaits {
            return " The picture model is downloaded once this Mac is off a phone’s hotspot and Low Data Mode; until then pictures are found by their words."
        }
        if status.pictureModelDownloadFailed {
            return " The picture model could not be downloaded yet, so pictures are found by their words for now."
        }
        guard status.pictures > 0 else { return "" }
        return status.pictures == 1 ? " 1 picture or video found by what it shows." : " \(status.pictures.formatted(.number)) pictures and videos found by what they show."
    }

    private static func statusSentence(_ status: SemanticIndexStatus, folders: [URL]) -> String {
        let places = folders.map { FileNames.shown($0.lastPathComponent) }.joined(separator: ", ")
        // While only what changed is read, the line stays as it is unless something did change.
        if status.isBuilding, !(status.changedOnly && status.filesFound == 0) {
            if status.filesFound == 0 { return "Looking for documents in \(places)…" }
            let what = status.changedOnly ? "new or changed documents" : "documents"
            return "Reading \(status.filesRead) of \(status.filesFound) \(what) in \(places)…"
        }
        guard status.passages > 0 else { return "Nothing indexed yet in \(places)." }
        let seconds = status.seconds < 10 ? String(format: "%.1f", status.seconds) : String(Int(status.seconds.rounded()))
        let model = status.model.isEmpty ? "" : " Model: \(status.model)."
        let leftOut = status.filesLeftOut > 0
            ? " \(status.filesLeftOut.formatted(.number)) older documents left out (the most recent are read)." : ""
        return "\(status.files.formatted(.number)) documents, \(status.passages.formatted(.number)) passages from \(places), indexed in \(seconds) seconds."
            + leftOut + transcribing(status) + model
    }

    /// " Transcribing 2 videos and 1 recording…" while what is said in them is being written out; "" otherwise.
    static func transcribing(_ status: SemanticIndexStatus) -> String {
        func counted(_ count: Int, _ one: String, _ many: String) -> String? {
            count == 0 ? nil : "\(count) \(count == 1 ? one : many)"
        }
        let parts = [counted(status.videosWaiting, "video", "videos"), counted(status.recordingsWaiting, "recording", "recordings")].compactMap { $0 }
        return parts.isEmpty ? "" : " Transcribing " + parts.joined(separator: " and ") + "…"
    }

    private func render() {
        guard isViewLoaded else { return }
        guard let service = services.semanticSearch else {
            statusLabel.stringValue = ""
            statusLabel.toolTip = nil
            field.isEnabled = false
            show(message: Wording.noService)
            return
        }
        field.isEnabled = status.modelAvailable
        guard status.modelAvailable else {
            statusLabel.stringValue = ""
            statusLabel.toolTip = nil
            show(message: Wording.noModel)
            return
        }
        // When even the best match is far from what was asked, the line says so in place of the counts.
        statusLabel.stringValue = matches.first.map(isFar) == true ? Wording.far : Self.shortStatus(status)
        statusLabel.toolTip = Self.statusLine(status, folders: service.folders)
        if !matches.isEmpty {
            show(message: nil)
        } else if status.modelDownload != nil {
            show(message: Wording.downloading)
        } else if status.isBuilding {
            show(message: "Reading your documents…")
        } else {
            show(message: field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty ? Wording.empty : Wording.nothing)
        }
    }

    /// Whether a match is only the nearest there is, not close to what was asked (its name is then grey).
    /// Never for a model whose scores do not tell.
    func isFar(_ match: SemanticMatch) -> Bool {
        // A file that was asked for by its name is what was asked for, however far its text is.
        guard let close = status.closeScore, !match.byName else { return false }
        return match.score < close
    }

    private func show(message: String?) {
        messageLabel.stringValue = message ?? ""
        messageLabel.isHidden = message == nil
        // A list with nothing in it is plain behind its one line of words. Striped, as a list with rows is,
        // its bands ran above and below that line, which then stood between two lines.
        let striped = message == nil
        if table.usesAlternatingRowBackgroundColors != striped {
            table.usesAlternatingRowBackgroundColors = striped
            table.needsDisplay = true
        }
    }

    // MARK: Searching

    public func controlTextDidChange(_ obj: Notification) {
        pending?.cancel()
        // (What answers a search is made ready while the question is typed.)
        services.semanticSearch?.prepareToSearch()
        let text = field.stringValue
        let delay = self.delay
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.search(text)
        }
    }

    @objc private func fieldCommitted(_ sender: Any?) {
        pending?.cancel()
        search(field.stringValue)
    }

    /// Looks for what is asked and lists the files that come closest, best first.
    func search(_ text: String) {
        generation += 1
        let asked = generation
        searching?.cancel()
        shownRevision = status.revision
        // While the first index is being made there is nothing to search; while an index is being made
        // anew, the one it replaces is searched.
        guard let service = services.semanticSearch, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !(status.isBuilding && status.passages == 0) else {
            show([])
            return
        }
        searching = Task { [weak self] in
            let found = await service.search(text, limit: 40)
            guard let self, self.generation == asked else { return }
            self.show(found)
        }
    }

    private func show(_ found: [SemanticMatch]) {
        let selected = Set(table.selectedRowIndexes.compactMap { matches.indices.contains($0) ? matches[$0].url : nil })
        matches = found
        table.reloadData()
        // The files that were selected stay selected where they are still listed.
        let rows = IndexSet(found.indices.filter { selected.contains(found[$0].url) })
        table.selectRowIndexes(rows, byExtendingSelection: false)
        render()
        if rows.count != selected.count { delegate?.contentSelectionDidChange(self) }
        delegate?.contentSummaryDidChange(self)
    }

    /// The icons of the files listed, by path: asked of the app's icon service once each, off the main
    /// thread, and put into the row when they come.
    private var icons: [String: NSImage] = [:]
    private var iconsAskedFor: Set<String> = []

    private func loadIcon(for url: URL) {
        let path = url.path
        guard iconsAskedFor.insert(path).inserted else { return }
        let service = services.icons
        let item = Self.item(for: url)
        let scale = view.window?.backingScaleFactor ?? 2
        Task { [weak self] in
            guard let image = await service.icon(for: item, pointSize: 16, scale: scale), let self else { return }
            self.icons[path] = image
            if let row = self.matches.firstIndex(where: { $0.url.path == path }), self.table.numberOfColumns > 0 {
                self.table.reloadData(forRowIndexes: [row], columnIndexes: [0])
            }
        }
    }

    // MARK: Table

    public func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, matches.indices.contains(row) else { return nil }
        let match = matches[row]
        let id = tableColumn.identifier
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView) ?? Self.makeCell(id)
        switch id.rawValue {
        case "name":
            cell.textField?.stringValue = FileNames.shown(match.url.lastPathComponent)
            cell.textField?.textColor = isFar(match) ? .secondaryLabelColor : .labelColor
            cell.textField?.toolTip = Paths.display(match.url.path)
            cell.imageView?.image = icons[match.url.path]
            loadIcon(for: match.url)
        case "path":
            cell.textField?.stringValue = Paths.display(match.url.deletingLastPathComponent().path)
            cell.textField?.textColor = .secondaryLabelColor
            cell.textField?.toolTip = Paths.display(match.url.path)
        case "passage":
            cell.textField?.stringValue = match.snippet
            cell.textField?.textColor = .secondaryLabelColor
            cell.textField?.toolTip = match.snippet
        default:
            cell.textField?.stringValue = String(format: "%.2f", match.score)
            cell.textField?.alignment = .right
            cell.textField?.textColor = .secondaryLabelColor
        }
        return cell
    }

    private static func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let label = NSTextField(labelWithString: "")
        // (A path that does not fit loses its start: the folders nearest the file stay in view.)
        switch id.rawValue {
        case "name": label.lineBreakMode = .byTruncatingMiddle
        case "path": label.lineBreakMode = .byTruncatingHead
        default: label.lineBreakMode = .byTruncatingTail
        }
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        var leading = cell.leadingAnchor
        var gap: CGFloat = 4
        if id.rawValue == "name" {
            let icon = DisplayImageView()
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(icon)
            cell.imageView = icon
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16),
                icon.heightAnchor.constraint(equalToConstant: 16),
            ])
            leading = icon.trailingAnchor
            gap = 6
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leading, constant: gap),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        delegate?.contentSelectionDidChange(self)
        delegate?.contentSummaryDidChange(self)
    }

    /// What a dragged row carries: the file.
    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        matches.indices.contains(row) ? matches[row].url as NSURL : nil
    }

    /// A drag of the page's rows is over, wherever it ended.
    public func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
                          operation: NSDragOperation) {
        dragOutEnded(operation, carrying: session.draggingPasteboard)
    }

    /// What follows a drag of the page's rows: ended on the Trash in the Dock, the dragged files go to the
    /// Trash.
    func dragOutEnded(_ operation: NSDragOperation, carrying pasteboard: NSPasteboard) {
        let trashed = FileDrags.filesDroppedOnTrash(operation: operation, pasteboard: pasteboard)
        if !trashed.isEmpty { delegate?.content(self, draggedToTrash: trashed) }
    }

    // MARK: Opening

    @objc private func openClicked(_ sender: Any?) {
        guard table.clickedRow >= 0 else { return }
        openSelection()
    }

    /// Opens the selected matches, as a double-click in a file view does.
    func openSelection() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        delegate?.content(self, open: items, modifiers: [])
    }
}

/// The table of matches: Return opens what is selected, and a right-click gets the files' own menu.
final class SemanticTableView: NSTableView {
    var onOpen: (() -> Void)?
    var onMenu: (() -> NSMenu?)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            onOpen?()
            return
        }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0, !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        return ContextMenus.shown(onMenu?())
    }
}
