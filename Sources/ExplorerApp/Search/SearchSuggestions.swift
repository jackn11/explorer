import AppKit
import ExplorerCore
import ExplorerSearch

/// One of the suggestions under the search field: what Finder offers while words are typed there. Chosen,
/// it becomes a filter of the search (a row of the criteria) and the typed words go.
struct SearchSuggestion: Equatable {
    /// Finder's heading for the suggestion's kind: "Filenames", "Kinds", "Tags".
    var heading: String
    var title: String
    /// The row the suggestion becomes.
    var criterion: SearchCriterion
}

enum SearchSuggestions {
    /// The dates offered: Finder's words for them, each as a row "Last modified date is …".
    static let dates: [(title: String, condition: SearchCriterion.DateCondition)] = [
        ("Today", .today), ("Yesterday", .yesterday), ("This Week", .thisWeek), ("This Month", .thisMonth), ("This Year", .thisYear),
    ]

    /// The suggestions for what is typed: the words as a name ("Name matches: report"), every kind of
    /// Finder's Kind list one of whose words starts with what is typed, the dates whose words do ("to" is
    /// Today), and every tag whose name does. Nothing for an empty field.
    static func suggestions(for text: String, tags: [String], now: Date = Date(), calendar: Calendar = .current) -> [SearchSuggestion] {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return [] }
        var found = [SearchSuggestion(heading: "Filenames", title: "Name matches: " + typed, criterion: .name(.matches, typed))]
        func starts(_ name: String) -> Bool {
            name.split(separator: " ").contains { $0.range(of: typed, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil }
                || name.range(of: typed, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
        }
        for kind in Choice.kinds {
            guard let criterion = kind.criterion, starts(kind.title) else { continue }
            found.append(SearchSuggestion(heading: "Kinds", title: kind.title, criterion: criterion))
        }
        for date in dates where starts(date.title) {
            found.append(SearchSuggestion(heading: "Dates", title: date.title, criterion: .date(.modified, date.condition)))
        }
        if let date = typedDate(typed, now: now, calendar: calendar) {
            found.append(SearchSuggestion(heading: "Dates", title: date.title, criterion: date.criterion))
        }
        for tag in tags where starts(tag) {
            found.append(SearchSuggestion(heading: "Tags", title: tag, criterion: .tag(tag)))
        }
        return found
    }

    /// A day, a month or a year that was typed ("12 nov", "november 2025", "2024", "2026-11-12"), as rows
    /// of "Last modified date …": exactly that day, or after the day before the month or year begins and
    /// before the day after it ends. A day or a month typed without its year is the latest one that is not
    /// in the future. Nil for anything else.
    static func typedDate(_ typed: String, now: Date, calendar: Calendar) -> (title: String, criterion: SearchCriterion)? {
        let words = typed.lowercased().split(whereSeparator: { " ,./-".contains($0) }).map(String.init)
        guard !words.isEmpty, words.count <= 3 else { return nil }
        func year(_ word: String) -> Int? {
            guard word.count == 4, let value = Int(word), (1970...2100).contains(value) else { return nil }
            return value
        }
        func month(_ word: String) -> Int? {
            guard word.count >= 3, word.allSatisfy(\.isLetter) else { return nil }
            return calendar.monthSymbols.firstIndex { $0.lowercased().hasPrefix(word) }.map { $0 + 1 }
        }
        func day(_ word: String) -> Int? {
            guard word.count <= 2, let value = Int(word), (1...31).contains(value) else { return nil }
            return value
        }
        func start(_ year: Int, _ month: Int = 1, _ day: Int = 1) -> Date? {
            var parts = DateComponents()
            parts.year = year
            parts.month = month
            parts.day = day
            guard let date = calendar.date(from: parts) else { return nil }
            // (The 31st of a month of 30 days is not a day.)
            return calendar.component(.day, from: date) == day ? date : nil
        }
        func written(_ date: Date, _ format: String) -> String {
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.locale = calendar.locale ?? .current
            formatter.timeZone = calendar.timeZone
            formatter.setLocalizedDateFormatFromTemplate(format)
            return formatter.string(from: date)
        }
        /// The rows for the days from `first` up to, not including, `end`.
        func span(_ first: Date, _ end: Date) -> SearchCriterion {
            .all([.date(.modified, .after(calendar.date(byAdding: .day, value: -1, to: first) ?? first)), .date(.modified, .before(end))])
        }
        let thisYear = calendar.component(.year, from: now)
        /// The latest year in which the day (or the month's first day) is not after today.
        func latestYear(_ month: Int, _ day: Int = 1) -> Int? {
            [thisYear, thisYear - 1].first { start($0, month, day).map { $0 <= now } ?? false }
        }
        var wantedYear: Int?, wantedMonth: Int?, wantedDay: Int?
        switch words.count {
        case 1:
            if let value = year(words[0]) {
                guard let first = start(value), let end = start(value + 1) else { return nil }
                return (String(value), span(first, end))
            }
            wantedMonth = month(words[0])
        case 2:
            if let m = month(words[0]), let y = year(words[1]) {
                (wantedMonth, wantedYear) = (m, y)
            } else if let m = month(words[0]), let d = day(words[1]) {
                (wantedMonth, wantedDay) = (m, d)
            } else if let d = day(words[0]), let m = month(words[1]) {
                (wantedMonth, wantedDay) = (m, d)
            }
        default:
            if let y = year(words[0]), let m = Int(words[1]), (1...12).contains(m), let d = day(words[2]) {
                (wantedYear, wantedMonth, wantedDay) = (y, m, d)
            } else if let d = day(words[0]), let m = month(words[1]), let y = year(words[2]) {
                (wantedYear, wantedMonth, wantedDay) = (y, m, d)
            } else if let m = month(words[0]), let d = day(words[1]), let y = year(words[2]) {
                (wantedYear, wantedMonth, wantedDay) = (y, m, d)
            }
        }
        guard let wantedMonth else { return nil }
        if let wantedDay {
            guard let chosenYear = wantedYear ?? latestYear(wantedMonth, wantedDay), let date = start(chosenYear, wantedMonth, wantedDay) else { return nil }
            return (written(date, "dMMMMy"), .date(.modified, .exactly(date)))
        }
        guard let chosenYear = wantedYear ?? latestYear(wantedMonth), let first = start(chosenYear, wantedMonth),
              let end = calendar.date(byAdding: .month, value: 1, to: first) else { return nil }
        return (written(first, "MMMMy"), span(first, end))
    }

    /// The rows of a search with one more: the suggestion's, after the ones there are.
    static func adding(_ suggestion: SearchSuggestion, to rows: SearchCriterion?) -> SearchCriterion {
        switch rows {
        case nil: return suggestion.criterion
        case .all(let parts)?: return .all(parts + [suggestion.criterion])
        case let other?: return .all([other, suggestion.criterion])
        }
    }
}

/// The list of suggestions under the search field: a small table in a borderless child window of the
/// browser window, built as the address bar's list is (`SuggestionPanel`). It never takes the keyboard:
/// typing stays in the search field, which moves the highlight and takes the highlighted row.
final class SearchSuggestionPanel: ExplorerPanel, NSTableViewDataSource, NSTableViewDelegate {
    static let rowHeight: CGFloat = 24
    static let headingHeight: CGFloat = 20
    static let padding: CGFloat = 5
    static let minimumWidth: CGFloat = 260

    /// One line of the list: a heading, or a suggestion (by its place among the suggestions).
    enum Line: Equatable {
        case heading(String)
        case suggestion(Int)
    }

    /// A suggestion was clicked.
    var onPick: ((Int) -> Void)?
    private(set) var suggestions: [SearchSuggestion] = []
    private(set) var lines: [Line] = []
    private let table = NSTableView()
    private let scroll = NSScrollView()

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.minimumWidth, height: 100),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        animationBehavior = .none
        isExcludedFromWindowsMenu = true
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]

        let backdrop = NSVisualEffectView()
        backdrop.material = .menu
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 10
        backdrop.layer?.masksToBounds = true
        contentView = backdrop

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("suggestion"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.setAccessibilityLabel("Search suggestions")

        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: Self.padding),
            scroll.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -Self.padding),
            scroll.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: Self.padding),
            scroll.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor, constant: -Self.padding),
        ])
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The lines for some suggestions: each run of one heading under that heading.
    static func lines(for suggestions: [SearchSuggestion]) -> [Line] {
        var lines: [Line] = []
        for (index, suggestion) in suggestions.enumerated() {
            if index == 0 || suggestions[index - 1].heading != suggestion.heading { lines.append(.heading(suggestion.heading)) }
            lines.append(.suggestion(index))
        }
        return lines
    }

    /// The highlighted suggestion (its place among the suggestions), if any. A heading is never highlighted.
    var highlighted: Int? {
        get {
            guard lines.indices.contains(table.selectedRow), case .suggestion(let index) = lines[table.selectedRow] else { return nil }
            return index
        }
        set {
            if let index = newValue, let row = lines.firstIndex(of: .suggestion(index)) {
                table.selectRowIndexes([row], byExtendingSelection: false)
                table.scrollRowToVisible(row)
            } else {
                table.deselectAll(nil)
            }
        }
    }

    /// Moves the highlight to the next suggestion (or the previous one); from none, to the first (or the
    /// last). It stops at the ends.
    func moveHighlight(by step: Int) {
        guard !suggestions.isEmpty else { return }
        guard let current = highlighted else {
            highlighted = step > 0 ? 0 : suggestions.count - 1
            return
        }
        highlighted = min(max(current + step, 0), suggestions.count - 1)
    }

    /// Shows the suggestions under `anchor` (the search field's frame in screen coordinates), as a child of
    /// `parent`, at the parent's window level so that it is covered by whatever covers the parent.
    func show(_ suggestions: [SearchSuggestion], under anchor: NSRect, of parent: NSWindow) {
        self.suggestions = suggestions
        lines = Self.lines(for: suggestions)
        table.reloadData()
        table.deselectAll(nil)

        let rows = lines.reduce(CGFloat(0)) { height, line in
            if case .heading = line { return height + Self.headingHeight }
            return height + Self.rowHeight
        }
        let height = rows + 2 * Self.padding
        let width = max(anchor.width, Self.minimumWidth)
        // Its right edge under the field's: the field stands at the window's right end.
        var frame = NSRect(x: anchor.maxX - width, y: anchor.minY - 4 - height, width: width, height: height)
        if let visible = parent.screen?.visibleFrame {
            if frame.minX < visible.minX { frame.origin.x = visible.minX }
            if frame.maxX > visible.maxX { frame.origin.x = max(visible.minX, visible.maxX - width) }
        }
        setFrame(frame, display: true)

        hiddenPlacement = (parent as? any HiddenPlaceable)?.hiddenPlacement
        level = parent.level
        if self.parent !== parent {
            self.parent?.removeChildWindow(self)
            parent.addChildWindow(self, ordered: .above)
        }
        orderFront(nil)
    }

    func hide() {
        guard isVisible || parent != nil else { return }
        parent?.removeChildWindow(self)
        orderOut(nil)
        suggestions = []
        lines = []
        table.reloadData()
    }

    @objc private func rowClicked() {
        guard lines.indices.contains(table.clickedRow), case .suggestion(let index) = lines[table.clickedRow] else { return }
        onPick?(index)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { lines.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .heading = lines[row] { return Self.headingHeight }
        return Self.rowHeight
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .heading = lines[row] { return false }
        return true
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        let cell = NSTableCellView()
        cell.addSubview(label)
        cell.textField = label
        switch lines[row] {
        case .heading(let title):
            label.stringValue = title
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
            label.textColor = .secondaryLabelColor
        case .suggestion(let index):
            label.stringValue = suggestions[index].title
            label.font = .systemFont(ofSize: NSFont.systemFontSize)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SearchSuggestionRowView() }
}

/// The highlighted suggestion is drawn in the accent colour although the list never has the keyboard.
private final class SearchSuggestionRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set {}
    }
}
