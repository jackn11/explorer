import AppKit
import ExplorerCore
import ExplorerSearch

/// Finder's criteria rows under the scope bar: "Kind is PDF", "Name contains …", "Last opened date is
/// within last 7 days", and the groups Option-click on "+" makes ("Any of the following are true").
///
/// Built on `NSRuleEditor`, as Finder's own rows are (its `TSearchCriteriaViewController` adopts
/// `NSRuleEditorDelegate`; `NSPredicateEditor` cannot carry the query language's `cdw` or `$time`). The
/// rows are read into a `SearchCriterion` whenever they change; rows next to each other must all be true,
/// as in Finder.
///
/// Words and order are Finder's (its `SlicesStrings.strings`): the attribute pop-up holds Kind, Last opened
/// date, Last modified date, Created date, Name and Contents, then the attributes the user has taken from
/// "Other…", then "Other…" itself. "Other…" lists every attribute the system has a name for
/// (`SearchAttributeCatalog`) and the rows that are no attribute (File extension, Raw Query, System files,
/// Spotlight items); the one chosen stays in the pop-up, as with Finder's "In Menu".
final class SearchCriteriaEditor: NSObject, NSRuleEditorDelegate, NSTextFieldDelegate {
    let ruleEditor = NSRuleEditor()
    /// The rows as they now are; nil when there are none.
    private(set) var criterion: SearchCriterion?
    /// Called when the rows change (a row added, removed or changed, text typed in a row).
    var onChange: ((SearchCriterion?) -> Void)?
    /// Called when the number of rows changes, with the height they need.
    var onHeightChange: ((CGFloat) -> Void)?
    /// "Other…" was chosen in the row with this index: the owner shows the attributes to choose from and
    /// answers with `useAttribute(_:forRow:)` or `cancelOther(row:)`.
    var onOther: ((Int) -> Void)?
    /// The attributes kept in the pop-up changed (one was taken from "Other…", or a row needed one).
    var onMenuChange: (([SearchAttribute]) -> Void)?

    /// The attributes in the pop-up besides Finder's six, in the order they were added.
    var menuAttributes: [SearchAttribute] = [] {
        didSet {
            guard oldValue != menuAttributes else { return }
            ruleEditor.reloadCriteria()
        }
    }

    private let builtIn: [Choice]
    /// The choices made for attributes so far, by attribute name: one object each, for as long as the
    /// editor lives, so a row keeps its choices when the pop-up's list changes.
    private var attributeChoices: [String: Choice] = [:]
    /// The last choice of the attribute pop-up.
    let other = Choice(Choice.otherID, .menuItem("Other…"))
    private let compoundRoot: [Choice]
    /// True while rows are being put back from a place: that is no change by the user.
    private var isShowing = false
    /// The row whose "Other…" is being answered.
    private var rowWaitingForOther: Int?

    override init() {
        builtIn = Choice.builtIns()
        compoundRoot = Choice.groups()
        super.init()
        ruleEditor.nestingMode = .compound
        ruleEditor.canRemoveAllRows = true
        ruleEditor.delegate = self
        ruleEditor.setAccessibilityLabel("Search criteria")
        NotificationCenter.default.addObserver(self, selector: #selector(rowsChanged(_:)),
                                               name: NSRuleEditor.rowsDidChangeNotification, object: ruleEditor)
    }

    /// The first pop-up of a simple row: Finder's six, the attributes taken from "Other…", and "Other…".
    private var simpleRoot: [Choice] {
        builtIn + menuAttributes.map { choice(for: $0) } + [other]
    }

    /// The choice (and everything after it) for an attribute, made once.
    private func choice(for attribute: SearchAttribute) -> Choice {
        if let made = attributeChoices[attribute.name] { return made }
        let made = Choice.attributeChoice(attribute)
        attributeChoices[attribute.name] = made
        return made
    }

    /// The height the rows need.
    var height: CGFloat { CGFloat(ruleEditor.numberOfRows) * ruleEditor.rowHeight }

    var hasRows: Bool { ruleEditor.numberOfRows > 0 }

    /// Adds a row at the end: a simple one ("Kind is Any"), or a group with one simple row in it.
    func addRow(group: Bool = false) {
        let row = ruleEditor.numberOfRows
        if group {
            ruleEditor.insertRow(at: row, with: .compound, asSubrowOfRow: -1, animate: false)
            ruleEditor.insertRow(at: row + 1, with: .simple, asSubrowOfRow: row, animate: false)
        } else {
            ruleEditor.insertRow(at: row, with: .simple, asSubrowOfRow: -1, animate: false)
        }
        changed()
    }

    /// Edit > Search by Name: a row "Name matches" with nothing typed in it yet, after the others, its text
    /// field taking the keyboard.
    func addNameRow() {
        let row = ruleEditor.numberOfRows
        ruleEditor.insertRow(at: row, with: .simple, asSubrowOfRow: -1, animate: false)
        set(row, path: Choice.path(in: simpleRoot, ids: ["name", "matches"]), values: [:])
        changed()
        if let field = ruleEditor.displayValues(forRow: row).compactMap({ $0 as? NSTextField }).first(where: \.isEditable) {
            ruleEditor.window?.makeFirstResponder(field)
        }
    }

    /// Takes every row away.
    func removeAllRows() {
        guard ruleEditor.numberOfRows > 0 else { return }
        ruleEditor.removeRows(at: IndexSet(integersIn: 0..<ruleEditor.numberOfRows), includeSubrows: true)
        changed()
    }

    /// Shows the rows a place carries (going back to a search, a window restored). Rows that cannot be
    /// shown as rows are shown as one Raw Query row.
    func show(_ shown: SearchCriterion?) {
        isShowing = true
        defer { isShowing = false }
        rowWaitingForOther = nil
        if ruleEditor.numberOfRows > 0 {
            ruleEditor.removeRows(at: IndexSet(integersIn: 0..<ruleEditor.numberOfRows), includeSubrows: true)
        }
        if let shown {
            let top: [SearchCriterion]
            if case .all(let parts) = shown { top = parts } else { top = [shown] }
            for part in top { insert(part, under: -1) }
        }
        criterion = read()
        onHeightChange?(height)
    }

    // MARK: "Other…"

    /// The row takes an attribute chosen from "Other…": it joins the pop-up and the row is about it.
    func useAttribute(_ attribute: SearchAttribute, forRow row: Int) {
        // (Quiet while the row is being set: the pop-up's list changes first, and the row still says
        // "Other…" then; reported as it stood, it was asked about a second time.)
        isShowing = true
        keepInMenu(attribute)
        if row < ruleEditor.numberOfRows {
            set(row, path: Choice.defaultPath(from: choice(for: attribute)), values: [:])
        }
        isShowing = false
        rowWaitingForOther = nil
        changed()
    }

    /// Nothing was chosen from "Other…": the row is about the first attribute again.
    func cancelOther(row: Int) {
        isShowing = true
        if row < ruleEditor.numberOfRows, let first = builtIn.first {
            set(row, path: Choice.defaultPath(from: first), values: [:])
        }
        isShowing = false
        rowWaitingForOther = nil
        changed()
    }

    /// True while a row is about the attribute with this name.
    func usesAttribute(named name: String) -> Bool {
        (0..<ruleEditor.numberOfRows).contains { (ruleEditor.criteria(forRow: $0).first as? Choice)?.attribute?.name == name }
    }

    /// The pop-up holds the attributes ticked "In Menu" (from `all`, in the order they were added before,
    /// then in the list's order), and always those a row here is about.
    func adoptMenu(ticked: Set<String>, from all: [SearchAttribute]) {
        var menu = menuAttributes.filter { ticked.contains($0.name) || usesAttribute(named: $0.name) }
        for attribute in all where ticked.contains(attribute.name) && !menu.contains(where: { $0.name == attribute.name }) {
            menu.append(attribute)
        }
        guard menu != menuAttributes else { return }
        menuAttributes = menu
        onMenuChange?(menu)
    }

    /// The pop-up follows the saved list (another window changed it), keeping what the rows here use.
    func followMenu(_ saved: [SearchAttribute]) {
        let needed = menuAttributes.filter { attribute in
            usesAttribute(named: attribute.name) && !saved.contains { $0.name == attribute.name }
        }
        menuAttributes = saved + needed
    }

    private func keepInMenu(_ attribute: SearchAttribute) {
        guard !menuAttributes.contains(where: { $0.name == attribute.name }) else { return }
        menuAttributes.append(attribute)
        onMenuChange?(menuAttributes)
    }

    // MARK: Reading the rows

    @objc private func rowsChanged(_ notification: Notification) {
        changed()
    }

    private func changed() {
        guard !isShowing else { return }
        criterion = read()
        onHeightChange?(height)
        onChange?(criterion)
        // A row set to "Other…": its attribute is asked for, once.
        if rowWaitingForOther == nil,
           let row = (0..<ruleEditor.numberOfRows).first(where: { (ruleEditor.criteria(forRow: $0).first as? Choice) === other }) {
            rowWaitingForOther = row
            onOther?(row)
        }
    }

    /// The rows as a criterion: the top rows all together.
    private func read() -> SearchCriterion? {
        let top = ruleEditor.subrowIndexes(forRow: -1).compactMap { criterion(ofRow: $0) }
        return top.isEmpty ? nil : SearchCriterion.all(top)
    }

    private func criterion(ofRow row: Int) -> SearchCriterion? {
        let choices = ruleEditor.criteria(forRow: row).compactMap { $0 as? Choice }
        let values = ruleEditor.displayValues(forRow: row)
        if ruleEditor.rowType(forRow: row) == .compound {
            let parts = ruleEditor.subrowIndexes(forRow: row).compactMap { criterion(ofRow: $0) }
            // (Spelled out: `.none` alone would be read as no criterion at all.)
            switch choices.first?.id {
            case "any": return SearchCriterion.any(parts)
            case "none": return SearchCriterion.none(parts)
            default: return SearchCriterion.all(parts)
            }
        }
        return Choice.criterion(choices: choices, values: values)
    }

    // MARK: Showing rows

    private func insert(_ part: SearchCriterion, under parent: Int) {
        let row = ruleEditor.numberOfRows
        switch part {
        case .all(let parts), .any(let parts), .none(let parts):
            ruleEditor.insertRow(at: row, with: .compound, asSubrowOfRow: parent, animate: false)
            let id: String
            switch part {
            case .any: id = "any"
            case .none: id = "none"
            default: id = "all"
            }
            set(row, path: Choice.path(in: compoundRoot, ids: [id, "following"]), values: [:])
            for child in parts { insert(child, under: row) }
        default:
            // A row about an attribute from "Other…" needs that attribute in the pop-up first.
            var shown = part
            if let attribute = Choice.attribute(of: part, known: menuAttributes) {
                keepInMenu(attribute)
            } else if Choice.ids(for: part) == nil {
                // Nothing here can show it: a Raw Query row with its query.
                keepInMenu(SearchAttributeList.rawQuery)
                shown = .rawQuery(part.query() ?? "")
            }
            ruleEditor.insertRow(at: row, with: .simple, asSubrowOfRow: parent, animate: false)
            guard let (ids, values) = Choice.ids(for: shown) else { return }
            set(row, path: Choice.path(in: simpleRoot, ids: ids), values: values)
        }
    }

    /// Sets a row to a path of choices, filling its fields with `values` (by the choice's id).
    private func set(_ row: Int, path: [Choice], values: [String: FieldValue]) {
        guard !path.isEmpty else { return }
        let shown = path.map { choice -> Any in
            let value = displayValue(for: choice)
            if let filled = values[choice.id] { filled.fill(value) }
            return value
        }
        ruleEditor.setCriteria(path, andDisplayValues: shown, forRowAt: row)
    }

    // MARK: NSRuleEditorDelegate

    func ruleEditor(_ editor: NSRuleEditor, numberOfChildrenForCriterion criterion: Any?,
                    with rowType: NSRuleEditor.RowType) -> Int {
        children(of: criterion, rowType).count
    }

    func ruleEditor(_ editor: NSRuleEditor, child index: Int, forCriterion criterion: Any?,
                    with rowType: NSRuleEditor.RowType) -> Any {
        children(of: criterion, rowType)[index]
    }

    func ruleEditor(_ editor: NSRuleEditor, displayValueForCriterion criterion: Any, inRow row: Int) -> Any {
        guard let choice = criterion as? Choice else { return "" }
        return displayValue(for: choice)
    }

    private func children(of criterion: Any?, _ rowType: NSRuleEditor.RowType) -> [Choice] {
        if let choice = criterion as? Choice { return choice.children }
        return rowType == .compound ? compoundRoot : simpleRoot
    }

    /// What a choice looks like in its row: a word, an item of a pop-up (with its siblings), or a field.
    /// Fields are made anew for each row, since a view can be in one row only.
    private func displayValue(for choice: Choice) -> Any {
        switch choice.shown {
        case .word(let text):
            return text
        case .menuItem(let title):
            return NSMenuItem(title: title, action: nil, keyEquivalent: "")
        case .textField(let width):
            let field = NSTextField(string: "")
            field.frame = NSRect(x: 0, y: 0, width: width, height: 22)
            field.delegate = self
            field.setAccessibilityLabel(choice.accessibilityLabel)
            return field
        case .numberField, .decimalField:
            let whole = choice.shown == .numberField
            let field = NSTextField(string: whole ? "1" : "")
            let formatter = NumberFormatter()
            formatter.allowsFloats = !whole
            formatter.maximumFractionDigits = whole ? 0 : 3
            formatter.usesGroupingSeparator = false
            formatter.minimum = 0
            field.formatter = formatter
            field.frame = NSRect(x: 0, y: 0, width: whole ? 44 : 72, height: 22)
            field.alignment = .right
            field.delegate = self
            field.setAccessibilityLabel(choice.accessibilityLabel)
            return field
        case .dateField:
            let picker = NSDatePicker()
            picker.datePickerStyle = .textFieldAndStepper
            picker.datePickerElements = .yearMonthDay
            picker.dateValue = Date()
            picker.sizeToFit()
            picker.target = self
            picker.action = #selector(fieldChanged(_:))
            picker.setAccessibilityLabel(choice.accessibilityLabel)
            return picker
        }
    }

    // Typing in a row's field changes the rows.
    func controlTextDidChange(_ obj: Notification) {
        changed()
    }

    @objc private func fieldChanged(_ sender: Any?) {
        changed()
    }
}

/// A value to put in a row's field when a row is shown again.
enum FieldValue: Equatable {
    case text(String)
    case number(Int)
    case decimal(Double)
    case date(Date)

    func fill(_ view: Any) {
        switch (self, view) {
        case (.text(let text), let field as NSTextField): field.stringValue = text
        case (.number(let number), let field as NSTextField): field.integerValue = number
        case (.decimal(let number), let field as NSTextField): field.doubleValue = number
        case (.date(let date), let picker as NSDatePicker): picker.dateValue = date
        default: break
        }
    }
}

/// The rows "Other…" offers that are no attribute of the system's list, named as Finder names them.
enum SearchAttributeList {
    static let fileExtension = SearchAttribute(name: "explorer.fileExtension", title: "File extension",
                                               summary: "The letters after the last dot of the file’s name", value: .text)
    static let rawQuery = SearchAttribute(name: "explorer.rawQuery", title: "Raw Query",
                                          summary: "A query in Spotlight’s own query language", value: .text)
    static let spotlightItems = SearchAttribute(name: "explorer.spotlightItems", title: "Spotlight items",
                                                summary: "Whether mail messages, contacts and chats are among the results", value: .flag)
    static let systemFiles = SearchAttribute(name: "explorer.systemFiles", title: "System files",
                                             summary: "Whether files of the system are among the results", value: .flag)
    static let specials = [fileExtension, rawQuery, spotlightItems, systemFiles]

    /// The system's attributes two of the rows are about under other names.
    static let visibility = "kMDItemFSInvisible"
    static let label = "kMDItemFSLabel"
    static let tags = "kMDItemUserTags"

    /// Everything "Other…" lists: the system's attributes and the special rows, by title.
    static func everything(schema: [SearchAttribute]) -> [SearchAttribute] {
        (schema + specials).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// A name to show for an attribute nothing is known about but its name in queries: "kMDItemAuthors"
    /// as "Authors".
    static func fallbackTitle(_ name: String) -> String {
        let bare = name.hasPrefix("kMDItem") ? String(name.dropFirst(7)) : name
        var words = ""
        for character in bare {
            if character.isUppercase, let last = words.last, last.isLowercase { words.append(" ") }
            words.append(character)
        }
        return words.isEmpty ? name : words
    }
}

/// One choice in a row, and what may follow it. Each parent has its own children (no choice is shared
/// between two places in the tree), so the rule editor can tell every row's choices apart.
final class Choice: NSObject {
    enum Shown: Equatable {
        /// A word shown as it is ("is", "of the following are true").
        case word(String)
        /// One item of a pop-up, among its siblings.
        case menuItem(String)
        /// A text field this wide.
        case textField(CGFloat)
        /// A field for a whole number ("within last [7] days").
        case numberField
        /// A field for a number with a fraction ("File size is greater than [1.5] MB").
        case decimalField
        /// A date.
        case dateField
    }

    static let otherID = "other…"

    let id: String
    let shown: Shown
    let children: [Choice]
    var accessibilityLabel: String = ""
    /// For the first choice of a row about an attribute taken from "Other…": which attribute.
    var attribute: SearchAttribute?

    init(_ id: String, _ shown: Shown, _ children: [Choice] = []) {
        self.id = id
        self.shown = shown
        self.children = children
    }

    // MARK: Finder's lists

    /// The kinds in Finder's "Kind is" pop-up, in its order, with the criterion each stands for (nil: Any).
    /// Image, Music and Text have a second pop-up (`subKinds`); what stands here for them is their "All".
    static let kinds: [(id: String, title: String, criterion: SearchCriterion?)] = [
        ("any", "Any", nil),
        ("application", "Application", .contentType("com.apple.application")),
        ("archive", "Archive", .contentType("public.archive")),
        ("document", "Document", .contentType("public.content")),
        ("executable", "Executable", .contentType("public.executable")),
        ("folder", "Folder", .kind(.folders)),
        ("image", "Image", .kind(.images)),
        ("movie", "Movie", .kind(.movies)),
        ("music", "Music", .kind(.music)),
        ("pdf", "PDF", .kind(.pdf)),
        ("presentation", "Presentation", .kind(.presentations)),
        ("text", "Text", .contentType("public.text")),
    ]

    /// The second pop-up of Image, Music and Text (Finder's `SlicesStrings.strings` names them). The types
    /// of the five kinds of text are in Finder's binary, as is HEIC's; the others are **our reading**.
    static let subKinds: [String: [(id: String, title: String, criterion: SearchCriterion)]] = [
        "image": [
            ("all", "All", .kind(.images)), ("jpeg", "JPEG", .contentType("public.jpeg")), ("tiff", "TIFF", .contentType("public.tiff")),
            ("gif", "GIF", .contentType("com.compuserve.gif")), ("png", "PNG", .contentType("public.png")),
            ("bmp", "BMP", .contentType("com.microsoft.bmp")), ("heic", "HEIC", .contentType("public.heic")),
        ],
        "music": [
            ("all", "All", .kind(.music)), ("mp3", "MP3", .contentType("public.mp3")),
            ("aac", "AAC", .contentType("public.mpeg-4-audio")), ("purchased", "Purchased", .contentType("com.apple.protected-mpeg-4-audio")),
        ],
        "text": [
            ("all", "All", .contentType("public.text")), ("plain", "Plain Text", .contentType("public.plain-text")),
            ("rich", "Rich Text", .contentType("public.rtf")), ("html", "HTML", .contentType("public.html")),
            ("xml", "XML", .contentType("public.xml")), ("source", "Source Code", .contentType("public.source-code")),
        ],
    ]

    /// Finder's date operators, in its order. The row reads "<date> is [within last] 7 [days]": "is" is a
    /// word of the row, and the pop-up holds what follows it (Finder's `SlicesStrings.strings`).
    static let dateOperators: [(id: String, title: String)] = [
        ("within", "within last"), ("exactly", "exactly"), ("before", "before"), ("after", "after"),
        ("today", "today"), ("yesterday", "yesterday"), ("thisWeek", "this week"),
        ("thisMonth", "this month"), ("thisYear", "this year"),
    ]

    static let units: [(id: String, title: String, unit: SpotlightQueries.DateUnit)] = [
        ("days", "days", .days), ("weeks", "weeks", .weeks), ("months", "months", .months), ("years", "years", .years),
    ]

    static let nameOperators: [(id: String, title: String, comparison: SearchCriterion.TextComparison)] = [
        ("matches", "matches", .matches), ("contains", "contains", .contains), ("beginsWith", "begins with", .beginsWith),
        ("endsWith", "ends with", .endsWith), ("is", "is", .isExactly), ("isNot", "is not", .isNot),
    ]

    static let numberOperators: [(id: String, title: String, comparison: SearchCriterion.NumberComparison)] = [
        ("equals", "equals", .equals), ("greater", "is greater than", .isGreaterThan), ("less", "is less than", .isLessThan),
        ("isNot", "is not", .isNot),
    ]

    /// The units of a size row, as Finder's (a thousand bytes to the KB, as Finder counts sizes).
    static let sizeUnits: [(id: String, title: String, bytes: Double)] = [
        ("kb", "KB", 1_000), ("mb", "MB", 1_000_000), ("gb", "GB", 1_000_000_000),
    ]

    static let dates: [(id: String, title: String, attribute: SpotlightQueries.DateAttribute)] = [
        ("lastOpened", "Last opened date", .lastOpened), ("modified", "Last modified date", .modified),
        ("created", "Created date", .created),
    ]

    /// The colour labels of the "File label" row, by Finder's number for each.
    static let labels: [(number: Int, title: String)] = [
        (0, "None"), (6, "Red"), (7, "Orange"), (5, "Yellow"), (2, "Green"), (4, "Blue"), (3, "Purple"), (1, "Gray"),
    ]

    // MARK: The tree

    /// Finder's six: the first choices of a simple row, and everything after each.
    static func builtIns() -> [Choice] {
        var result: [Choice] = []
        // The kinds of Finder's pop-up (three of them with a second pop-up), then Other with a field for a
        // word of the kind's name.
        result.append(Choice("kind", .menuItem("Kind"), [
            Choice("is", .word("is"), kinds.map { kind in
                Choice(kind.id, .menuItem(kind.title), (subKinds[kind.id] ?? []).map { Choice($0.id, .menuItem($0.title)) })
            } + [Choice("other", .menuItem("Other"), [textField("text", label: "Kind", width: 120)])]),
        ]))
        for date in dates {
            result.append(Choice(date.id, .menuItem(date.title), [Choice("is", .word("is"), dateOperatorChoices())]))
        }
        result.append(Choice("name", .menuItem("Name"), nameOperators.map { op in
            Choice(op.id, .menuItem(op.title), [textField("text", label: "Name")])
        }))
        result.append(Choice("contents", .menuItem("Contents"), [
            Choice("contains", .word("contains"), [textField("text", label: "Contents")]),
        ]))
        return result
    }

    /// What follows "is" in a date row.
    private static func dateOperatorChoices() -> [Choice] {
        dateOperators.map { op in
            switch op.id {
            case "within":
                // The number, then the units' pop-up (whose items are the number's children).
                let number = Choice("count", .numberField, units.map { Choice($0.id, .menuItem($0.title)) })
                number.accessibilityLabel = "Number"
                return Choice(op.id, .menuItem(op.title), [number])
            case "exactly", "before", "after":
                let day = Choice("day", .dateField)
                day.accessibilityLabel = "Date"
                return Choice(op.id, .menuItem(op.title), [day])
            default:
                return Choice(op.id, .menuItem(op.title))
            }
        }
    }

    /// The first choice of a row about an attribute taken from "Other…", and everything after it: by the
    /// kind of value the attribute holds, or the row's own shape for the few that have one.
    static func attributeChoice(_ attribute: SearchAttribute) -> Choice {
        var title = attribute.title
        let children: [Choice]
        switch attribute.name {
        case SearchAttributeList.fileExtension.name:
            children = [Choice("is", .word("is"), [textField("text", label: "File extension", width: 80)])]
        case SearchAttributeList.rawQuery.name:
            children = [textField("text", label: "Raw query", width: 320)]
        case SearchAttributeList.systemFiles.name, SearchAttributeList.spotlightItems.name:
            children = [Choice("no", .menuItem("aren’t included")), Choice("yes", .menuItem("are included"))]
        case SearchAttributeList.visibility:
            title = "File visibility"
            children = [Choice("visible", .menuItem("Visible Items")), Choice("invisible", .menuItem("Invisible Items")),
                        Choice("either", .menuItem("Visible or Invisible"))]
        case SearchAttributeList.label:
            children = labels.map { Choice("label\($0.number)", .menuItem($0.title)) }
        default:
            switch attribute.value {
            case .text:
                children = nameOperators.map { Choice($0.id, .menuItem($0.title), [textField("text", label: attribute.title)]) }
            case .number:
                children = numberOperators.map { op in
                    let number = Choice("number", .decimalField, attribute.isSize ? sizeUnits.map { Choice($0.id, .menuItem($0.title)) } : [])
                    number.accessibilityLabel = attribute.title
                    return Choice(op.id, .menuItem(op.title), [number])
                }
            case .date:
                children = [Choice("is", .word("is"), dateOperatorChoices())]
            case .flag:
                children = [Choice("yes", .menuItem("Yes")), Choice("no", .menuItem("No"))]
            }
        }
        let choice = Choice("attr:" + attribute.name, .menuItem(title), children)
        choice.attribute = attribute
        return choice
    }

    /// The first pop-up of a group row.
    static func groups() -> [Choice] {
        [("any", "Any"), ("all", "All"), ("none", "None")].map {
            Choice($0.0, .menuItem($0.1), [Choice("following", .word("of the following are true"))])
        }
    }

    private static func textField(_ id: String, label: String, width: CGFloat = 160) -> Choice {
        let choice = Choice(id, .textField(width))
        choice.accessibilityLabel = label
        return choice
    }

    /// The choices along `ids` from the top of a tree; empty when a step is missing.
    static func path(in root: [Choice], ids: [String]) -> [Choice] {
        var result: [Choice] = []
        var level = root
        for id in ids {
            guard let next = level.first(where: { $0.id == id }) else { return [] }
            result.append(next)
            level = next.children
        }
        return result
    }

    /// A choice and the first of everything after it: what a row shows when it is first set to the choice.
    static func defaultPath(from choice: Choice) -> [Choice] {
        var path = [choice]
        while let next = path[path.count - 1].children.first { path.append(next) }
        return path
    }

    // MARK: Rows to criteria

    /// What a simple row says, from its choices and what is in its fields.
    static func criterion(choices: [Choice], values: [Any]) -> SearchCriterion? {
        let ids = choices.map(\.id)
        func text(_ index: Int) -> String {
            guard index < values.count else { return "" }
            return (values[index] as? NSTextField)?.stringValue ?? ""
        }
        guard let first = choices.first else { return nil }
        if let attribute = first.attribute { return criterion(about: attribute, ids: ids, values: values) }
        switch first.id {
        case otherID:
            return nil
        case "kind":
            guard ids.count >= 3 else { return nil }
            if ids[2] == "other" { return .kindNamed(text(3)) }
            if let sub = subKinds[ids[2]] {
                return ids.count > 3 ? sub.first { $0.id == ids[3] }?.criterion : sub.first?.criterion
            }
            return kinds.first { $0.id == ids[2] }?.criterion
        case "name":
            guard ids.count >= 2, let op = nameOperators.first(where: { $0.id == ids[1] }) else { return nil }
            return .name(op.comparison, text(2))
        case "contents":
            return .contents(text(2))
        default:
            guard let date = dates.first(where: { $0.id == first.id }), let condition = dateCondition(ids: ids, values: values) else { return nil }
            return .date(date.attribute, condition)
        }
    }

    /// The date a row asks for: after the attribute and "is" come the operator, then its number and unit or
    /// its day.
    private static func dateCondition(ids: [String], values: [Any]) -> SearchCriterion.DateCondition? {
        guard ids.count >= 3 else { return nil }
        switch ids[2] {
        case "within":
            let count = values.count > 3 ? ((values[3] as? NSTextField)?.integerValue ?? 1) : 1
            let unit = ids.count > 4 ? (units.first { $0.id == ids[4] }?.unit ?? .days) : .days
            return .withinLast(count, unit)
        case "exactly", "before", "after":
            let day = values.count > 3 ? ((values[3] as? NSDatePicker)?.dateValue ?? Date()) : Date()
            return ids[2] == "exactly" ? .exactly(day) : ids[2] == "before" ? .before(day) : .after(day)
        case "today": return .today
        case "yesterday": return .yesterday
        case "thisWeek": return .thisWeek
        case "thisMonth": return .thisMonth
        default: return .thisYear
        }
    }

    /// What a row about an attribute from "Other…" says.
    private static func criterion(about attribute: SearchAttribute, ids: [String], values: [Any]) -> SearchCriterion? {
        func text(_ index: Int) -> String {
            guard index < values.count else { return "" }
            return (values[index] as? NSTextField)?.stringValue ?? ""
        }
        let second = ids.count > 1 ? ids[1] : ""
        switch attribute.name {
        case SearchAttributeList.fileExtension.name: return .fileExtension(text(2))
        case SearchAttributeList.rawQuery.name: return .rawQuery(text(1))
        case SearchAttributeList.systemFiles.name: return .systemFiles(second == "yes")
        case SearchAttributeList.spotlightItems.name: return .spotlightItems(second == "yes")
        case SearchAttributeList.visibility:
            return .visibility(SearchCriterion.Visibility(rawValue: second) ?? .visible)
        case SearchAttributeList.label:
            return .label(Int(second.dropFirst("label".count)) ?? 0)
        default:
            break
        }
        switch attribute.value {
        case .text:
            guard let op = nameOperators.first(where: { $0.id == second }) else { return nil }
            return .attribute(attribute.name, .text(op.comparison, text(2)))
        case .number:
            guard let op = numberOperators.first(where: { $0.id == second }), values.count > 2, let field = values[2] as? NSTextField,
                  !field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            let unit = ids.count > 3 ? (sizeUnits.first { $0.id == ids[3] }?.bytes ?? 1) : 1
            return .attribute(attribute.name, .number(op.comparison, field.doubleValue * unit))
        case .date:
            guard let condition = dateCondition(ids: ids, values: values) else { return nil }
            return .attribute(attribute.name, .date(condition))
        case .flag:
            return .attribute(attribute.name, .flag(second == "yes"))
        }
    }

    // MARK: Criteria to rows

    /// The attribute from "Other…" a criterion's row is about; nil for the rows of Finder's six and for
    /// groups. `known` are the attributes whose names and kinds are known already.
    static func attribute(of part: SearchCriterion, known: [SearchAttribute]) -> SearchAttribute? {
        func named(_ name: String, _ title: String, _ value: SearchAttribute.Value) -> SearchAttribute {
            known.first { $0.name == name } ?? SearchAttribute(name: name, title: title, summary: "", value: value)
        }
        switch part {
        case .fileExtension: return SearchAttributeList.fileExtension
        case .rawQuery: return SearchAttributeList.rawQuery
        case .systemFiles: return SearchAttributeList.systemFiles
        case .spotlightItems: return SearchAttributeList.spotlightItems
        case .visibility: return named(SearchAttributeList.visibility, "File invisible", .flag)
        case .label: return named(SearchAttributeList.label, "File label", .number)
        case .tag: return named(SearchAttributeList.tags, "Tags", .text)
        case .attribute(let name, let condition):
            let value: SearchAttribute.Value
            switch condition {
            case .text: value = .text
            case .number: value = .number
            case .date: value = .date
            case .flag: value = .flag
            }
            return named(name, SearchAttributeList.fallbackTitle(name), value)
        default:
            return nil
        }
    }

    /// The choices and field values that show a criterion as one row; nil when no row can show it.
    static func ids(for part: SearchCriterion) -> (ids: [String], values: [String: FieldValue])? {
        func attributeRow(_ name: String, _ rest: [String], _ values: [String: FieldValue] = [:]) -> ([String], [String: FieldValue]) {
            (["attr:" + name] + rest, values)
        }
        switch part {
        case .kind, .contentType:
            for (kind, list) in subKinds {
                if let sub = list.first(where: { $0.criterion == part }) { return (["kind", "is", kind, sub.id], [:]) }
            }
            if let kind = kinds.first(where: { $0.criterion == part }) { return (["kind", "is", kind.id], [:]) }
            return nil
        case .kindNamed(let text):
            return (["kind", "is", "other", "text"], ["text": .text(text)])
        case .name(let comparison, let text):
            guard let op = nameOperators.first(where: { $0.comparison == comparison }) else { return nil }
            return (["name", op.id, "text"], ["text": .text(text)])
        case .contents(let text):
            return (["contents", "contains", "text"], ["text": .text(text)])
        case .date(let attribute, let condition):
            guard let date = dates.first(where: { $0.attribute == attribute }) else { return nil }
            let (rest, values) = dateIDs(condition)
            return ([date.id] + rest, values)
        case .fileExtension(let text):
            return attributeRow(SearchAttributeList.fileExtension.name, ["is", "text"], ["text": .text(text)])
        case .rawQuery(let text):
            return attributeRow(SearchAttributeList.rawQuery.name, ["text"], ["text": .text(text)])
        case .systemFiles(let included):
            return attributeRow(SearchAttributeList.systemFiles.name, [included ? "yes" : "no"])
        case .spotlightItems(let included):
            return attributeRow(SearchAttributeList.spotlightItems.name, [included ? "yes" : "no"])
        case .visibility(let which):
            return attributeRow(SearchAttributeList.visibility, [which.rawValue])
        case .label(let number):
            return attributeRow(SearchAttributeList.label, ["label\(number)"])
        case .tag(let name):
            return attributeRow(SearchAttributeList.tags, ["is", "text"], ["text": .text(name)])
        case .attribute(let name, let condition):
            switch condition {
            case .text(let comparison, let text):
                guard let op = nameOperators.first(where: { $0.comparison == comparison }) else { return nil }
                return attributeRow(name, [op.id, "text"], ["text": .text(text)])
            case .number(let comparison, let number):
                guard let op = numberOperators.first(where: { $0.comparison == comparison }) else { return nil }
                if SearchAttribute(name: name, title: "", summary: "", value: .number).isSize {
                    // The largest unit the number is at least one of.
                    let unit = sizeUnits.last { number >= $0.bytes } ?? sizeUnits[0]
                    return attributeRow(name, [op.id, "number", unit.id], ["number": .decimal(number / unit.bytes)])
                }
                return attributeRow(name, [op.id, "number"], ["number": .decimal(number)])
            case .date(let when):
                let (rest, values) = dateIDs(when)
                return attributeRow(name, rest, values)
            case .flag(let isSet):
                return attributeRow(name, [isSet ? "yes" : "no"])
            }
        case .all, .any, .none:
            return nil
        }
    }

    /// "is", the operator and what follows it, for a date condition.
    private static func dateIDs(_ condition: SearchCriterion.DateCondition) -> ([String], [String: FieldValue]) {
        switch condition {
        case .withinLast(let count, let unit):
            let unitID = units.first { $0.unit == unit }?.id ?? "days"
            return (["is", "within", "count", unitID], ["count": .number(count)])
        case .exactly(let day): return (["is", "exactly", "day"], ["day": .date(day)])
        case .before(let day): return (["is", "before", "day"], ["day": .date(day)])
        case .after(let day): return (["is", "after", "day"], ["day": .date(day)])
        case .today: return (["is", "today"], [:])
        case .yesterday: return (["is", "yesterday"], [:])
        case .thisWeek: return (["is", "thisWeek"], [:])
        case .thisMonth: return (["is", "thisMonth"], [:])
        case .thisYear: return (["is", "thisYear"], [:])
        }
    }
}
