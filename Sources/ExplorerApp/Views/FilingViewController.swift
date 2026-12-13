import AppKit
import ExplorerCore
import ExplorerSystem
import UniformTypeIdentifiers

/// Filing (a page of Explorer's own, in the sidebar under Semantic Search): where items were proposed to go,
/// for the user to look at and file, and the record of every change Explorer made to where items are.
///
/// Two parts. **To Review**: the proposals waiting, grouped by where they would go (a folder, a folder that
/// does not exist yet, the Trash), each with a tick, the item, where it is now, why, and who proposed it.
/// "File N Items" files what is ticked as one step that Edit > Undo takes back; what is left unticked is
/// declined and not proposed again; an item that moved or changed since it was proposed is never filed. The
/// proposals come a page at a time (`pageSize`): whole groups, never one group split over two pages, and File
/// decides the page shown, after which the next page is made from all that is waiting by then.
/// **History**: the record, newest first by day, with where each item is now, and Put Back for the selected
/// changes or for all that were made in the same go (Put Back All), which work after a restart too and are
/// written down like any change.
///
/// Nothing on this page moves anything by itself.
public final class FilingViewController: NSViewController, BrowserContentView, NSTableViewDataSource, NSTableViewDelegate,
    NSSearchFieldDelegate {
    enum Mode: Int {
        case review
        case history
    }

    enum Wording {
        static let noRecords = "Filing isn’t set up in this copy of Explorer."
        static let nothingToReview = "Nothing to review."
        static let nothingToReviewAsk = "Nothing to review. Suggest Places finds homes for loose files."
        static let noHistory = "No changes yet."
        static let nothingFound = "Nothing matches."
        static let declineNote = "Unticked suggestions are not made again."
        static let turnedDown = "Unticked before"
        static let putBack = "Put back from"
        static let suggest = "Suggest Places"
        static let done = "Done"
        static let move = "Move"
        static let anotherPlace = "Suggest Another Place"
    }

    public weak var delegate: (any BrowserContentDelegate)?
    public var viewController: NSViewController { self }
    public private(set) var location: Location = .filing
    public var sort = SortRule(key: .name)
    public var showsHidden = false

    let services: AppServices
    private(set) var mode: Mode = .review

    // The page's parts.
    let modeControl = NSSegmentedControl(labels: ["To Review", "History"], trackingMode: .selectOne, target: nil, action: nil)
    /// The right-hand end of the top row: the shown tab's own buttons, then the filter. A stack, so that a button
    /// that is hidden takes no room, and so that a page too narrow for the row drops the filter and then the buttons
    /// (each is in the right-click menu too) rather than drawing them over the switch.
    let actionRow = NSStackView()
    /// How strongly each of the row's views stays when the page narrows (the weakest goes first), and whether each
    /// belongs to what the page shows now.
    private var rowStays: [ObjectIdentifier: NSStackView.VisibilityPriority] = [:]
    private var rowHolds: [ObjectIdentifier: Bool] = [:]
    let searchField = NSSearchField()
    let infoLabel = NSTextField(labelWithString: "")
    /// What the page has to say that needs no button ("No loose files in Downloads or on the Desktop."), at the
    /// right-hand end of the line under the switch, below Suggest Places. What has a button (Undo, Show Record)
    /// is said in the banner.
    let noteLabel = NSTextField(labelWithString: "")
    let banner = NSView()
    let bannerLabel = NSTextField(labelWithString: "")
    let bannerUndo = NSButton(title: "Undo", target: nil, action: nil)
    let reviewTable = FilingTableView()
    let historyTable = FilingTableView()
    private let reviewScroll = NSScrollView()
    private let historyScroll = NSScrollView()
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    let bottomBar = NSView()
    let footLabel = NSTextField(labelWithString: "")
    let footNote = NSTextField(labelWithString: Wording.declineNote)
    let fileButton = NSButton(title: "File", target: nil, action: nil)
    let putBackButton = NSButton(title: "Put Back", target: nil, action: nil)
    /// Puts back everything made in the same go as the selected change; its title says how many ("Put Back All 6").
    let putBackAllButton = NSButton(title: "Put Back All", target: nil, action: nil)
    // Asking a model.
    let suggestButton = NSButton(title: "Suggest Places…", target: nil, action: nil)
    /// Payment and Model: how the asking is paid for, the model, suggesting automatically, the month's limit for
    /// every run, what this month has cost, and the runs.
    let optionsButton = NSButton(title: "", target: nil, action: nil)
    let progressBar = NSProgressIndicator()
    let stopButton = NSButton(title: "Stop", target: nil, action: nil)
    /// Keeps the line under the switch short enough for the progress bar and Stop beside it, while they show.
    private var progressRoom: NSLayoutConstraint?
    /// Keeps the progress bar and Stop clear of the note, while they show (hidden, they would still take its room).
    private var noteRoom: NSLayoutConstraint?

    // To Review.
    private(set) var proposals: [Proposal] = []
    /// Whether each proposal's item is still where and what it was (read off the main thread).
    private(set) var current: [String: Bool] = [:]
    /// The folders proposals name that exist now.
    private(set) var existing: Set<String> = []
    private(set) var ticked: Set<String> = []
    /// Proposals seen before, so a tick taken off stays off when the list is read again.
    private var seen: Set<String> = []
    /// A place the user gave a suggestion's item instead of the suggested one: another folder, or the Trash.
    enum Choice: Equatable {
        case folder(URL)
        case trash

        /// A choice as the records keep it.
        init?(_ chosen: ProposalStore.Chosen) {
            if chosen.trash == true {
                self = .trash
            } else if let folder = chosen.toURL {
                self = .folder(folder)
            } else {
                return nil
            }
        }
    }

    /// The user's own choices, by proposal. Any waiting suggestion can be given one, a suggestion to leave the
    /// item where it is too; a later choice replaces an earlier one. Written down as they are made, and read back
    /// when the page is made again.
    private(set) var choices: [String: Choice] = [:]
    /// The folder dialog that was opened from this page, while it is open; tests wait for it.
    private(set) var choosing: Task<Void, Never>?
    /// A press of Suggest Another Place, until its run is started; tests wait for it.
    private(set) var askingAgain: Task<Void, Never>?
    /// For each loose folder that proposals take things out of: the files in it (nil when too many to list). A
    /// folder all of whose files are being filed elsewhere goes to the Trash with the filing, emptied.
    private(set) var filesInside: [String: [String]?] = [:]
    private(set) var reviewRows: [ReviewRow] = []
    /// How many suggestions a page of To Review holds, each loose file or folder counted once: with their
    /// folders' headings, about what a window as tall as a laptop's screen shows. A group larger than that has
    /// a page of its own.
    static let pageSize = 20
    /// The suggestions on the page shown (`composePage`): whole groups, kept until File has decided them.
    private(set) var page: Set<String> = []
    /// What holds the page's suggestions together (`pageKeys`): a suggestion with nothing to decide is shown
    /// with them when it shares one.
    private var pageKeySet: Set<String> = []
    /// Suggestions the last filing (or Move to Trash) could not carry out and left as they were, their items
    /// still there. They stay on the page and are not counted against its size: counted, one of them kept every
    /// group that did not fit beside it off the page, until it was declined.
    private(set) var leftAsTheyWere: Set<String> = []
    /// Whether "Leave Where They Are" lists its files. Closed to begin with: nothing is asked about them (they
    /// stay where they are), so they are not what the page is opened for. A click on the heading opens it.
    private(set) var showsLeft = false

    // History.
    private(set) var records: [ChangeRecord] = []
    private(set) var whereabouts: [String: Whereabouts] = [:]
    private(set) var historyRows: [HistoryRow] = []

    /// The last filing done from this page, for the banner's Undo.
    var lastFiling: (run: String, stepName: String)?
    /// What the banner's button does: undo the last filing, or show the record of the last run of the assistant.
    enum BannerAction { case undo, showRecord, none }
    var bannerAction = BannerAction.undo
    /// The record of the last run of the assistant from this page.
    var lastRunFile: URL?
    /// The run of the assistant a person started. It is the app's, not this page's (`FilingRunner`): a page is
    /// made anew each time it is shown, and a run goes on, and is kept, without the page that started it.
    var runner: FilingRunner? { services.filing?.asking?.runner }
    /// This page following a run under way: ends when the run has ended and the page shows what it brought.
    var suggesting: Task<Void, Never>?
    /// What the run under way is doing, in one line.
    var suggestingLine: String { runner?.progress?.line ?? "" }
    private var proposalsObserver: NSObjectProtocol?
    private var runObserver: NSObjectProtocol?
    /// A reading for suggestions that arrived is under way, and more arrived meanwhile (`showArrivals`).
    private var arriving = false
    private var arrivedMore = false

    isolated deinit {
        for observer in [proposalsObserver, runObserver] {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
    /// Reading the records and the work this page started; tests wait for them.
    private(set) var loading: Task<Void, Never>?
    /// The work of the presses under way (`carryOut`), each after the one before it; nil when there is none.
    private(set) var working: Task<Void, Never>?
    /// A press whose work is under way or waits its turn: what it took off the page, and what is said while it is
    /// carried out.
    private struct Press {
        let number: Int
        let ids: Set<String>
        let line: String
    }
    private var presses: [Press] = []
    private var pressCount = 0
    /// True while this page tells the others what it decided: it does not read the records again for its own
    /// word (it does when its press's work is done).
    private var announcing = false
    /// Suggestions an undo brought back, not yet read: the next reading shows their page again.
    private var shownAgain: Set<String> = []
    /// Writing down ticks and unticks, one after the other; tests wait for it.
    private(set) var marking: Task<Void, Never>?
    private var generation = 0

    /// How many changes History shows at most (newest first).
    static let historyLimit = 5_000

    public init(services: AppServices) {
        self.services = services
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Rows

    /// A row of To Review: the heading of a group, or a proposal.
    enum ReviewRow: Equatable {
        case group(ReviewGroup)
        case proposal(String)
    }

    struct ReviewGroup: Equatable {
        enum Kind: Equatable {
            case move(URL)
            case trash
            case leave
        }

        let kind: Kind
        let title: String
        let isNew: Bool
        var ids: [String]
    }

    /// A row of History: the heading of a day, or a change.
    enum HistoryRow: Equatable {
        case day(String)
        case record(String)
    }

    // MARK: The view

    public override func loadView() {
        let root = FilingDropView(frame: NSRect(x: 0, y: 0, width: 900, height: 560))
        // Files dropped anywhere on the page are asked about at once.
        root.onDrop = { [weak self] urls in
            // Not while anything is asking, the user's run or Explorer's own (which holds the gate too): a drop
            // taken then was never asked about, though the page said its suggestions would show.
            guard let self, let asking = self.services.filing?.asking, !asking.gate.isTaken else { return false }
            self.suggest(for: urls)
            return true
        }
        modeControl.segmentStyle = .rounded
        modeControl.selectedSegment = 0
        modeControl.target = self
        modeControl.action = #selector(modeChosen(_:))
        modeControl.setAccessibilityLabel("Filing")
        searchField.placeholderString = "Filter"
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        infoLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.lineBreakMode = .byTruncatingTail
        infoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        noteLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        noteLabel.textColor = .labelColor
        noteLabel.alignment = .right
        noteLabel.lineBreakMode = .byTruncatingTail
        // Where the line is too short for both, the counts give way first: the note is what was just said.
        noteLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(260), for: .horizontal)
        noteLabel.setAccessibilityIdentifier("filingNote")

        // The line that says what a filing did, with its Undo.
        banner.wantsLayer = true
        banner.layer?.cornerRadius = 8
        banner.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
        banner.isHidden = true
        bannerLabel.font = .systemFont(ofSize: 12, weight: .medium)
        bannerLabel.lineBreakMode = .byTruncatingTail
        bannerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        bannerUndo.bezelStyle = .push
        bannerUndo.controlSize = .small
        bannerUndo.target = self
        bannerUndo.action = #selector(bannerClicked(_:))
        for view in [bannerLabel, bannerUndo] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            banner.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bannerLabel.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 12),
            bannerLabel.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            bannerLabel.trailingAnchor.constraint(lessThanOrEqualTo: bannerUndo.leadingAnchor, constant: -10),
            bannerUndo.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -10),
            bannerUndo.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            banner.heightAnchor.constraint(equalToConstant: 32),
        ])

        // The boxes' column says what a tick does: the item is moved when the ticked ones are filed.
        // The last column, at the page's right edge, holds each file's trash button and, for what stays where it is,
        // Suggest Another Place to its left.
        configure(reviewTable, columns: [("tick", Wording.move, 44, 44), ("name", "Name", 250, 120), ("from", "Now In", 130, 80),
                                        ("why", "Why", 300, 90), ("trash", "", 54, 54)], label: "Suggestions")
        reviewTable.tableColumns.first?.resizingMask = []
        reviewTable.tableColumns.last?.resizingMask = []
        configure(historyTable, columns: [("name", "Name", 180, 110), ("what", "What", 110, 80), ("from", "From", 90, 60),
                                         ("to", "To", 90, 60), ("now", "Now", 100, 70), ("time", "Time", 64, 56),
                                         ("why", "Why", 160, 90)], label: "Changes")
        // Name and Why share the room the page has: a wider window shows more of each name.
        for table in [reviewTable, historyTable] {
            for column in table.tableColumns where Self.growingColumns.contains(column.identifier.rawValue) {
                column.resizingMask = [.autoresizingMask, .userResizingMask]
            }
        }
        historyTable.allowsMultipleSelection = true
        reviewTable.allowsMultipleSelection = true
        reviewTable.onSpace = { [weak self] in self?.toggleTicksOfSelection() }
        historyTable.onSpace = { [weak self] in
            guard let self else { return }
            self.delegate?.contentToggleQuickLook(self)
        }
        for (scroll, table) in [(reviewScroll, reviewTable), (historyScroll, historyTable)] {
            scroll.documentView = table
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.drawsBackground = false
        }
        historyScroll.isHidden = true

        messageLabel.alignment = .center
        messageLabel.font = .systemFont(ofSize: 13)
        messageLabel.textColor = .secondaryLabelColor

        // The bar at the foot: what is ticked and File, or what can be done with the selected changes.
        footLabel.font = .systemFont(ofSize: 12, weight: .medium)
        footLabel.lineBreakMode = .byTruncatingTail
        footLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        footNote.textColor = .tertiaryLabelColor
        footNote.lineBreakMode = .byTruncatingTail
        footNote.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        fileButton.keyEquivalent = ""
        fileButton.bezelColor = .controlAccentColor
        putBackButton.toolTip = "Put the selected items back where they were"
        putBackAllButton.toolTip = "Put back everything that was filed or moved together with the selected item, and remove the folders made for it"
        for (button, action) in [(fileButton, #selector(fileTicked(_:))),
                                 (putBackButton, #selector(putBackSelected(_:))), (putBackAllButton, #selector(putBackAll(_:)))] {
            button.bezelStyle = .push
            button.controlSize = .regular
            button.target = self
            button.action = action
        }
        let separator = NSBox()
        separator.boxType = .separator
        // The bar at the foot is To Review's: what is ticked, and File. History's buttons are in the row at the top.
        for view in [footLabel, footNote, fileButton, separator] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            bottomBar.addSubview(view)
        }
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: bottomBar.topAnchor),
            separator.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor),
            footLabel.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 16),
            footLabel.topAnchor.constraint(equalTo: bottomBar.topAnchor, constant: 10),
            footNote.leadingAnchor.constraint(equalTo: footLabel.leadingAnchor),
            footNote.topAnchor.constraint(equalTo: footLabel.bottomAnchor, constant: 1),
            footLabel.trailingAnchor.constraint(lessThanOrEqualTo: fileButton.leadingAnchor, constant: -12),
            footNote.trailingAnchor.constraint(lessThanOrEqualTo: fileButton.leadingAnchor, constant: -12),
            fileButton.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -16),
            fileButton.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            bottomBar.heightAnchor.constraint(equalToConstant: 52),
        ])

        suggestButton.bezelStyle = .push
        suggestButton.target = self
        suggestButton.action = #selector(suggestClicked(_:))
        suggestButton.toolTip = "Ask a model where the loose files in Downloads and on the Desktop belong"
        optionsButton.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: FilingAskSheet.optionsTitle)
        optionsButton.imagePosition = .imageOnly
        optionsButton.isBordered = false
        optionsButton.target = self
        optionsButton.action = #selector(showPaymentAndModel(_:))
        optionsButton.toolTip = "Payment and Model: how suggestions are paid for, automatic suggestions and their limit"
        optionsButton.setAccessibilityLabel(FilingAskSheet.optionsTitle)
        progressBar.style = .bar
        progressBar.controlSize = .small
        progressBar.isIndeterminate = true
        progressBar.isHidden = true
        stopButton.bezelStyle = .push
        stopButton.controlSize = .small
        stopButton.target = self
        stopButton.action = #selector(stopSuggesting(_:))
        stopButton.isHidden = true
        // The top row's right-hand end. History's buttons are where To Review has Suggest Places: each tab shows
        // only its own, and what is hidden takes no room.
        actionRow.orientation = .horizontal
        actionRow.alignment = .centerY
        actionRow.spacing = 8
        for view in [putBackButton, putBackAllButton, suggestButton, optionsButton, searchField] as [NSView] {
            actionRow.addView(view, in: .trailing)
        }
        actionRow.setCustomSpacing(10, after: putBackAllButton)
        actionRow.setCustomSpacing(6, after: suggestButton)
        actionRow.setCustomSpacing(10, after: optionsButton)
        // In a narrow page the filter narrows first (its width is the weakest wish here), and where that is not
        // enough the row lets go of the filter, then of the buttons, the most used last. No title is cut short.
        // Both priorities are below a window's hold on its own size (500) and a divider being dragged (490): above
        // them the row would keep the window from narrowing instead of giving way.
        let searchFieldWidth = searchField.widthAnchor.constraint(equalToConstant: 220)
        searchFieldWidth.priority = NSLayoutConstraint.Priority(300)
        actionRow.setClippingResistancePriority(NSLayoutConstraint.Priority(400), for: .horizontal)
        for (view, stays) in [(suggestButton, 890), (putBackButton, 880), (optionsButton, 870), (putBackAllButton, 860),
                              (searchField, 800)] as [(NSView, Float)] {
            rowStays[ObjectIdentifier(view)] = NSStackView.VisibilityPriority(stays)
            actionRow.setVisibilityPriority(NSStackView.VisibilityPriority(stays), for: view)
        }
        for button in [putBackButton, putBackAllButton, suggestButton, optionsButton] {
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        for view in [modeControl, actionRow, infoLabel, noteLabel, progressBar, stopButton, banner, reviewScroll, historyScroll,
                     messageLabel, bottomBar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        let safe = root.safeAreaLayoutGuide
        // Stronger than the line's wish to be shown whole, weaker than the window's hold on its size (a page too
        // narrow for the bar and Stop cuts them off rather than widening the window).
        let room = stopButton.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -16)
        room.priority = NSLayoutConstraint.Priority(480)
        progressRoom = room
        // While they show, Stop keeps clear of a note at the line's end too.
        let clearOfNote = stopButton.trailingAnchor.constraint(lessThanOrEqualTo: noteLabel.leadingAnchor, constant: -12)
        clearOfNote.priority = NSLayoutConstraint.Priority(480)
        noteRoom = clearOfNote
        let bannerShown = banner.heightAnchor.constraint(equalToConstant: 32)
        bannerShown.priority = .defaultLow
        NSLayoutConstraint.activate([
            modeControl.topAnchor.constraint(equalTo: safe.topAnchor, constant: 12),
            modeControl.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            actionRow.centerYAnchor.constraint(equalTo: modeControl.centerYAnchor),
            actionRow.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            // The row is as wide as the room beside the switch (its views keep to its trailing end): a stack takes
            // back what it let go of only when it grows itself.
            actionRow.leadingAnchor.constraint(equalTo: modeControl.trailingAnchor, constant: 12),
            searchFieldWidth,
            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 110),
            searchField.widthAnchor.constraint(lessThanOrEqualToConstant: 220),
            progressBar.leadingAnchor.constraint(equalTo: infoLabel.trailingAnchor, constant: 10),
            progressBar.centerYAnchor.constraint(equalTo: infoLabel.centerYAnchor),
            progressBar.widthAnchor.constraint(equalToConstant: 140),
            stopButton.leadingAnchor.constraint(equalTo: progressBar.trailingAnchor, constant: 8),
            stopButton.centerYAnchor.constraint(equalTo: infoLabel.centerYAnchor),
            infoLabel.topAnchor.constraint(equalTo: modeControl.bottomAnchor, constant: 8),
            infoLabel.leadingAnchor.constraint(equalTo: modeControl.leadingAnchor, constant: 2),
            infoLabel.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -16),
            // The note at the line's right-hand end, under the row's buttons; the line's own words keep clear of it.
            noteLabel.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            noteLabel.centerYAnchor.constraint(equalTo: infoLabel.centerYAnchor),
            noteLabel.leadingAnchor.constraint(greaterThanOrEqualTo: infoLabel.trailingAnchor, constant: 16),
            noteLabel.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 18),
            banner.topAnchor.constraint(equalTo: infoLabel.bottomAnchor, constant: 8),
            banner.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12),
            banner.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
            reviewScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            reviewScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            historyScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            historyScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            // History has no bar at its foot: its list runs to the foot of the page.
            historyScroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            historyScroll.topAnchor.constraint(equalTo: reviewScroll.topAnchor),
            messageLabel.centerXAnchor.constraint(equalTo: reviewScroll.centerXAnchor),
            messageLabel.centerYAnchor.constraint(equalTo: reviewScroll.centerYAnchor, constant: -20),
            messageLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 600),
            // In a narrow page the message keeps to the page, on two lines, instead of running off both its sides.
            messageLabel.leadingAnchor.constraint(greaterThanOrEqualTo: reviewScroll.leadingAnchor, constant: 16),
            messageLabel.trailingAnchor.constraint(lessThanOrEqualTo: reviewScroll.trailingAnchor, constant: -16),
            bottomBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            // The bar ends above the bars at the window's foot.
            bottomBar.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
        ])
        scrollTopWithBanner = reviewScroll.topAnchor.constraint(equalTo: banner.bottomAnchor, constant: 8)
        scrollTopWithoutBanner = reviewScroll.topAnchor.constraint(equalTo: infoLabel.bottomAnchor, constant: 8)
        scrollTopWithoutBanner?.isActive = true
        // The list ends above the bar at the foot while there is one, at the foot of the page otherwise.
        listAboveBar = reviewScroll.bottomAnchor.constraint(equalTo: bottomBar.topAnchor)
        listToFoot = reviewScroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
        listAboveBar?.isActive = true
        view = root
        render()
    }

    /// The columns that take the room the page has (the others keep their widths unless dragged).
    static let growingColumns: Set<String> = ["name", "why"]

    /// Each list's columns fitted to the room it has, whenever that changes: Name and Why share what is more or
    /// less than the columns' widths, so that nothing runs off the page's edge and a wider window shows more of
    /// each name. Fitted only when the width changes, so a column the user dragged keeps its width till then.
    public override func viewDidLayout() {
        super.viewDidLayout()
        for (table, scroll) in [(reviewTable, reviewScroll), (historyTable, historyScroll)] as [(NSTableView, NSScrollView)] {
            let width = scroll.contentView.bounds.width
            let key = ObjectIdentifier(table)
            guard width > 0, abs(width - (fittedWidths[key] ?? 0)) > 0.5 else { continue }
            fittedWidths[key] = width
            table.sizeToFit()
        }
    }

    private var fittedWidths: [ObjectIdentifier: CGFloat] = [:]
    private var scrollTopWithBanner: NSLayoutConstraint?
    private var scrollTopWithoutBanner: NSLayoutConstraint?
    private var listAboveBar: NSLayoutConstraint?
    private var listToFoot: NSLayoutConstraint?

    private func configure(_ table: FilingTableView, columns: [(String, String, CGFloat, CGFloat)], label: String) {
        for (id, title, width, minimum) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            column.minWidth = minimum
            column.resizingMask = .userResizingMask
            table.addTableColumn(column)
        }
        table.style = .inset
        table.rowHeight = 26
        table.usesAlternatingRowBackgroundColors = false
        // The columns that grow (`growingColumns`) share the room the page has, so nothing runs off its edge.
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openClicked(_:))
        table.onOpen = { [weak self] in self?.openSelection() }
        table.onMenu = { [weak self] in self?.menuForSelection() }
        table.setAccessibilityLabel(label)
    }

    // MARK: BrowserContentView

    public func show(_ location: Location, selecting urls: [URL]) {
        loadViewIfNeeded()
        if proposalsObserver == nil, let store = services.filing?.proposals {
            // Suggestions show as they arrive: those made in the background (`FilingAutopilot`), and those of a run
            // under way, which gives what it has while the rest is asked about.
            proposalsObserver = NotificationCenter.default.addObserver(forName: FilingAutopilot.proposalsChanged, object: store, queue: .main) { [weak self] note in
                let reopened = note.userInfo?[FilingAutopilot.reopenedKey] as? [String] ?? []
                MainActor.assumeIsolated {
                    // An undo brought these back: the page they were filed from is shown again (`reload`).
                    self?.shownAgain.formUnion(reopened)
                    self?.showArrivals()
                }
            }
        }
        if runObserver == nil, let runner {
            // A run under way shows here whichever page started it, and so does its end.
            runObserver = NotificationCenter.default.addObserver(forName: FilingRunner.changed, object: runner, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.runChanged() }
            }
        }
        self.location = .filing
        runChanged()
        reload()
        delegate?.contentSummaryDidChange(self)
    }

    /// The selected rows' items, as files: a proposal's item, or where a recorded item is now.
    public var selectedItems: [FileItem] {
        switch mode {
        case .review:
            return reviewTable.selectedRowIndexes.compactMap { index in
                guard case .proposal(let id) = reviewRows[safe: index], let proposal = proposal(id) else { return nil }
                return Self.item(for: proposal.itemURL)
            }
        case .history:
            return historyTable.selectedRowIndexes.compactMap { index in
                guard case .record(let id) = historyRows[safe: index], let record = record(id), let now = nowURL(of: record) else { return nil }
                return Self.item(for: now)
            }
        }
    }

    static func item(for url: URL, isFolder: Bool = false) -> FileItem {
        let type = isFolder ? UTType.folder : UTType(filenameExtension: url.pathExtension)
        return FileItem(url: url, name: url.lastPathComponent, displayName: FileNames.shown(url.lastPathComponent),
                        isDirectory: isFolder, contentType: type)
    }

    public var summary: ContentSummary {
        switch mode {
        case .review:
            ContentSummary(state: .loaded, itemCount: proposals.count, selectedCount: selectedItems.count)
        case .history:
            ContentSummary(state: .loaded, itemCount: records.count, selectedCount: historyTable.numberOfSelectedRows)
        }
    }

    public func select(_ urls: [URL]) {}
    public func focus() { view.window?.makeFirstResponder(mode == .review ? reviewTable : historyTable) }
    public func screenFrame(for url: URL) -> NSRect? { nil }
    public func displayedIcon(for url: URL) -> NSImage? { nil }
    public func handleKey(_ event: NSEvent) -> Bool { false }

    public func close() {
        generation += 1
        loading?.cancel()
        // A closed page hears of nothing any more, a run's end included: what a run came to is told once, and
        // a closed page still alive at that moment took it from the page shown next.
        for observer in [proposalsObserver, runObserver] {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
        proposalsObserver = nil
        runObserver = nil
        suggesting?.cancel()
        suggesting = nil
    }

    // MARK: Reading the records

    /// Reads the records again because suggestions arrived, one reading at a time: while a model writes its
    /// answers they arrive faster than a long history is read, and a reading begun anew at each arrival would
    /// never get to its end. A press being carried out does not hold arrivals up (what it is deciding stays off
    /// the page whatever is read, `reload`); only the page's own word that it decided something is no arrival.
    func showArrivals() {
        guard !announcing else { return }
        if arriving {
            arrivedMore = true
            return
        }
        arriving = true
        reload()
        let reading = loading
        Task { [weak self] in
            await reading?.value
            guard let self else { return }
            self.arriving = false
            if self.arrivedMore {
                self.arrivedMore = false
                self.showArrivals()
            }
        }
    }

    /// Reads the proposals and the record again, and what is true of them now (off the main thread).
    func reload() {
        guard let filing = services.filing else {
            render()
            return
        }
        generation += 1
        let asked = generation
        loading = Task { [weak self] in
            let waiting = await filing.proposals.pending()
            // Unticked by the user before, on this page or one shown earlier: it stays unticked; ticked by hand, it
            // stays ticked. A place the user chose instead of the suggested one stays chosen.
            let unticked = await filing.proposals.untickedPending()
            let tickedByHand = await filing.proposals.tickedPending()
            let chosen = await filing.proposals.choicesPending()
            let changes = Array(await filing.changes.all().suffix(Self.historyLimit).reversed())
            let trashFolders = filing.trashFolders
            let facts = await Task.detached { () -> (current: [String: Bool], existing: Set<String>, whereabouts: [String: Whereabouts], inside: [String: [String]?]) in
                var current: [String: Bool] = [:]
                var existing: Set<String> = []
                var inside: [String: [String]?] = [:]
                for proposal in waiting {
                    current[proposal.id] = proposal.isCurrent
                    if let to = proposal.to, FileChanges.exists(URL(fileURLWithPath: to)) { existing.insert(to) }
                    if let root = proposal.inside, inside[root] == nil { inside[root] = .some(Self.files(under: URL(fileURLWithPath: root, isDirectory: true))) }
                }
                let trash = trashFolders()
                var whereabouts: [String: Whereabouts] = [:]
                for record in changes {
                    whereabouts[record.id] = ItemFinder.whereabouts(path: record.toURL, identity: record.identity, trashFolders: trash)
                }
                return (current, existing, whereabouts, inside)
            }.value
            guard let self, asked == self.generation else { return }
            // What a press under way is deciding is off the page already (`carryOut`), though the records say it
            // waits until that press's work is done.
            let deciding = self.presses.reduce(into: Set<String>()) { $0.formUnion($1.ids) }
            self.proposals = deciding.isEmpty ? waiting : waiting.filter { !deciding.contains($0.id) }
            self.current = facts.current
            self.existing = facts.existing
            self.filesInside = facts.inside
            self.records = changes
            self.whereabouts = facts.whereabouts
            // What this page chose itself is newer than what is written down (it is written as it is made).
            for (id, choice) in chosen where self.choices[id] == nil {
                if let made = Choice(choice) { self.choices[id] = made }
            }
            for proposal in waiting where !self.seen.contains(proposal.id) {
                self.seen.insert(proposal.id)
                // A flagged suggestion (the Trash for something that is no copy, a new folder that looks like a kept
                // one) is the user's to tick; one the user chose a place for is ticked, as choosing it ticked it.
                let wanted = chosen[proposal.id] != nil || tickedByHand.contains(proposal.id) || (proposal.action != .leave && proposal.flag == nil)
                if wanted, facts.current[proposal.id] == true, !unticked.contains(proposal.id) {
                    self.ticked.insert(proposal.id)
                }
            }
            // An undo brought these back: the page shows them again, as it was before they were filed
            // (`composePage` keeps a page's groups and fills its room as usual).
            let again = self.shownAgain.intersection(waiting.map(\.id))
            if !again.isEmpty {
                self.page = again
                self.shownAgain.subtract(again)
            }
            // What is selected in To Review stays selected, by what it is: suggestions arrive while a run is under
            // way, and each arrival lays the rows out again (a table filled again forgets its selection).
            self.keepingSelections {
                self.rebuildRows()
                self.render()
            }
        }
    }

    /// Lays the lists out again with what is selected in each still selected, by what it is: a table filled again
    /// forgets its selection. History's was not kept, so a change selected there to be put back lost its
    /// selection at every arrival of a run under way, about once a second.
    func keepingSelections(_ layOut: () -> Void) {
        let review = reviewTable.selectedRowIndexes.compactMap { reviewRows.indices.contains($0) ? reviewRows[$0] : nil }
        let history = historyTable.selectedRowIndexes.compactMap { historyRows.indices.contains($0) ? historyRows[$0] : nil }
        layOut()
        if !review.isEmpty {
            let again = reviewRows.indices.filter { index in review.contains { Self.isSameRow($0, reviewRows[index]) } }
            reviewTable.selectRowIndexes(IndexSet(again), byExtendingSelection: false)
        }
        if !history.isEmpty {
            let again = historyRows.indices.filter { history.contains(historyRows[$0]) }
            historyTable.selectRowIndexes(IndexSet(again), byExtendingSelection: false)
        }
    }

    /// Whether two rows of To Review are the same thing: the same suggestion, or the same group (whatever it
    /// holds by now).
    static func isSameRow(_ a: ReviewRow, _ b: ReviewRow) -> Bool {
        switch (a, b) {
        case (.proposal(let first), .proposal(let second)): first == second
        case (.group(let first), .group(let second)): first.kind == second.kind
        default: false
        }
    }

    func proposal(_ id: String) -> Proposal? { proposals.first { $0.id == id } }
    func record(_ id: String) -> ChangeRecord? { records.first { $0.id == id } }

    /// What filing a proposal does: what the user chose for it, or else what was suggested.
    func action(of proposal: Proposal) -> Proposal.Action {
        switch choices[proposal.id] {
        case .folder?: .move
        case .trash?: .trash
        case nil: proposal.action
        }
    }

    /// Where a proposal's item would go: the folder the user chose instead, or the proposed one.
    func destination(of proposal: Proposal) -> URL? {
        switch choices[proposal.id] {
        case .folder(let folder)?: folder
        case .trash?: nil
        case nil: proposal.toURL
        }
    }

    /// What to look at before filing it, said in orange: the suggestion's, until the user chose a place for it.
    func flag(of proposal: Proposal) -> String? { choices[proposal.id] == nil ? proposal.flag : nil }

    /// True when filing the proposal, ticked, would move its item or put it in the Trash.
    func goesSomewhere(_ id: String) -> Bool { proposal(id).map { action(of: $0) != .leave } ?? false }

    /// True when File has something to do: a suggestion, still current, that has a place to go.
    var canFileAnything: Bool { proposals.contains { isAsked($0) && page.contains($0.id) } }

    /// True when a suggestion waits, still current, that stays where it is: nothing to tick, and Done to finish with.
    var hasWhatStays: Bool { proposals.contains { isCurrent($0.id) && action(of: $0) == .leave } }

    /// True for a suggestion File decides: still current, and going somewhere.
    func isAsked(_ proposal: Proposal) -> Bool { isCurrent(proposal.id) && action(of: proposal) != .leave }

    // MARK: Pages

    /// What holds suggestions together on one page: the place each goes (a folder, or the Trash), and the loose
    /// folder it comes from (the items in a loose folder, and the folder itself).
    func pageKeys(_ proposal: Proposal) -> [String] {
        var keys = ["from:" + (proposal.inside.map { URL(fileURLWithPath: $0).standardized.path } ?? proposal.itemURL.standardized.path)]
        switch action(of: proposal) {
        case .move: if let folder = destination(of: proposal) { keys.append("to:" + folder.standardized.path) }
        case .trash: keys.append("trash")
        case .leave: break
        }
        return keys
    }

    /// The suggestions File decides, in groups that a page never splits: those going to the same place or coming
    /// out of the same loose folder, and whatever is joined to them in turn. Each group in the order its first
    /// suggestion came, and within a group in the order they came.
    func pageGroups() -> [[String]] {
        let asked = proposals.filter(isAsked)
        var parent = Array(asked.indices)
        // The first of a group is its root: what joins a group joins the one that came first.
        func root(_ index: Int) -> Int {
            var index = index
            while parent[index] != index {
                parent[index] = parent[parent[index]]
                index = parent[index]
            }
            return index
        }
        var firstWith: [String: Int] = [:]
        for (index, proposal) in asked.enumerated() {
            for key in pageKeys(proposal) {
                guard let other = firstWith[key] else {
                    firstWith[key] = index
                    continue
                }
                let (a, b) = (root(index), root(other))
                if a != b { parent[max(a, b)] = min(a, b) }
            }
        }
        var groups: [Int: [String]] = [:]
        for index in asked.indices { groups[root(index), default: []].append(asked[index].id) }
        return groups.keys.sorted().compactMap { groups[$0] }
    }

    /// Makes the page shown. What is on it stays until it is decided, with whatever has joined its groups since;
    /// and while the page has room it takes whole groups in the order they came, so that suggestions arriving
    /// during a run fill it, and the next page is made once File has decided this one. A group larger than a page
    /// is a page by itself.
    func composePage() {
        var made = Set<String>()
        var count = 0
        var waiting: [[String]] = []
        leftAsTheyWere.formIntersection(proposals.map(\.id))
        for group in pageGroups() {
            if group.contains(where: page.contains) {
                made.formUnion(group)
                count += group.filter { !leftAsTheyWere.contains($0) }.count
            } else {
                waiting.append(group)
            }
        }
        for group in waiting where count == 0 || count + group.count <= Self.pageSize {
            made.formUnion(group)
            count += group.count
        }
        page = made
        pageKeySet = Set(proposals.filter { made.contains($0.id) }.flatMap(pageKeys))
    }

    /// True for a suggestion this page shows: one of its groups; what stays where it is (every page lists that,
    /// closed); and a suggestion whose item changed since, with the group it belongs to, or on any page while
    /// nothing else waits.
    func isOnPage(_ proposal: Proposal) -> Bool {
        if page.contains(proposal.id) || action(of: proposal) == .leave { return true }
        guard !isCurrent(proposal.id) else { return false }
        return page.isEmpty || pageKeys(proposal).contains(where: pageKeySet.contains)
    }

    /// How many suggestions to decide wait for a later page.
    var laterCount: Int { proposals.filter { isAsked($0) && !page.contains($0.id) }.count }

    func isCurrent(_ id: String) -> Bool { current[id] ?? false }

    /// The groups of To Review: each folder (outermost path first), then the Trash, then what is left where
    /// it is; within a group, by name. What the search field holds narrows it.
    private func rebuildRows() {
        // A choice is the user's for one suggestion: when that suggestion is no longer waiting (filed, or replaced
        // by a newer one for the same item), the choice goes with it.
        let waiting = Set(proposals.map(\.id))
        choices = choices.filter { waiting.contains($0.key) }
        composePage()
        let words = searchField.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        // The page shown, narrowed by what the search field holds.
        let shown = proposals.filter { proposal in
            guard isOnPage(proposal) else { return false }
            guard !words.isEmpty else { return true }
            let text = [proposal.itemURL.lastPathComponent, proposal.reason, proposal.to ?? "", proposal.by].joined(separator: " ").lowercased()
            return text.contains(words)
        }
        var folders: [String: ReviewGroup] = [:]
        var trash = ReviewGroup(kind: .trash, title: "Move to Trash", isNew: false, ids: [])
        var leave = ReviewGroup(kind: .leave, title: "Leave Where They Are", isNew: false, ids: [])
        for proposal in shown.sorted(by: { $0.itemURL.lastPathComponent.localizedStandardCompare($1.itemURL.lastPathComponent) == .orderedAscending }) {
            switch action(of: proposal) {
            case .trash: trash.ids.append(proposal.id)
            case .leave: leave.ids.append(proposal.id)
            case .move:
                guard let folder = destination(of: proposal) else { continue }
                let key = folder.standardized.path
                if folders[key] == nil {
                    folders[key] = ReviewGroup(kind: .move(folder), title: Paths.display(key), isNew: !existing.contains(key) && !FileChanges.exists(folder), ids: [])
                }
                folders[key]?.ids.append(proposal.id)
            }
        }
        var rows: [ReviewRow] = []
        for key in folders.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            guard let group = folders[key] else { continue }
            rows.append(.group(group))
            rows += group.ids.map { .proposal($0) }
        }
        for group in [trash, leave] where !group.ids.isEmpty {
            rows.append(.group(group))
            // What stays is listed when its group is open, or while a search has found something in it.
            if group.kind == .leave, !showsLeft, words.isEmpty { continue }
            rows += group.ids.map { .proposal($0) }
        }
        reviewRows = rows

        let history = records.filter { record in
            guard !words.isEmpty else { return true }
            let text = [record.toURL.lastPathComponent, record.from ?? "", record.to, record.reason ?? "", record.by].joined(separator: " ").lowercased()
            return text.contains(words)
        }
        var historyRows: [HistoryRow] = []
        var lastDay: String?
        for record in history {
            let day = Self.dayTitle(record.time)
            if day != lastDay {
                historyRows.append(.day(day))
                lastDay = day
            }
            historyRows.append(.record(record.id))
        }
        self.historyRows = historyRows
    }

    static func dayTitle(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
    }

    // MARK: Showing it

    func render() {
        guard isViewLoaded else { return }
        let hasRecords = services.filing != nil
        modeControl.isEnabled = hasRecords
        let waiting = proposals.filter { action(of: $0) != .leave }.count
        modeControl.setLabel(waiting > 0 ? "To Review  \(waiting)" : "To Review", forSegment: 0)
        modeControl.selectedSegment = mode.rawValue
        reviewScroll.isHidden = mode != .review
        historyScroll.isHidden = mode != .history
        reviewTable.reloadData()
        historyTable.reloadData()

        // The line under the switch: what the assistant is doing while it runs.
        let canAsk = services.filing?.asking != nil
        setInRow(suggestButton, canAsk && mode == .review)
        setInRow(optionsButton, canAsk && mode == .review)
        let running = runner?.isRunning == true
        suggestButton.isEnabled = !running
        // The dots say that a sheet comes first, as it does until a way of paying is set up (told without a
        // Keychain read).
        if let setup = services.filing?.asking?.setup {
            let title = setup.isSetUp ? Self.Wording.suggest : Self.Wording.suggest + "…"
            if suggestButton.title != title { suggestButton.title = title }
        }
        progressBar.isHidden = !running
        stopButton.isHidden = !running
        progressRoom?.isActive = running
        noteRoom?.isActive = running
        if running {
            infoLabel.stringValue = suggestingLine
        } else {
        switch mode {
        case .review:
            let by = Set(proposals.map(\.by)).sorted()
            let newest = proposals.map(\.made).max()
            if proposals.isEmpty {
                infoLabel.stringValue = ""
            } else {
                var parts = ["\(proposals.count) suggestion\(proposals.count == 1 ? "" : "s")"]
                if !by.isEmpty { parts.append("from " + by.joined(separator: ", ")) }
                if let newest { parts.append(newest.formatted(date: .abbreviated, time: .shortened)) }
                infoLabel.stringValue = parts.joined(separator: " · ")
            }
        case .history:
            infoLabel.stringValue = historyInfo
        }
        // What there is to say about the suggestions Explorer makes by itself (paused at the month's limit, a
        // large folder waiting).
        if mode == .review, let note = services.filing?.asking?.money.note {
            infoLabel.stringValue = infoLabel.stringValue.isEmpty ? note : infoLabel.stringValue + " · " + note
        }
        }
        // The line can be longer than its room: the whole of it on hover.
        infoLabel.toolTip = infoLabel.stringValue.isEmpty ? nil : infoLabel.stringValue

        // The message where the list would be.
        let empty = mode == .review ? reviewRows.isEmpty : historyRows.isEmpty
        messageLabel.isHidden = !empty
        // An empty list shows only its message: no headings over nothing.
        if empty {
            reviewScroll.isHidden = true
            historyScroll.isHidden = true
        }
        if !hasRecords {
            messageLabel.stringValue = Wording.noRecords
        } else if !searchField.stringValue.isEmpty {
            messageLabel.stringValue = Wording.nothingFound
        } else {
            // While it is asking already, the page does not point at Suggest Places.
            messageLabel.stringValue = mode == .review ? (canAsk && !running ? Wording.nothingToReviewAsk : Wording.nothingToReview) : Wording.noHistory
        }
        renderBanner()
        renderFoot()
        delegate?.contentSummaryDidChange(self)
    }

    func renderBanner() {
        let shown = !bannerLabel.stringValue.isEmpty && (bannerAction != .undo || lastFiling != nil)
        banner.isHidden = !shown
        scrollTopWithoutBanner?.isActive = !shown
        scrollTopWithBanner?.isActive = shown
        switch bannerAction {
        case .undo:
            bannerUndo.title = "Undo"
            bannerUndo.isHidden = false
            bannerUndo.isEnabled = canUndoLastFiling
        case .showRecord:
            bannerUndo.title = "Show Record"
            bannerUndo.isHidden = lastRunFile == nil
            bannerUndo.isEnabled = lastRunFile != nil
        case .none:
            bannerUndo.isHidden = true
        }
    }

    @objc func bannerClicked(_ sender: Any?) {
        switch bannerAction {
        case .undo: undoLastFiling(sender)
        case .showRecord: showRunRecord(sender)
        case .none: break
        }
    }

    var canUndoLastFiling: Bool {
        guard let lastFiling else { return false }
        let undo = services.operations.undoManager
        // By the step itself, not by its name alone: a move made in another window since can be called the
        // same, and the banner's Undo took that one back and said the filing was undone.
        return undo.canUndo && undo.undoActionName == lastFiling.stepName && services.operations.topStepRun == lastFiling.run
    }

    /// What is ticked, and File; or what the selected changes allow.
    private func renderFoot() {
        let review = mode == .review
        // The bar at the foot is for deciding what waits: only on To Review, and only with something to decide (no
        // bar, and no line across the page where its top would be, otherwise). With only files left where they
        // are there is nothing to tick, and the bar holds Done alone: the page had no way to finish with them.
        let hasBar = review && (canFileAnything || hasWhatStays)
        bottomBar.isHidden = !hasBar
        fileButton.isHidden = !hasBar
        // What is said of unticked suggestions is for a page with boxes.
        footNote.isHidden = !(review && canFileAnything)
        listAboveBar?.isActive = false
        listToFoot?.isActive = !hasBar
        listAboveBar?.isActive = hasBar
        // History's buttons are in the top row, where To Review has Suggest Places; with no change on record there
        // is nothing for them to do.
        for view in [putBackButton, putBackAllButton] as [NSView] { setInRow(view, !review && !records.isEmpty) }
        if review {
            let chosen = tickedProposals()
            let newFolders = Set(chosen.compactMap { proposal -> String? in
                guard action(of: proposal) == .move, let folder = destination(of: proposal) else { return nil }
                let key = folder.standardized.path
                return existing.contains(key) || FileChanges.exists(folder) ? nil : key
            })
            let open = proposals.filter { isAsked($0) && page.contains($0.id) }.count
            var line = open == 0 ? "" : "\(chosen.count) of \(open) ticked"
            // The next page comes once this one is filed.
            let later = laterCount
            if open > 0, later > 0 { line += " · \(later) more after these" }
            if !newFolders.isEmpty { line += " · \(newFolders.count) new folder\(newFolders.count == 1 ? "" : "s")" }
            let trashed = chosen.filter { action(of: $0) == .trash }.count
            if trashed > 0 { line += " · \(trashed) to the Trash" }
            let emptied = foldersToBeEmptied(by: chosen).count
            if emptied > 0 { line += " · \(emptied) emptied folder\(emptied == 1 ? "" : "s") to the Trash" }
            footLabel.stringValue = line
            // With nothing ticked the button is Done: everything stays where it is, and the suggestions are done
            // with (there was no button to press for that, and "File 0 Items" could not be pressed).
            fileButton.title = chosen.isEmpty ? Wording.done : (chosen.count == 1 ? "File 1 Item" : "File \(chosen.count) Items")
            // (A suggestion whose item changed since can be neither filed nor declined: with only those, nothing.)
            // (Not held back by a filing under way: each press is carried out after the one before it.)
            fileButton.isEnabled = open > 0 || hasWhatStays
        } else {
            let selected = selectedRecords()
            putBackButton.isEnabled = !selected.isEmpty && selected.allSatisfy(canPutBack) && working == nil
            let all = allToPutBack()
            putBackAllButton.isEnabled = !all.isEmpty && working == nil
            putBackAllButton.title = Self.putBackAllTitle(all.count)
        }
    }

    /// Says whether one of the top row's views belongs to what the page shows now: its tab, with something for it
    /// to act on. Hiding the view is not enough. The row hides a view it has no room for in the same way, so a view
    /// hidden for both reasons would come back, on the wrong tab, as soon as there was room; the row's own word for
    /// "not now" is the priority, and it never brings back a view whose priority says so.
    private func setInRow(_ view: NSView, _ belongs: Bool) {
        let id = ObjectIdentifier(view)
        guard rowHolds[id] != belongs else { return }
        rowHolds[id] = belongs
        actionRow.setVisibilityPriority(belongs ? rowStays[id] ?? .mustHold : .notVisible, for: view)
        view.isHidden = !belongs
    }

    /// History's line under the switch: how many changes there are, and how many are selected (or what Put Back
    /// does, while none is).
    var historyInfo: String {
        guard !records.isEmpty else { return "" }
        let selected = selectedRecords().count
        return "\(records.count) change\(records.count == 1 ? "" : "s") · "
            + (selected > 0 ? "\(selected) selected" : "Put Back still works after a restart")
    }

    /// What File files: what is ticked on the page shown.
    func tickedProposals() -> [Proposal] {
        proposals.filter { ticked.contains($0.id) && isAsked($0) && page.contains($0.id) }
    }

    // MARK: Table data

    public func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === reviewTable ? reviewRows.count : historyRows.count
    }

    public func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        // History's days are ordinary rows with a plain label, as Finder's date groups are, not banded headings.
        if tableView === reviewTable, case .group = reviewRows[safe: row] { return true }
        return false
    }

    private func isDay(_ tableView: NSTableView, _ row: Int) -> Bool {
        if tableView === historyTable, case .day = historyRows[safe: row] { return true }
        return false
    }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if isDay(tableView, row) { return 30 }
        return self.tableView(tableView, isGroupRow: row) ? 34 : 26
    }

    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        !self.tableView(tableView, isGroupRow: row) && !isDay(tableView, row)
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === reviewTable {
            switch reviewRows[safe: row] {
            case .group(let group): return tableColumn == nil ? groupView(group) : nil
            case .proposal(let id):
                guard let proposal = proposal(id), let column = tableColumn else { return nil }
                return proposalCell(proposal, column: column.identifier.rawValue)
            case nil: return nil
            }
        }
        switch historyRows[safe: row] {
        case .day(let title): return tableColumn?.identifier.rawValue == "name" ? dayView(title) : nil
        case .record(let id):
            guard let record = record(id), let column = tableColumn else { return nil }
            return recordCell(record, column: column.identifier.rawValue)
        case nil: return nil
        }
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        renderFoot()
        // History's line under the switch says how many changes are selected.
        if mode == .history, runner?.isRunning != true {
            infoLabel.stringValue = historyInfo
            infoLabel.toolTip = historyInfo.isEmpty ? nil : historyInfo
        }
        delegate?.contentSelectionDidChange(self)
        delegate?.contentSummaryDidChange(self)
    }

    // MARK: Cells

    private func groupView(_ group: ReviewGroup) -> NSView {
        let cell = NSTableCellView()
        let tick = NSButton(checkboxWithTitle: "", target: self, action: #selector(groupTickClicked(_:)))
        tick.allowsMixedState = true
        let open = group.ids.filter { isCurrent($0) && goesSomewhere($0) }
        let count = open.filter { ticked.contains($0) }.count
        tick.state = open.isEmpty || count == 0 ? .off : (count == open.count ? .on : .mixed)
        tick.isEnabled = !open.isEmpty
        tick.isHidden = group.kind == .leave
        tick.identifier = NSUserInterfaceItemIdentifier(groupKey(group))
        tick.setAccessibilityLabel("File all of \(group.title)")
        tick.toolTip = "Move all of these"
        // What stays has no box to tick; in its place a triangle opens and closes the list.
        let triangle = NSButton(title: "", target: self, action: #selector(toggleLeft(_:)))
        triangle.bezelStyle = .disclosure
        triangle.setButtonType(.pushOnPushOff)
        triangle.state = isShowingLeft ? .on : .off
        triangle.isHidden = group.kind != .leave
        triangle.identifier = Self.leftTriangleIdentifier
        triangle.setAccessibilityLabel(isShowingLeft ? "Hide the files left where they are" : "Show the files left where they are")
        let icon = DisplayImageView()
        let symbol: String
        switch group.kind {
        case .move: symbol = group.isNew ? "folder.badge.plus" : "folder"
        case .trash: symbol = "trash"
        case .leave: symbol = "pause.circle"
        }
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = group.kind == .trash ? .systemRed : .controlAccentColor
        // A folder by its name, with its whole path beside it in grey (the folder's own name at the path's end).
        var heading = group.title
        var place: String?
        if case .move(let folder) = group.kind {
            heading = FileNames.shown(folder.lastPathComponent)
            place = Paths.display(folder.standardized.path)
        }
        let title = NSTextField(labelWithString: heading)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        title.toolTip = group.title
        // In a narrow page the folder's place gives way first, then its name; the count and the buttons stay whole.
        title.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(260), for: .horizontal)
        let count2 = NSTextField(labelWithString: group.ids.count == 1 ? "· 1 item" : "· \(group.ids.count) items")
        count2.font = .systemFont(ofSize: 11)
        count2.textColor = .secondaryLabelColor
        var views: [NSView] = group.kind == .leave ? [triangle, icon, title] : [tick, icon, title]
        if group.isNew { views.append(Self.badge("New Folder")) }
        if let place {
            let where_ = NSTextField(labelWithString: place)
            where_.font = .systemFont(ofSize: 12)
            where_.textColor = .secondaryLabelColor
            where_.lineBreakMode = .byTruncatingHead
            where_.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            views.append(where_)
        }
        views.append(count2)
        // A group that goes to a folder, or stays where it is, can be given another folder. (The Trash is chosen
        // file by file: each row has its own trash button at its right end.)
        if group.kind != .trash {
            let change = NSButton(title: "Change Folder…", target: self, action: #selector(groupElsewhere(_:)))
            change.bezelStyle = .inline
            change.controlSize = .small
            change.identifier = NSUserInterfaceItemIdentifier(groupKey(group))
            views.append(change)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.setCustomSpacing(4, after: group.kind == .leave ? triangle : tick)
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor, constant: 2),
            icon.widthAnchor.constraint(equalToConstant: 18),
        ])
        return cell
    }

    private func dayView(_ title: String) -> NSView {
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -5),
        ])
        return cell
    }

    /// The button at the right end of a file's row that sends that file to the Trash group: the Trash's symbol,
    /// in a small button, with Finder's words for what it does. Nothing goes to the Trash before File.
    static func trashButton(target: AnyObject, action: Selector, identifier: String) -> NSButton {
        let image = NSImage(systemSymbolName: "trash", accessibilityDescription: "Move to Trash") ?? NSImage()
        let button = NSButton(image: image, target: target, action: action)
        button.title = ""
        button.bezelStyle = .inline
        button.controlSize = .small
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.toolTip = "Move to Trash"
        button.setAccessibilityLabel("Move to Trash")
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        return button
    }

    /// The button left of the trash button on a row of what stays where it is: the model is asked again about that
    /// one item, for a place other than where it is now.
    static func anotherPlaceButton(target: AnyObject, action: Selector, identifier: String) -> NSButton {
        let image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: Wording.anotherPlace) ?? NSImage()
        let button = NSButton(image: image, target: target, action: action)
        button.title = ""
        button.bezelStyle = .inline
        button.controlSize = .small
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.toolTip = Wording.anotherPlace
        button.setAccessibilityLabel(Wording.anotherPlace)
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        return button
    }

    /// A small rounded label ("New Folder").
    static func badge(_ text: String) -> NSView {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 10, weight: .semibold)
        label.textColor = .controlAccentColor
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 4
        box.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -5),
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 1),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -1),
        ])
        return box
    }

    private func text(_ string: String, color: NSColor = .labelColor, truncating: NSLineBreakMode = .byTruncatingTail) -> NSTableCellView {
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: string)
        label.textColor = color
        label.lineBreakMode = truncating
        label.toolTip = string
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    private func nameCell(_ url: URL, dimmed: Bool, isFolder: Bool = false, note: String? = nil) -> NSTableCellView {
        let cell = text(FileNames.shown(url.lastPathComponent), color: dimmed ? .tertiaryLabelColor : .labelColor, truncating: .byTruncatingMiddle)
        let icon = DisplayImageView()
        icon.image = services.icons.typeIcon(for: Self.item(for: url, isFolder: isFolder))
        icon.alphaValue = dimmed ? 0.5 : 1
        icon.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(icon)
        cell.imageView = icon
        if let label = cell.textField {
            NSLayoutConstraint.deactivate(cell.constraints.filter { $0.firstItem === label && $0.firstAttribute == .leading })
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 18),
                icon.heightAnchor.constraint(equalToConstant: 18),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            ])
        }
        if let note { cell.toolTip = note }
        return cell
    }

    /// A folder by its name, its whole path in the tooltip.
    private func folderCell(_ folder: URL) -> NSTableCellView {
        let cell = text(FileNames.shown(folder.lastPathComponent), color: .secondaryLabelColor)
        cell.textField?.toolTip = Paths.display(folder.standardized.path)
        return cell
    }

    private func proposalCell(_ proposal: Proposal, column: String) -> NSView? {
        let live = isCurrent(proposal.id)
        switch column {
        case "trash":
            // Not for what is going to the Trash already, nor for a suggestion whose item changed since.
            let cell = NSTableCellView()
            guard live, action(of: proposal) != .trash else { return cell }
            let button = Self.trashButton(target: self, action: #selector(rowToTrash(_:)), identifier: proposal.id)
            button.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(button)
            NSLayoutConstraint.activate([
                button.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -7),
                button.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            // What stays where it is can be asked about again, for another place.
            if action(of: proposal) == .leave {
                let again = Self.anotherPlaceButton(target: self, action: #selector(rowSuggestAnotherPlace(_:)), identifier: proposal.id)
                again.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(again)
                NSLayoutConstraint.activate([
                    again.trailingAnchor.constraint(equalTo: button.leadingAnchor, constant: -4),
                    again.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
            }
            return cell
        case "tick":
            let cell = NSTableCellView()
            let tick = NSButton(checkboxWithTitle: "", target: self, action: #selector(tickClicked(_:)))
            // What stays where it is has no box, until the user gives it a place.
            let goes = action(of: proposal) != .leave
            tick.state = ticked.contains(proposal.id) && live ? .on : .off
            tick.isEnabled = live && goes
            tick.isHidden = !goes
            tick.identifier = NSUserInterfaceItemIdentifier(proposal.id)
            tick.setAccessibilityLabel("File \(proposal.itemURL.lastPathComponent)")
            tick.toolTip = "Move this item"
            tick.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(tick)
            // Where it was when its column was just wide enough for it: under its group's box, and under the
            // start of the column's name.
            NSLayoutConstraint.activate([
                tick.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                tick.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        case "name":
            let isFolder = (try? proposal.itemURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            return nameCell(proposal.itemURL, dimmed: !live, isFolder: isFolder)
        case "from":
            return folderCell(proposal.itemURL.deletingLastPathComponent())
        case "why":
            if !live { return text("Changed since it was suggested: won’t be filed", color: .systemOrange) }
            var why = proposal.reason
            if let name = proposal.name { why += " (as “\(name)”)" }
            if proposal.contents == true { why += why.isEmpty ? "Its contents join this folder" : " · its contents join this folder" }
            // What to look at first, in orange: the suggestion is carried out only if its own box is ticked.
            let flag = flag(of: proposal)
            if let flag { why = flag + (why.isEmpty ? "" : " · " + why) }
            // Suggested again after the user unticked it: it stays, and says what was suggested, until the
            // person gives it a place of their own choosing.
            if let declined = proposal.declined, choices[proposal.id] == nil { why = Self.turnedDown(declined) + (why.isEmpty ? "" : " · " + why) }
            let cell = text(why, color: flag == nil ? .secondaryLabelColor : .systemOrange)
            cell.textField?.toolTip = why + " — suggested by " + proposal.by
            return cell
        default:
            return nil
        }
    }

    private func recordCell(_ record: ChangeRecord, column: String) -> NSView? {
        switch column {
        case "name":
            let gone: Bool
            switch whereabouts[record.id] {
            case .gone?, .diskNotConnected?: gone = true
            default: gone = false
            }
            return nameCell(record.toURL, dimmed: gone, isFolder: record.kind == "folder" || record.action == .newFolder)
        case "what":
            return text(Self.what(record), color: record.cause == nil ? .labelColor : .secondaryLabelColor)
        case "from":
            guard let from = record.fromURL else { return text("—", color: .tertiaryLabelColor) }
            return folderCell(from.deletingLastPathComponent())
        case "to":
            if record.action == .trash { return text("Trash", color: .secondaryLabelColor) }
            return folderCell(record.toURL.deletingLastPathComponent())
        case "now":
            return text(Self.now(whereabouts[record.id], record: record), color: Self.nowColor(whereabouts[record.id]), truncating: .byTruncatingHead)
        case "why":
            return text(record.reason ?? "", color: .secondaryLabelColor)
        case "time":
            return text(record.time.formatted(date: .omitted, time: .shortened), color: .secondaryLabelColor)
        default:
            return nil
        }
    }

    /// The start of the Why of a suggestion made again after the user unticked it: where it was to go; or, for an
    /// item the user put back after it was filed, where it was put back from.
    static func turnedDown(_ declined: Proposal.Declined) -> String {
        if let from = declined.putBack {
            return Wording.putBack + " " + (Paths.isInTrash(from) ? "Trash" : URL(fileURLWithPath: from).lastPathComponent)
        }
        let place = declined.action == .trash ? "Trash" : (declined.name ?? declined.toURL?.lastPathComponent ?? "")
        return place.isEmpty ? Wording.turnedDown : Wording.turnedDown + ": " + place
    }

    /// What a change was, in Finder's words; an undo or a redo says so.
    static func what(_ record: ChangeRecord) -> String {
        let base: String
        switch record.action {
        case .move: base = "Moved"
        case .rename: base = "Renamed"
        case .trash: base = "Moved to Trash"
        case .putBack: base = "Put Back"
        case .newFolder: base = "New Folder"
        }
        switch record.cause {
        case .undo?: return base + " (Undo)"
        case .redo?: return base + " (Redo)"
        case nil: return base
        }
    }

    /// Where the item is now, in words: its folder, the Trash, or why it can't be found.
    static func now(_ place: Whereabouts?, record: ChangeRecord) -> String {
        switch place {
        case .there?:
            return ItemFinder.isInTrash(record.toURL, trashFolders: []) ? "In the Trash" : "Still there"
        case .movedTo(let url)?: return "Moved to " + url.deletingLastPathComponent().lastPathComponent
        case .inTrash?: return "In the Trash"
        case .changedSince?: return "Saved over since"
        case .gone?: return "Gone"
        case .diskNotConnected?: return "Disk not connected"
        case nil: return ""
        }
    }

    static func nowColor(_ place: Whereabouts?) -> NSColor {
        switch place {
        case .there?: return .secondaryLabelColor
        case .gone?, .diskNotConnected?: return .tertiaryLabelColor
        default: return .systemOrange
        }
    }

    // MARK: Ticks and the mode

    @objc private func modeChosen(_ sender: NSSegmentedControl) {
        setMode(Mode(rawValue: sender.selectedSegment) ?? .review)
        render()
    }

    func setMode(_ new: Mode) {
        let changed = mode != new
        mode = new
        guard isViewLoaded else { return }
        modeControl.selectedSegment = new.rawValue
        // What is selected is the shown tab's: the window's path bar, preview and Quick Look follow it.
        if changed { delegate?.contentSelectionDidChange(self) }
    }

    @objc private func searchChanged(_ sender: Any?) {
        rebuildRows()
        render()
    }

    public func controlTextDidChange(_ notification: Notification) {
        rebuildRows()
        render()
    }

    @objc private func tickClicked(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        setTicked([id], sender.state == .on)
    }

    static let leftTriangleIdentifier = NSUserInterfaceItemIdentifier("FilingLeftTriangle")

    /// True when the files that stay are listed: their group is open, or a search is narrowing the page.
    var isShowingLeft: Bool {
        showsLeft || !searchField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Opens or closes "Leave Where They Are".
    func setShowsLeft(_ shows: Bool) {
        guard shows != showsLeft else { return }
        showsLeft = shows
        rebuildRows()
        render()
    }

    @objc private func toggleLeft(_ sender: Any?) {
        setShowsLeft(!showsLeft)
    }

    @objc private func groupTickClicked(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue, let group = group(forKey: key) else { return }
        // A flagged suggestion is ticked by its own box only.
        let open = group.ids.filter { id in
            isCurrent(id) && goesSomewhere(id) && (proposal(id).map { flag(of: $0) == nil } ?? false)
        }
        let allOn = open.allSatisfy { ticked.contains($0) }
        setTicked(open, !allOn)
    }

    /// Ticks or unticks proposals and shows it. What changed is written down at once: an untick holds when the
    /// page is shown again, and a suggestion the user unticked is not offered again (`ProposalStore.add`).
    func setTicked(_ ids: [String], _ on: Bool) {
        var changed: [String] = []
        for id in ids where isCurrent(id) && goesSomewhere(id) {
            if on ? ticked.insert(id).inserted : ticked.remove(id) != nil { changed.append(id) }
        }
        if !changed.isEmpty, let filing = services.filing {
            marking = Task { [previous = marking] in
                await previous?.value
                await filing.proposals.mark(changed, ticked: on)
            }
        }
        let selected = reviewTable.selectedRowIndexes
        reviewTable.reloadData()
        reviewTable.selectRowIndexes(selected, byExtendingSelection: false)
        renderFoot()
    }

    /// Space in To Review: the selected rows' ticks change together (all on when any is off).
    func toggleTicksOfSelection() {
        let ids = reviewTable.selectedRowIndexes.compactMap { index -> String? in
            if case .proposal(let id) = reviewRows[safe: index] { return id }
            return nil
        }
        guard !ids.isEmpty else { return }
        setTicked(ids, !ids.allSatisfy { ticked.contains($0) })
    }

    private func groupKey(_ group: ReviewGroup) -> String {
        switch group.kind {
        case .move(let folder): return "move:" + folder.standardized.path
        case .trash: return "trash"
        case .leave: return "leave"
        }
    }

    private func group(forKey key: String) -> ReviewGroup? {
        for row in reviewRows {
            if case .group(let group) = row, groupKey(group) == key { return group }
        }
        return nil
    }

    /// A group's items filed into another folder the user chooses.
    @objc private func groupElsewhere(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue, let group = group(forKey: key) else { return }
        chooseFolder(for: group.ids)
    }

    /// A group's items sent to the Trash group, to be filed there.
    @objc private func rowToTrash(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, proposal(id) != nil else { return }
        choose([id], .trash)
    }

    /// Suggest Another Place, on a row of what stays where it is: the model is asked again about that one item, told
    /// that it should go somewhere other than where it is now and other than the folders turned down for it before.
    /// Its new suggestion takes the row's place when it comes.
    @objc func rowSuggestAnotherPlace(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let proposal = proposal(id), let filing = services.filing,
              let home = filing.asking?.home else { return }
        if runner?.isRunning == true {
            showBannerMessage("Explorer is already asking; try again when it is done.")
            return
        }
        let item = proposal.itemURL
        let store = filing.proposals
        askingAgain = Task { [weak self] in
            let turnedDown = await store.turnedDownPlaces(for: item)
            guard let self, !Task.isCancelled else { return }
            let places = turnedDown.map { HomeSurvey.path(of: URL(fileURLWithPath: $0, isDirectory: true), home: home) }
            self.suggestPlaces(about: [item], elsewhere: [HomeSurvey.path(of: item, home: home): places])
        }
    }

    /// The suggestions selected in To Review.
    private var selectedProposalIDs: [String] {
        reviewTable.selectedRowIndexes.compactMap { index -> String? in
            if case .proposal(let id) = reviewRows[safe: index] { return id }
            return nil
        }
    }

    /// The selected suggestions filed into another folder the user chooses.
    @objc func fileSelectedElsewhere(_ sender: Any?) {
        chooseFolder(for: selectedProposalIDs)
    }

    /// Move to Trash, from the right-click menu, and the window's (Command-Delete, the Delete key, the toolbar's
    /// Delete) while To Review is shown: the selected suggestions' items go to the Trash now, whatever was suggested
    /// for them, as one step that Edit > Undo and the banner's Undo take back (named as the window's own Move to
    /// Trash names it). Their suggestions are decided with it; an item that changed since is left alone.
    @objc func trashSelected(_ sender: Any?) {
        guard let filing = services.filing else { return }
        let chosen = selectedProposalIDs.compactMap(proposal).filter { isCurrent($0.id) }
        guard !chosen.isEmpty else { return }
        let placements = chosen.map { proposal in
            // The suggestion's reason only when the Trash was what it suggested; otherwise the user's own act.
            let suggested = proposal.action == .trash && choices[proposal.id] == nil
            return FileOperations.Placement(item: proposal.itemURL, kind: .trash, expected: proposal.identity,
                                            reason: suggested ? proposal.reason : nil, proposal: proposal.id)
        }
        let stepName = chosen.count == 1 ? "Move of “\(FileNames.shown(chosen[0].itemURL.lastPathComponent))”" : "Move of \(chosen.count) Items"
        let suggestedTrash = Set(chosen.filter { $0.action == .trash && choices[$0.id] == nil }.map(\.id))
        // (Kept for after the press: the page lets go of these at once.)
        let asked = Dictionary(chosen.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let line = chosen.count == 1 ? "Moving 1 item to the Trash…" : "Moving \(chosen.count) items to the Trash…"
        carryOut(Set(asked.keys), saying: line) { [weak self, operations = services.operations] in
            let result = await operations.file(placements, actionName: stepName)
            let trashedIDs = result.filed.compactMap(\.proposal)
            // Decided in the step's run, so that its Undo brings the suggestions back.
            for id in trashedIDs {
                if suggestedTrash.contains(id) {
                    await filing.proposals.decide([id], .filed, run: result.run)
                } else {
                    await filing.proposals.filedToTrash(id, run: result.run)
                }
            }
            // Out of date is what is gone or has changed. An item the Trash refused (a locked file, a disk
            // without a Trash) is as it was, and its suggestion waits.
            let refused = result.skipped.compactMap(\.proposal)
            let gone = await Self.noLongerCurrent(refused.compactMap { asked[$0] })
            await filing.proposals.decide(gone, .outOfDate)
            // (So far whether or not the page is still there: the press was taken. The rest is the page's to say.)
            guard let self else {
                Self.announceDecisions(in: filing.proposals)
                return
            }
            self.comeBack(Set(refused).subtracting(gone))
            self.announceDecisions(in: filing.proposals)
            let left = result.skipped.first.map { "\(result.skipped.count) left as \(result.skipped.count == 1 ? "it was" : "they were"): \($0.sentence)" }
            if trashedIDs.isEmpty {
                // Nothing to undo, so no banner: said where the lines without a button are.
                self.lastFiling = nil
                self.showBannerMessage(left ?? "")
            } else {
                self.lastFiling = (result.run, operations.undoManager.undoActionName)
                self.bannerAction = .undo
                let line = trashedIDs.count == 1 ? "Moved 1 item to the Trash." : "Moved \(trashedIDs.count) items to the Trash."
                self.bannerLabel.stringValue = line + (left.map { " " + $0 } ?? "")
                self.noteLabel.stringValue = ""
            }
        }
    }

    /// Tells whoever else shows the suggestions (the Filing page of another window or tab) that some were decided
    /// here. (Another page went on listing what this one had filed.)
    static func announceDecisions(in store: ProposalStore) {
        NotificationCenter.default.post(name: FilingAutopilot.proposalsChanged, object: store)
    }

    /// The same from this page, which hears its own word too and takes no notice of it (`showArrivals`): it reads
    /// the records again when the press's work is done.
    private func announceDecisions(in store: ProposalStore) {
        announcing = true
        defer { announcing = false }
        Self.announceDecisions(in: store)
    }

    /// Of these suggestions, the ones whose item is gone or is no longer the item that was asked about (read from
    /// the disk, off the main thread).
    private static func noLongerCurrent(_ asked: [Proposal]) async -> [String] {
        guard !asked.isEmpty else { return [] }
        return await Task.detached { asked.filter { !$0.isCurrent }.map(\.id) }.value
    }

    /// Answers a press at once and carries it out behind the page. What the press decides (`ids`) leaves the page
    /// now and the next page shows; the banner says what is being done (`line`); and `work` (the files moved, the
    /// records written, what the banner says of it) runs after the work of the presses before it, so that File
    /// can be pressed again straight away. What could not be carried out is back on the page when its work is
    /// done (`comeBack`), with the line that says why.
    ///
    /// (The page stayed as it was, its button looking ready, until the moves, the records and the reading that
    /// follows were all done, and a press made meanwhile was dropped. With files that take time to move, or a
    /// long history to read, a press looked as if it did nothing.)
    private func carryOut(_ ids: Set<String>, saying line: String, _ work: @escaping @MainActor () async -> Void) {
        pressCount += 1
        let number = pressCount
        presses.append(Press(number: number, ids: ids, line: line))
        // Under way from the press until what it decided is written down, its wait for the presses before it
        // included: quitting waits for it (`FileOperations.Hold`).
        let held = services.operations.hold()
        working = Task { [weak self, earlier = working] in
            await earlier?.value
            await work()
            held.release()
            guard let self else { return }
            self.presses.removeAll { $0.number == number }
            if self.presses.isEmpty { self.working = nil }
            // What is still being done is said again: in the banner where the press just done left it free, else
            // in the note, beside what that press did.
            if let next = self.presses.first, !next.line.isEmpty {
                if self.bannerLabel.stringValue.isEmpty {
                    self.sayUnderWay(next.line)
                } else if self.noteLabel.stringValue.isEmpty {
                    self.note(next.line)
                }
            }
            self.reload()
            await self.loading?.value
        }
        proposals.removeAll { ids.contains($0.id) }
        // (With a press before it still being carried out, that one's line stays.)
        if presses.count == 1, !line.isEmpty { sayUnderWay(line) }
        keepingSelections {
            rebuildRows()
            render()
        }
    }

    /// Says what a press is doing, in the banner, without a button: where what it did is said when it is done. The
    /// banner comes with the press, so the list moves once, as the page changes, and not again under the pointer
    /// when the work ends.
    private func sayUnderWay(_ line: String) {
        bannerAction = .none
        bannerLabel.stringValue = line
        note("")
        renderBanner()
    }

    /// The note at the right-hand end of the line under the switch, by itself (`showBannerMessage` says a line in
    /// place of the banner's too).
    private func note(_ line: String) {
        noteLabel.stringValue = line
        noteLabel.toolTip = line.isEmpty ? nil : line
    }

    /// Suggestions a press could not carry out, their items still there: back on the page shown (it has moved on
    /// since the press), where the line about them is.
    private func comeBack(_ ids: Set<String>) {
        leftAsTheyWere = ids
        page.formUnion(ids)
    }

    /// Asks for a folder for these suggestions' items. The dialog opens on the place their rows name
    /// (`place(of:)`), so that a folder near the suggested one is a step away: with several places, on the deepest
    /// folder that holds them all; and where that folder is not there yet (one the filing would make), on the
    /// nearest folder above it that is.
    private func chooseFolder(for ids: [String]) {
        guard !ids.isEmpty else { return }
        // The places as the press saw them: the page may change while the disk is asked.
        let places = ids.compactMap { proposal($0) }.map { place(of: $0).standardized.path }
        // (The window too: the dialog is a sheet on the window the press came from, even when the page has
        // left it by the time the disk has answered.)
        let window = view.window
        choosing = Task { [weak self] in
            guard let self else { return }
            defer { self.choosing = nil }
            let start = await Task.detached { Paths.sharedFolder(places).flatMap { Paths.nearestFolder($0) } }.value
            let chosen = await self.services.windows.chooseFolders(
                message: "Choose where these go", startingIn: start.map { URL(fileURLWithPath: $0, isDirectory: true) }, in: window,
                services: self.services)
            guard let folder = chosen.first else { return }
            self.choose(ids, .folder(folder))
        }
    }

    /// The folder a suggestion's row names for its item: the one the user chose for it; or else the one suggested,
    /// now or, for a suggestion turned down before, then (for an item put back after it was filed, the folder it
    /// was put back from). Where the row names none (the item stays where it is, or goes to the Trash), the folder
    /// the item is in.
    func place(of proposal: Proposal) -> URL {
        if case .folder(let folder)? = choices[proposal.id] { return folder }
        if let folder = proposal.toURL { return folder }
        if let declined = proposal.declined {
            if let from = declined.putBack, !Paths.isInTrash(from) { return URL(fileURLWithPath: from, isDirectory: true) }
            if declined.action == .move, let folder = declined.toURL { return folder }
        }
        return proposal.itemURL.deletingLastPathComponent()
    }

    /// Gives these suggestions' items the place the user chose (a folder, or the Trash) instead of the one
    /// suggested, replacing any choice made before, and ticks them: the user has said where they go. A choice
    /// for an item that changed since it was suggested is kept but not ticked; it is never filed.
    func choose(_ ids: [String], _ choice: Choice) {
        var ticking: [String] = []
        for id in ids where proposal(id) != nil {
            choices[id] = choice
            if isCurrent(id), ticked.insert(id).inserted { ticking.append(id) }
        }
        // What was given a place here is decided on this page (an item left where it was, too), with the group
        // of the place it now goes to.
        page.formUnion(ids)
        // The choice is written down, and so is a tick it made, like one made by hand (`setTicked`): both hold when
        // the page is shown again.
        let chose = ids.filter { proposal($0) != nil }
        if !chose.isEmpty, let filing = services.filing {
            marking = Task { [previous = marking] in
                await previous?.value
                switch choice {
                case .folder(let folder): await filing.proposals.choose(chose, folder: folder)
                case .trash: await filing.proposals.chooseTrash(chose)
                }
                if !ticking.isEmpty { await filing.proposals.mark(ticking, ticked: true) }
            }
        }
        rebuildRows()
        render()
    }

    // MARK: Filing

    /// Files what is ticked on the page as one step; declines what is left unticked there; notes what changed
    /// since. With nothing ticked (the button then says Done) nothing moves: every suggestion on the page is
    /// declined, and the page is done with. The next page is made from what waits then.
    @objc func fileTicked(_ sender: Any?) {
        guard let filing = services.filing else { return }
        let chosen = tickedProposals()
        // The page's unticked ones; those on later pages wait for theirs.
        let declined = proposals.filter { isAsked($0) && page.contains($0.id) && !ticked.contains($0.id) }.map(\.id)
        let stale = proposals.filter { !isCurrent($0.id) }.map(\.id)
        let left = proposals.filter { action(of: $0) == .leave }.map(\.id)
        if chosen.isEmpty {
            // Everything stays: what was unticked, and what was suggested to stay.
            let staying = declined.count + left.filter(isCurrent).count
            guard staying > 0 else { return }
            carryOut(Set(stale + declined + left), saying: "") { [weak self] in
                // Written down whether or not the page is still there.
                await filing.proposals.decide(stale, .outOfDate)
                await filing.proposals.decide(declined, .declined)
                await filing.proposals.decide(left, .filed)
                guard let self else {
                    Self.announceDecisions(in: filing.proposals)
                    return
                }
                self.announceDecisions(in: filing.proposals)
                self.lastFiling = nil
                self.showBannerMessage(staying == 1 ? "Left 1 item where it is." : "Left \(staying) items where they are.")
            }
            return
        }
        let placements = Self.placements(for: chosen, choices: choices)
        let chose = choices
        // (Kept for after the press: the page lets go of these at once.)
        let asked = Dictionary(chosen.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let line = chosen.count == 1 ? "Filing 1 item…" : "Filing \(chosen.count) items…"
        carryOut(Set(chosen.map(\.id) + declined + left + stale), saying: line) { [weak self, operations = services.operations] in
            let result = await operations.file(placements)
            // A folder that joined another gave a change for each thing in it: one proposal all the same.
            var counted = Set<String>()
            let filedIDs = result.filed.compactMap(\.proposal).filter { counted.insert($0).inserted }
            // Loose folders the filing took everything out of went to the Trash with it (no proposal of their own).
            let emptied = result.filed.filter { $0.proposal == nil }.count
            let skipped = result.skipped.filter { $0.proposal != nil }
            // What the user chose instead of the suggestion is written down with it. What the filing decided is
            // decided in its run, so that its Undo puts To Review back as it was; what was out of date stays so.
            let run = result.run
            for id in filedIDs {
                switch chose[id] {
                case .folder(let folder)?:
                    await filing.proposals.filed(id, to: folder, name: asked[id]?.name, run: run)
                case .trash?:
                    await filing.proposals.filedToTrash(id, run: run)
                case nil:
                    await filing.proposals.decide([id], .filed, run: run)
                }
            }
            // Of what was left as it was, out of date is only what is gone or has changed: an item that could not
            // be moved for another reason (its place refused it, the Trash did) is as it was, and its suggestion
            // waits.
            let gone = await Self.noLongerCurrent(skipped.compactMap(\.proposal).filter { !counted.contains($0) }.compactMap { asked[$0] })
            await filing.proposals.decide(gone + stale, .outOfDate)
            await filing.proposals.decide(declined, .declined, run: run)
            await filing.proposals.decide(left, .filed, run: run)
            // (So far whether or not the page is still there: the press was taken, and a press waiting its turn
            // behind a filing that takes long is carried out though the page was left meanwhile. The rest is
            // the page's to say.)
            guard let self else {
                Self.announceDecisions(in: filing.proposals)
                return
            }
            self.comeBack(Set(skipped.compactMap(\.proposal)).subtracting(gone).subtracting(counted))
            self.announceDecisions(in: filing.proposals)
            let leftAsWas = skipped.first.map { "\(skipped.count) left as \(skipped.count == 1 ? "it was" : "they were"): \($0.sentence)" }
            if filedIDs.isEmpty && result.madeFolders.isEmpty && emptied == 0 {
                // Nothing was done, so there is nothing to undo and no banner: said where the lines without a
                // button are. (The line was made and never shown: the banner hides when it has no filing.)
                self.lastFiling = nil
                self.showBannerMessage(leftAsWas ?? "")
            } else {
                // Something was done, and it is one step that can be undone, whether or not a suggestion was filed
                // by it (an emptied folder moved to the Trash is such a step too): the banner says it, with Undo.
                // (With no suggestion filed the banner stayed hidden, and nothing was said at all.)
                let undoName = operations.undoManager.undoActionName
                self.lastFiling = (result.run, undoName)
                self.bannerAction = .undo
                var parts: [String] = []
                if !filedIDs.isEmpty { parts.append(filedIDs.count == 1 ? "Filed 1 item." : "Filed \(filedIDs.count) items.") }
                if !result.madeFolders.isEmpty { parts.append("Made \(result.madeFolders.count) new folder\(result.madeFolders.count == 1 ? "" : "s").") }
                if emptied > 0 { parts.append("\(emptied) emptied folder\(emptied == 1 ? "" : "s") moved to the Trash.") }
                if let leftAsWas { parts.append(leftAsWas) }
                self.bannerLabel.stringValue = parts.joined(separator: " ")
                self.noteLabel.stringValue = ""
            }
        }
    }

    /// What filing the chosen proposals does, in the order it is done: what is inside a loose folder first (the
    /// deepest first), then the rest; a folder goes to the path it should have, joining a folder already there;
    /// last, each loose folder things were taken out of goes to the Trash if no file is left in it. Where the user
    /// chose a place (`choices`), it goes there; a change of what is done (to the Trash, or out of a place it was
    /// to stay in) is the user's own and carries no reason of the suggestion's, as a move made by hand.
    static func placements(for chosen: [Proposal], choices: [String: Choice] = [:]) -> [FileOperations.Placement] {
        let ordered = chosen.enumerated().sorted { a, b in
            let x = a.element.inside != nil, y = b.element.inside != nil
            if x != y { return x }
            if x, a.element.item.count != b.element.item.count { return a.element.item.count > b.element.item.count }
            return a.offset < b.offset
        }.map(\.element)
        var placements = ordered.map { proposal -> FileOperations.Placement in
            let kind: FileOperations.Placement.Kind
            let action: Proposal.Action
            let into: URL
            switch choices[proposal.id] {
            case .folder(let folder)?:
                action = .move
                into = folder
            case .trash?:
                action = .trash
                into = proposal.itemURL.deletingLastPathComponent()
            case nil:
                action = proposal.action
                into = proposal.toURL ?? proposal.itemURL.deletingLastPathComponent()
            }
            if action == .trash {
                kind = .trash
            } else if Self.isFolder(proposal.itemURL), !HomeSurvey.isRepository(proposal.itemURL) {
                kind = .join(folder: proposal.contents == true ? into : into.appendingPathComponent(proposal.name ?? proposal.itemURL.lastPathComponent, isDirectory: true))
            } else {
                // A file, a package, or a repository lying loose: one item, moved as it is. (A repository never joins
                // a folder of its name: its files would be poured into the other one's, ".git" into ".git".)
                kind = .move(into: into, name: proposal.name)
            }
            let reason = action == proposal.action ? proposal.reason : nil
            return FileOperations.Placement(item: proposal.itemURL, kind: kind, expected: proposal.identity, reason: reason, proposal: proposal.id)
        }
        let filedWhole = Set(chosen.map(\.item))
        var roots: [String] = []
        for proposal in ordered {
            if let root = proposal.inside, !roots.contains(root), !filedWhole.contains(root) { roots.append(root) }
        }
        placements += roots.map {
            FileOperations.Placement(item: URL(fileURLWithPath: $0, isDirectory: true), kind: .trashIfEmpty, reason: "Emptied by filing what was in it")
        }
        return placements
    }

    nonisolated static func isFolder(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) else { return false }
        return values.isDirectory == true && values.isPackage != true
    }

    /// The files under a folder at every depth (hidden ones and what is inside packages aside); nil when there
    /// are more than 5,000.
    nonisolated static func files(under folder: URL) -> [String]? {
        var found: [String] = []
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                                                    options: [.skipsHiddenFiles, .skipsPackageDescendants])
        while let url = walker?.nextObject() as? URL {
            if isFolder(url) { continue }
            found.append(url.standardized.path)
            if found.count > 5_000 { return nil }
        }
        return found
    }

    /// The loose folders the ticked proposals would leave without a file: each goes to the Trash with the filing.
    func foldersToBeEmptied(by chosen: [Proposal]) -> [String] {
        let moving = Set(chosen.map(\.item))
        return filesInside.compactMap { root, files -> String? in
            guard let files, !files.isEmpty, !moving.contains(root) else { return nil }
            let all = files.allSatisfy { file in
                var at = file
                while at.count > root.count {
                    if moving.contains(at) { return true }
                    at = (at as NSString).deletingLastPathComponent
                }
                return false
            }
            return all ? root : nil
        }
    }

    @objc func undoLastFiling(_ sender: Any?) {
        guard canUndoLastFiling else { return }
        services.operations.undoManager.undo()
        let undone = "The filing was undone."
        bannerLabel.stringValue = undone
        lastFiling = nil
        Task { [weak self] in
            await self?.services.operations.idle()
            // (Only its own line: a press carried out meanwhile has said what it did there.)
            if self?.bannerLabel.stringValue == undone { self?.bannerLabel.stringValue = "" }
            self?.reload()
        }
    }

    // MARK: History's actions

    func selectedRecords() -> [ChangeRecord] {
        historyTable.selectedRowIndexes.compactMap { index in
            if case .record(let id) = historyRows[safe: index] { return record(id) }
            return nil
        }
    }

    /// Where a recorded item is now, when it can be found.
    func nowURL(of record: ChangeRecord) -> URL? {
        switch whereabouts[record.id] {
        case .there?, .changedSince?: return record.toURL
        case .movedTo(let url)?, .inTrash(let url)?: return url
        default: return nil
        }
    }

    /// True when the change can be taken back: the item is found, and it had a place before.
    func canPutBack(_ record: ChangeRecord) -> Bool {
        guard let from = record.fromURL, record.action != .newFolder, let now = nowURL(of: record) else { return false }
        // Already back where it was.
        if Location.key(now) == Location.key(from) { return false }
        switch whereabouts[record.id] {
        case .there?, .movedTo?, .inTrash?: return true
        default: return false
        }
    }

    /// The selected suggestion's item, or the selected change's item where it is now, selected in its folder (the
    /// window's Show in Enclosing Folder, which goes by the page's selected items).
    @objc private func showSelected(_ sender: Any?) {
        guard !selectedItems.isEmpty else { return }
        (view.window?.windowController as? BrowserWindowController)?.showInEnclosingFolder(sender)
    }

    /// Put Back: each selected change taken back, the item returned to where it was before it, as one step.
    @objc func putBackSelected(_ sender: Any?) {
        let chosen = selectedRecords().filter(canPutBack)
        putBack(chosen, actionName: chosen.count == 1 ? "Put Back" : "Put Back \(chosen.count) Items")
    }

    /// The changes made in the same go as the selected ones (one filing, one move of several items), when the
    /// selection is within one go; nothing otherwise.
    private func madeWithSelection() -> [ChangeRecord] {
        let selected = selectedRecords()
        guard let run = selected.first?.run, selected.allSatisfy({ $0.run == run }) else { return [] }
        return records.filter { $0.run == run && $0.cause == nil }
    }

    /// What Put Back All puts back: of the changes made in the same go as the selection, those that can be put
    /// back now. Nothing when that would be no more than Put Back does for the selection (every one of them is
    /// selected and the go made no folder): the two buttons would do the same.
    func allToPutBack() -> [ChangeRecord] {
        let together = madeWithSelection()
        let all = together.filter(canPutBack)
        guard !all.isEmpty else { return [] }
        let selected = Set(selectedRecords().map(\.id))
        let more = all.contains { !selected.contains($0.id) } || together.contains { $0.action == .newFolder }
        return more ? all : []
    }

    /// "Put Back All 6": the number is how many items go back, so that All is not read as all of History.
    static func putBackAllTitle(_ count: Int) -> String {
        count >= 2 ? "Put Back All \(count)" : "Put Back All"
    }

    /// Put Back All: every change made in the same go as the selected one taken back, newest first, and the
    /// folders that go made moved to the Trash when nothing is in them.
    @objc func putBackAll(_ sender: Any?) {
        let all = allToPutBack()
        guard !all.isEmpty else { return }
        putBack(all, actionName: all.count == 1 ? "Put Back" : "Put Back \(all.count) Items",
                alsoFolders: madeWithSelection().filter { $0.action == .newFolder })
    }

    private func putBack(_ chosen: [ChangeRecord], actionName: String, alsoFolders: [ChangeRecord] = []) {
        guard working == nil, !chosen.isEmpty || !alsoFolders.isEmpty else { return }
        let when = chosen.first.map { $0.time.formatted(date: .abbreviated, time: .shortened) } ?? ""
        // Where each is now, as the press saw it: the page may read the records again while it is carried out.
        let nows = Dictionary(chosen.compactMap { record in nowURL(of: record).map { (record.id, $0) } }, uniquingKeysWith: { first, _ in first })
        var placements: [FileOperations.Placement] = chosen.compactMap { record in
            guard let now = nows[record.id], let from = record.fromURL else { return nil }
            return FileOperations.Placement(item: now, kind: .move(into: from.deletingLastPathComponent(), name: from.lastPathComponent),
                                            expected: record.identity, reason: "Put back from \(Self.what(record).lowercased()) of \(when)")
        }
        // The folders a filing made, innermost first, only if nothing is in them once the items are back.
        placements += alsoFolders.sorted { $0.to.count > $1.to.count }.map {
            FileOperations.Placement(item: $0.toURL, kind: .trashIfEmpty, reason: "Made by the filing that was undone")
        }
        let count = chosen.isEmpty ? alsoFolders.count : chosen.count
        let filing = services.filing
        carryOut([], saying: count == 1 ? "Putting 1 item back…" : "Putting \(count) items back…") { [weak self, operations = services.operations] in
            let result = await operations.file(placements, actionName: actionName)
            // A filed item put back says the suggestion was not wanted: it is turned down, and the item waits with
            // what stays where it is, saying where it was put back from; the Put Back's Undo takes that back.
            if let filing {
                var back: [String: (from: URL, to: [URL])] = [:]
                for record in chosen {
                    guard let id = record.proposal, let now = nows[record.id],
                          let moved = result.filed.first(where: { $0.from.standardized.path == now.standardized.path }) else { continue }
                    back[id, default: (now.deletingLastPathComponent(), [])].to.append(moved.to)
                }
                for (id, put) in back.sorted(by: { $0.key < $1.key }) {
                    await filing.proposals.putBack(id, from: put.from, to: put.to, run: result.run)
                }
            }
            guard let self else { return }
            let left = result.skipped.first.map { "\(result.skipped.count) left: \($0.sentence)" }
            if result.filed.isEmpty {
                // Nothing to undo, so no banner: said where the lines without a button are. (The line was put in
                // the banner whatever its button was for, the record of a run included; with Undo and no step to
                // take back the banner hides, and a Put Back that could put nothing back said nothing.)
                self.lastFiling = nil
                self.showBannerMessage(left ?? "")
            } else {
                self.lastFiling = (result.run, operations.undoManager.undoActionName)
                self.bannerAction = .undo
                let line = result.filed.count == 1 ? "Put back 1 item." : "Put back \(result.filed.count) items."
                self.bannerLabel.stringValue = line + (left.map { " " + $0 } ?? "")
                self.note("")
            }
        }
    }

    // MARK: Open and menus

    @objc private func openClicked(_ sender: Any?) {
        openSelection()
    }

    private func openSelection() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        delegate?.content(self, open: items, modifiers: [])
    }

    private func menuForSelection() -> NSMenu? {
        let menu = NSMenu()
        switch mode {
        case .review:
            guard !selectedProposalIDs.isEmpty else { return nil }
            menu.addItem(withTitle: "Tick", action: #selector(tickSelected(_:)), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Untick", action: #selector(untickSelected(_:)), keyEquivalent: "").target = self
            // Another place for the selected items than the suggested one, whatever was suggested.
            menu.addItem(withTitle: "File Elsewhere…", action: #selector(fileSelectedElsewhere(_:)), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Move to Trash", action: #selector(trashSelected(_:)), keyEquivalent: "").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Open", action: #selector(openClicked(_:)), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Show in Enclosing Folder", action: #selector(showSelected(_:)), keyEquivalent: "").target = self
            menu.addItem(Self.getInfoItem())
        case .history:
            let selected = selectedRecords()
            guard !selected.isEmpty else { return nil }
            // The same words and the same rules as the buttons in the top row; Show in Enclosing Folder (also
            // Command-R) and Get Info are here only, for the items that can be found.
            menu.autoenablesItems = false
            let all = allToPutBack()
            let found = selected.contains { nowURL(of: $0) != nil }
            for (title, action, enabled) in [
                ("Show in Enclosing Folder", #selector(showSelected(_:)), found),
                ("Put Back", #selector(putBackSelected(_:)), selected.allSatisfy(canPutBack) && working == nil),
                (Self.putBackAllTitle(all.count), #selector(putBackAll(_:)), !all.isEmpty && working == nil),
            ] {
                let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                item.target = self
                item.isEnabled = enabled
            }
            menu.addItem(.separator())
            let info = Self.getInfoItem()
            info.isEnabled = found
            menu.addItem(info)
        }
        return menu
    }

    /// Get Info, as in every file menu: no target, so that it goes up to the window, which opens Explorer's own
    /// Info window for the page's selected items (a suggestion's item, or where a recorded item is now).
    static func getInfoItem() -> NSMenuItem {
        NSMenuItem(title: "Get Info", action: #selector(BrowserWindowController.getInfo(_:)), keyEquivalent: "")
    }

    @objc private func tickSelected(_ sender: Any?) { tickSelection(true) }
    @objc private func untickSelected(_ sender: Any?) { tickSelection(false) }

    private func tickSelection(_ on: Bool) {
        setTicked(selectedProposalIDs, on)
    }
}

/// The page's lists: Return opens the selection, Space does what the page says (ticks in To Review, Quick
/// Look in History), and a right-click selects the row under it before asking for the menu.
final class FilingTableView: NSTableView {
    var onOpen: (() -> Void)?
    var onSpace: (() -> Void)?
    var onMenu: (() -> NSMenu?)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            onOpen?()
            return
        }
        if event.keyCode == 49, let onSpace {
            onSpace()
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

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// The Filing page's own view: it takes files dropped on it, with a highlight and a word while they are over it.
final class FilingDropView: NSView {
    var onDrop: (([URL]) -> Bool)?
    private let hint = NSTextField(labelWithString: "Drop to get a suggestion for where it goes")
    private var highlighted = false {
        didSet {
            layer?.borderWidth = highlighted ? 3 : 0
            hint.isHidden = !highlighted
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        layer?.cornerRadius = 6
        registerForDraggedTypes([.fileURL])
        hint.font = .systemFont(ofSize: 15, weight: .semibold)
        hint.textColor = .controlAccentColor
        hint.isHidden = true
        hint.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hint, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([hint.centerXAnchor.constraint(equalTo: centerXAnchor), hint.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -70)])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    static func files(on pasteboard: NSPasteboard) -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard onDrop != nil, !Self.files(on: sender.draggingPasteboard).isEmpty else { return [] }
        highlighted = true
        return .generic
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { highlighted ? .generic : [] }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { highlighted = false }
    override func draggingEnded(_ sender: any NSDraggingInfo) { highlighted = false }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        highlighted = false
        let files = Self.files(on: sender.draggingPasteboard)
        return !files.isEmpty && (onDrop?(files) ?? false)
    }
}
