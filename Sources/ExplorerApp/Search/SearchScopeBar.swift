import AppKit
import ExplorerCore
import ExplorerSearch

/// The bar under the toolbar while a search is shown, as in Finder: "Search:" and where to look (This Mac,
/// the folder the search started in, "Network" while a server is connected, and "Other…" for places of
/// the user's choosing); at its right Save and "+"; under it the criteria rows "+" adds (Option-click
/// adds a group).
///
/// Explorer's own, where files can also be searched by meaning: left of Save, how the search finds things
/// ("Spotlight", "Semantic"). A search by meaning has no criteria rows and is not saved as a smart folder:
/// in place of Save and "+" it has "Folders…", for the folders that are read, and the words after the
/// choices say what has been read of them.
public final class SearchScopeBarController: NSSplitViewItemAccessoryViewController {
    /// Called when the user picks another place to search.
    public var onChoose: ((SearchArea) -> Void)?
    /// Called when "Other…" (or the places chosen before) is clicked: the window asks which places.
    public var onChooseOther: (() -> Void)?
    /// Called when the criteria rows change.
    public var onCriteriaChange: ((SearchCriterion?) -> Void)?
    /// Called when Save is clicked.
    public var onSave: (() -> Void)?
    /// Called when the user picks how the search finds things.
    public var onChooseKind: ((SearchKind) -> Void)?
    /// Called when "Folders…" is clicked.
    public var onChooseFolders: (() -> Void)?
    /// The criteria rows.
    let criteria = SearchCriteriaEditor()
    let saveButton = NSButton(title: "Save", target: nil, action: nil)
    let addButton = NSButton()
    /// How the search finds things: Spotlight's way, or by meaning. In the bar only where both are offered.
    let kinds = NSSegmentedControl(labels: ["Spotlight", "Semantic"], trackingMode: .selectOne, target: nil, action: nil)
    /// The folders a search by meaning reads.
    let foldersButton = NSButton(title: "Folders…", target: nil, action: nil)
    /// What each segment of `kinds` stands for.
    static let kindOrder: [SearchKind] = [.spotlight, .semantic]
    private var height: NSLayoutConstraint?
    private var criteriaHeight: NSLayoutConstraint?
    static let barHeight: CGFloat = 34
    /// A line under the choices for something the user should know about this search; hidden when empty.
    public var note: String = "" {
        didSet {
            guard note != oldValue else { return }
            noteLabel.stringValue = note
            fit()
        }
    }

    /// More about the note, shown when the pointer rests on it.
    public var noteToolTip: String? {
        didSet { noteLabel.toolTip = noteToolTip }
    }

    let label = NSTextField(labelWithString: "Search:")
    let choices = NSSegmentedControl(labels: ["This Mac"], trackingMode: .selectOne, target: nil, action: nil)
    let noteLabel = NSTextField(labelWithString: "")
    /// The folder the search started in, when it started in one.
    public private(set) var folder: URL?

    public override func loadView() {
        let bar = BarView(frame: NSRect(x: 0, y: 0, width: 600, height: Self.barHeight))
        bar.onResize = { [weak self] in self?.fit() }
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
        // The note is the first to give way: it is cut short before anything else in the bar moves.
        noteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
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
        kinds.segmentStyle = .roundRect
        kinds.controlSize = .small
        kinds.target = self
        kinds.action = #selector(kindClicked(_:))
        kinds.setAccessibilityLabel("Search with")
        kinds.setToolTip("Find files by their names and contents", forSegment: 0)
        kinds.setToolTip("Find files by what they say or show", forSegment: 1)
        kinds.selectedSegment = 0
        kinds.isHidden = true
        foldersButton.bezelStyle = .push
        foldersButton.controlSize = .small
        foldersButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        foldersButton.target = self
        foldersButton.action = #selector(foldersClicked(_:))
        foldersButton.toolTip = "Choose the folders that are searched by meaning"
        foldersButton.isHidden = true
        let buttons = NSStackView(views: [kinds, foldersButton, saveButton, addButton])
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
        fit()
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

    @objc private func foldersClicked(_ sender: Any?) {
        onChooseFolders?()
    }

    @objc private func kindClicked(_ sender: Any?) {
        chooseKind(segment: kinds.selectedSegment)
    }

    /// What a click on a segment of the kinds does.
    func chooseKind(segment index: Int) {
        guard Self.kindOrder.indices.contains(index), Self.kindOrder[index] != kind else { return }
        // The search decides: until it has changed, the highlight stays on the kind being shown.
        kinds.selectedSegment = Self.kindOrder.firstIndex(of: kind) ?? 0
        onChooseKind?(Self.kindOrder[index])
    }

    /// The kind of the search being shown.
    public private(set) var kind: SearchKind = .spotlight
    /// Whether the kinds are offered: where there is a search by meaning.
    public private(set) var offersKinds = false

    /// Shows how the search finds things, and whether there is a choice. A search by meaning has
    /// "Folders…" where Spotlight's has Save and "+".
    public func show(kind: SearchKind, offersKinds: Bool) {
        loadViewIfNeeded()
        self.kind = kind
        self.offersKinds = offersKinds
        kinds.selectedSegment = Self.kindOrder.firstIndex(of: kind) ?? 0
        let byMeaning = kind == .semantic
        foldersButton.isHidden = !byMeaning
        saveButton.isHidden = byMeaning
        addButton.isHidden = byMeaning
        fit()
    }

    // MARK: A narrow bar

    /// What a bar too narrow for everything keeps.
    struct Fit: Equatable {
        var note = true
        var label = true
        var kinds = true
    }

    /// The least of the note that is worth showing: under this it is left out.
    static let leastNote: CGFloat = 60

    /// What a bar `width` wide shows, given the widths of its parts (`kinds` is 0 where they are not
    /// offered, `note` 0 where there is none; `buttons` are the ones at the right besides the kinds). The
    /// places to search and the buttons always stay. What gives way, in order: the note, "Search:", and
    /// last the kinds, which the toolbar's button beside the search field switches as well.
    static func fit(width: CGFloat, label: CGFloat, choices: CGFloat, note: CGFloat, kinds: CGFloat, buttons: CGFloat) -> Fit {
        func needed(label showsLabel: Bool, kinds showsKinds: Bool) -> CGFloat {
            // The edges (12 each), the gap between the choices and the buttons (8), and the gaps inside.
            32 + (showsLabel ? label + 8 : 0) + choices + (showsKinds && kinds > 0 ? kinds + 6 : 0) + buttons
        }
        if note > 0, needed(label: true, kinds: true) + 8 + min(note, leastNote) <= width { return Fit() }
        if needed(label: true, kinds: true) <= width { return Fit(note: false) }
        if needed(label: false, kinds: true) <= width { return Fit(note: false, label: false) }
        return Fit(note: false, label: false, kinds: false)
    }

    /// What the bar shows now.
    private(set) var shown = Fit()

    /// Shows what fits in the bar's width.
    func fit() {
        guard isViewLoaded else { return }
        let buttons = (foldersButton.isHidden ? 0 : foldersButton.fittingSize.width)
            + (saveButton.isHidden ? 0 : saveButton.fittingSize.width)
            + (addButton.isHidden ? 0 : addButton.fittingSize.width)
            + (saveButton.isHidden || addButton.isHidden ? 0 : 6)
        let fit = Self.fit(width: view.bounds.width, label: label.fittingSize.width, choices: choices.fittingSize.width,
                           note: note.isEmpty ? 0 : noteLabel.fittingSize.width,
                           kinds: offersKinds ? kinds.fittingSize.width : 0, buttons: buttons)
        shown = fit
        let hidden = (note: note.isEmpty || !fit.note, label: !fit.label, kinds: !offersKinds || !fit.kinds)
        if noteLabel.isHidden != hidden.note { noteLabel.isHidden = hidden.note }
        if label.isHidden != hidden.label { label.isHidden = hidden.label }
        if kinds.isHidden != hidden.kinds { kinds.isHidden = hidden.kinds }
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
        fit()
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

/// The bar's own view: it says when its width changes, so that the bar shows what fits.
private final class BarView: NSView {
    var onResize: (() -> Void)?
    private var fittedWidth: CGFloat = -1

    override func layout() {
        super.layout()
        guard abs(bounds.width - fittedWidth) > 0.5 else { return }
        fittedWidth = bounds.width
        onResize?()
    }
}
