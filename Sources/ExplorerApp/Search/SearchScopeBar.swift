import AppKit
import ExplorerCore
import ExplorerSearch

/// The bar under the toolbar while a search is shown, as in Finder: "Search:" and where to look (This Mac,
/// the folder the search started in, "Network" while a server is connected, and "Other…" for places of
/// the user's choosing); at its right Save and "+"; under it the criteria rows "+" adds (Option-click
/// adds a group).
public final class SearchScopeBarController: NSSplitViewItemAccessoryViewController {
    /// Called when the user picks another place to search.
    public var onChoose: ((SearchArea) -> Void)?
    /// Called when "Other…" (or the places chosen before) is clicked: the window asks which places.
    public var onChooseOther: (() -> Void)?
    /// Called when the criteria rows change.
    public var onCriteriaChange: ((SearchCriterion?) -> Void)?
    /// Called when Save is clicked.
    public var onSave: (() -> Void)?
    /// The criteria rows.
    let criteria = SearchCriteriaEditor()
    private let saveButton = NSButton(title: "Save", target: nil, action: nil)
    private let addButton = NSButton()
    private var height: NSLayoutConstraint?
    private var criteriaHeight: NSLayoutConstraint?
    static let barHeight: CGFloat = 34
    /// A line under the choices for something the user should know about this search; hidden when empty.
    public var note: String = "" {
        didSet {
            noteLabel.stringValue = note
            noteLabel.isHidden = note.isEmpty
        }
    }

    private let label = NSTextField(labelWithString: "Search:")
    let choices = NSSegmentedControl(labels: ["This Mac"], trackingMode: .selectOne, target: nil, action: nil)
    private let noteLabel = NSTextField(labelWithString: "")
    /// The folder the search started in, when it started in one.
    public private(set) var folder: URL?

    public override func loadView() {
        let bar = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: Self.barHeight))
        label.textColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        choices.segmentStyle = .roundRect
        choices.controlSize = .small
        choices.target = self
        choices.action = #selector(choiceClicked(_:))
        choices.setAccessibilityLabel("Search in")
        noteLabel.textColor = .secondaryLabelColor
        noteLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        noteLabel.lineBreakMode = .byTruncatingTail
        noteLabel.isHidden = true
        let row = NSStackView(views: [label, choices, noteLabel])
        row.orientation = .horizontal
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(row)

        saveButton.bezelStyle = .push
        saveButton.controlSize = .small
        saveButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        saveButton.target = self
        saveButton.action = #selector(saveClicked(_:))
        saveButton.toolTip = "Save this search as a smart folder"
        addButton.bezelStyle = .push
        addButton.controlSize = .small
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Add a criterion")
        addButton.imagePosition = .imageOnly
        addButton.target = self
        addButton.action = #selector(addClicked(_:))
        addButton.toolTip = "Add a criterion (Option-click: a group of criteria)"
        let buttons = NSStackView(views: [saveButton, addButton])
        buttons.orientation = .horizontal
        buttons.spacing = 6
        buttons.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(buttons)

        let editor = criteria.ruleEditor
        editor.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(editor)
        let criteriaHeight = editor.heightAnchor.constraint(equalToConstant: 0)
        let height = bar.heightAnchor.constraint(equalToConstant: Self.barHeight)
        self.criteriaHeight = criteriaHeight
        self.height = height
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: bar.topAnchor, constant: Self.barHeight / 2),
            buttons.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -12),
            buttons.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            editor.topAnchor.constraint(equalTo: bar.topAnchor, constant: Self.barHeight),
            editor.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            editor.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            criteriaHeight,
            height,
        ])
        editor.isHidden = true
        criteria.onHeightChange = { [weak self] rows in self?.criteriaHeightChanged(rows) }
        criteria.onChange = { [weak self] criterion in self?.onCriteriaChange?(criterion) }
        view = bar
    }

    /// The bar grows by the rows' height, and the rows are hidden when there are none.
    private func criteriaHeightChanged(_ rows: CGFloat) {
        criteriaHeight?.constant = rows
        height?.constant = Self.barHeight + rows
        criteria.ruleEditor.isHidden = rows == 0
    }

    /// "+": a criterion row, or with Option a group ("Any of the following are true") with one row.
    @objc private func addClicked(_ sender: Any?) {
        let option = NSApp.currentEvent?.modifierFlags.contains(.option) ?? false
        criteria.addRow(group: option)
    }

    @objc private func saveClicked(_ sender: Any?) {
        onSave?()
    }

    /// Shows the rows a place carries; none takes every row away.
    public func showCriteria(_ filter: SearchFilter?) {
        // A window that has never searched has nothing to take away.
        guard filter != nil || criteria.hasRows else { return }
        loadViewIfNeeded()
        // (A search that has tokens in its field and no rows carries an empty list of rows: no rows.)
        let shown = filter.flatMap { SearchCriterion(filter: $0) }.flatMap { $0 == .all([]) ? nil : $0 }
        guard shown?.filter() != criteria.criterion?.filter() else { return }
        criteria.show(shown)
    }

    /// What each segment stands for, in order.
    enum Choice: Equatable {
        case thisMac
        case folder(URL)
        case network
        /// "Other…", or the places chosen with it.
        case other
    }

    private(set) var shownChoices: [Choice] = [.thisMac]
    private var shownArea: SearchArea = .thisMac

    /// Shows the choices for a search, with the one being searched selected: This Mac; the folder it
    /// started in when there is one (in quotes, as Finder writes it); "Network" while a server is connected
    /// (or while that is what is searched); and "Other…", which reads as the place chosen ("“Projects”") or
    /// as their number ("3 Places", Finder's wording) once places were chosen.
    public func show(area: SearchArea, startedIn folder: URL?, hasServers: Bool = false) {
        loadViewIfNeeded()
        self.folder = folder
        shownArea = area
        var choices: [Choice] = [.thisMac]
        var labels = ["This Mac"]
        if let folder {
            choices.append(.folder(folder))
            labels.append("“\(PlaceTitle.name(of: .folder(folder)))”")
        }
        if hasServers || area == .network {
            choices.append(.network)
            labels.append("Network")
        }
        choices.append(.other)
        if case .places(let urls) = area, !urls.isEmpty {
            labels.append(urls.count == 1 ? "“\(PlaceTitle.name(of: .folder(urls[0])))”" : "\(urls.count) Places")
        } else {
            labels.append("Other…")
        }
        shownChoices = choices
        self.choices.segmentCount = labels.count
        for (index, title) in labels.enumerated() {
            self.choices.setLabel(title, forSegment: index)
            self.choices.setWidth(0, forSegment: index)
        }
        self.choices.selectedSegment = segment(for: area)
    }

    /// The segment that stands for an area.
    private func segment(for area: SearchArea) -> Int {
        let wanted: Choice
        switch area {
        case .thisMac: wanted = .thisMac
        case .folder(let url): wanted = folder.map { _ in .folder(url) } ?? .thisMac
        case .network: wanted = .network
        case .places: wanted = .other
        }
        return shownChoices.firstIndex { choice in
            if case .folder = choice, case .folder = wanted { return true }
            return choice == wanted
        } ?? 0
    }

    @objc private func choiceClicked(_ sender: Any?) {
        choose(segment: choices.selectedSegment)
    }

    /// What a click on a segment does.
    func choose(segment index: Int) {
        guard shownChoices.indices.contains(index) else { return }
        switch shownChoices[index] {
        case .thisMac: onChoose?(.thisMac)
        case .folder(let url): onChoose?(.folder(url))
        case .network: onChoose?(.network)
        case .other:
            // Until places are chosen the search stays where it was: the highlight goes back there.
            choices.selectedSegment = segment(for: shownArea)
            onChooseOther?()
        }
    }
}
