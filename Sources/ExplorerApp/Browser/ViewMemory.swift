import ExplorerCore
import Foundation

/// The order and the grouping of each place, remembered the way Finder remembers them. A folder has its
/// own, which come back whenever the folder is shown, in any window and after a restart: an order for its
/// list, one for its icons and one for its gallery, and one grouping for the three. Column view shows many
/// folders at once: it has one order for every place and one grouping for every folder. Recents and the
/// other places that are searches have their own order and their own grouping, the grouping in column
/// view too. Searches by meaning have theirs apart from Spotlight's, and an order of their own in column
/// view as well: until another is chosen they list the best match first, in every view. A place nothing
/// was chosen for is shown in the defaults (View Options: "Use as Defaults").
/// Recents also has a view of its own (icons, list, columns or gallery), whatever view the window had.
///
/// A place also has the options of its list, of its icons and of its gallery for itself once one of them
/// is changed there (text size, icon size, the background and the rest of View Options), and its list's
/// columns once they are changed there: Finder keeps the same with each folder. Until then the general
/// ones apply, which "Use as Defaults" sets. Column view's options are every place's.
///
/// Explorer's own record, kept in its settings store. (Finder keeps a folder's in a hidden settings file
/// beside the folder, which Explorer never writes.)
struct ViewMemory {
    /// An order and a grouping.
    struct Entry: Equatable {
        var sortKey: SortKey
        var ascending: Bool
        var group: GroupKey = .none

        init(sortKey: SortKey, ascending: Bool? = nil, group: GroupKey = .none) {
            self.sortKey = sortKey
            self.ascending = ascending ?? sortKey.startsAscending
            self.group = group
        }

        /// The entry a stored record holds; nil when the record is not one.
        fileprivate init?(_ kept: Any?) {
            guard let kept = kept as? [String: Any], let key = (kept["sort"] as? String).flatMap(SortKey.init(rawValue:)) else { return nil }
            sortKey = key
            ascending = kept["ascending"] as? Bool ?? key.startsAscending
            group = (kept[ViewMemory.groupField] as? String).flatMap(GroupKey.init(rawValue:)) ?? .none
        }

        fileprivate var order: [String: Any] { ["sort": sortKey.rawValue, "ascending": ascending] }
    }

    /// Which order a view reads. List, icon and gallery view each have their own for a place, as Finder's
    /// do (a folder sorted by date as a list is not thereby sorted by date as icons).
    enum Kind: String {
        case list, icons, gallery, columns

        init(_ style: ViewStyle) {
            switch style {
            case .list: self = .list
            case .icon: self = .icons
            case .gallery: self = .gallery
            case .column: self = .columns
            }
        }
    }

    /// The places' own records, by place: an order by kind of view, and a grouping.
    static let key = "ViewMemory"
    /// The places with a record, the one changed longest ago first.
    static let orderKey = "ViewMemoryOrder"
    /// Column view's record: its order, and the grouping of folders in it.
    static let columnsKey = "ViewMemoryColumns"
    /// What folders without a record of their own are shown in, by kind of view.
    static let defaultsKey = "ViewMemoryDefaults"
    /// At most this many places are remembered; the ones changed longest ago go first.
    static let limit = 2000
    /// Where a record holds a grouping (beside the order).
    fileprivate static let groupField = "group"
    /// Where a record holds the view of a place that has one of its own.
    fileprivate static let viewField = "view"
    /// Where a record holds the options the place has of its own, by kind of view.
    fileprivate static let optionsField = "options"
    /// Where a record holds the columns of the place's list: their order, widths and which are hidden.
    fileprivate static let columnsField = "columns"
    let store: any KeyValueStoring

    /// True for a place that is shown in a view of its own, whatever view the window had: Recents, for
    /// which Finder too keeps one view apart from the folders'.
    static func hasViewOfItsOwn(_ location: Location) -> Bool {
        location == .recents
    }

    /// The view such a place is shown in, in every window; nil until one is recorded.
    func viewStyle(of location: Location) -> ViewStyle? {
        guard Self.hasViewOfItsOwn(location) else { return nil }
        return (record(of: location)?[Self.viewField] as? String).flatMap(ViewStyle.init(rawValue:))
    }

    /// Records the view such a place is shown in from now on.
    func rememberViewStyle(_ style: ViewStyle, of location: Location) {
        guard Self.hasViewOfItsOwn(location), viewStyle(of: location) != style else { return }
        change(location) { $0[Self.viewField] = style.rawValue }
    }

    /// The name a place's record is kept under; nil for the places that list no files. A folder's is its
    /// path (which begins with a slash, so no other name can be one).
    static func name(of location: Location) -> String? {
        switch location {
        case .folder(let url): return url.standardizedFileURL.path
        case .savedSearch(let url): return "saved:" + url.standardizedFileURL.path
        case .recents: return "recents"
        case .shared: return "shared"
        case .tag: return "tags"
        case .search(_, _, _, .semantic): return "searches by meaning"
        case .search: return "searches"
        case .computer: return "computer"
        case .airDrop, .network, .semanticSearch, .filing: return nil
        }
    }

    private func record(of location: Location) -> [String: Any]? {
        Self.name(of: location).flatMap { store.dictionary(forKey: Self.key)?[$0] as? [String: Any] }
    }

    /// True for the places that keep an order of their own in column view too, where every other place
    /// has the one order chosen for column view: searches by meaning, whose matches are ranked.
    static func ordersItselfInColumns(_ location: Location) -> Bool {
        location.searchKind == .semantic
    }

    /// The order chosen for a place in a kind of view; nil when none was. In column view that is the one
    /// order chosen for every place (but for a search by meaning, which has its own there too).
    private func order(for location: Location, in kind: Kind) -> Entry? {
        kind == .columns && !Self.ordersItselfInColumns(location)
            ? Entry(store.object(forKey: Self.columnsKey)) : Entry(record(of: location)?[kind.rawValue])
    }

    /// The grouping chosen for a place; nil when none was. A folder in column view has the one chosen
    /// for every folder there; everything else has the place's own, whatever the view.
    private func group(for location: Location, in kind: Kind) -> GroupKey? {
        let kept = kind == .columns && location.folderURL != nil ? store.dictionary(forKey: Self.columnsKey) : record(of: location)
        return (kept?[Self.groupField] as? String).flatMap(GroupKey.init(rawValue:))
    }

    /// True when an order was chosen for the place in this kind of view.
    func hasOrder(for location: Location, in style: ViewStyle) -> Bool {
        order(for: location, in: Kind(style)) != nil
    }

    /// True when a grouping was chosen for the place (in column view: for folders, or for this place
    /// when it is not a folder).
    func hasGroup(for location: Location, in style: ViewStyle) -> Bool {
        group(for: location, in: Kind(style)) != nil
    }

    /// What was chosen for a place in a kind of view; nil when nothing was. With only an order or only a
    /// grouping chosen, the other is the default.
    func entry(for location: Location, in style: ViewStyle) -> Entry? {
        let kind = Kind(style)
        let order = order(for: location, in: kind), group = group(for: location, in: kind)
        guard order != nil || group != nil else { return nil }
        let rest = defaultEntry(for: location, in: style)
        return Entry(sortKey: order?.sortKey ?? rest.sortKey, ascending: order?.ascending ?? rest.ascending, group: group ?? rest.group)
    }

    /// What a place nothing was chosen for is shown in: a search by meaning the best match first, in
    /// every view; Recents newest opened first, as Finder's; a folder in the defaults; everything else,
    /// and everything in column view, by name.
    func defaultEntry(for location: Location, in style: ViewStyle) -> Entry {
        let kind = Kind(style)
        if Self.ordersItselfInColumns(location) { return Entry(sortKey: .relevance) }
        guard kind != .columns else { return Entry(sortKey: .name) }
        switch location {
        case .recents:
            return Entry(sortKey: .dateLastOpened)
        case .folder:
            return Entry(store.dictionary(forKey: Self.defaultsKey)?[kind.rawValue]) ?? Entry(sortKey: .name)
        default:
            return Entry(sortKey: .name)
        }
    }

    /// What a place is shown in: its own order and grouping, or the defaults.
    func entryInEffect(for location: Location, in style: ViewStyle) -> Entry {
        entry(for: location, in: style) ?? defaultEntry(for: location, in: style)
    }

    /// The options a place has of its own in a kind of view, by the names of the settings
    /// (`BrowserSettings.placeOptionNames`); nil when it has none and the general ones apply, as they
    /// always do in column view.
    func options(of location: Location, in style: ViewStyle) -> [String: Any]? {
        let kind = Kind(style)
        guard kind != .columns else { return nil }
        return (record(of: location)?[Self.optionsField] as? [String: Any])?[kind.rawValue] as? [String: Any]
    }

    /// Makes these the options of a place in a kind of view (not in column view).
    func rememberOptions(_ options: [String: Any], of location: Location, in style: ViewStyle) {
        let kind = Kind(style)
        guard kind != .columns else { return }
        change(location) { kept in
            var all = kept[Self.optionsField] as? [String: Any] ?? [:]
            all[kind.rawValue] = options
            kept[Self.optionsField] = all
        }
    }

    /// The columns of a place's list as they were changed there; nil when they never were and the general
    /// arrangement applies.
    func columns(of location: Location) -> [[String: Any]]? {
        record(of: location)?[Self.columnsField] as? [[String: Any]]
    }

    /// Makes this the arrangement of the columns of a place's list.
    func rememberColumns(_ columns: [[String: Any]], of location: Location) {
        change(location) { $0[Self.columnsField] = columns }
    }

    /// True when a place has anything of its own in a kind of view: an order, a grouping, options, or
    /// (a list) columns.
    func hasAnythingOfItsOwn(for location: Location, in style: ViewStyle) -> Bool {
        let kind = Kind(style)
        guard kind != .columns else { return false }
        return entry(for: location, in: style) != nil || options(of: location, in: style) != nil
            || (kind == .list && columns(of: location) != nil)
    }

    /// Remembers what was chosen for a place in a kind of view. In column view the order is every
    /// place's, and the grouping every folder's when the place is a folder.
    func remember(_ entry: Entry, for location: Location, in style: ViewStyle) {
        let kind = Kind(style)
        guard kind == .columns, !Self.ordersItselfInColumns(location) else {
            change(location) { kept in
                kept[kind.rawValue] = entry.order
                kept[Self.groupField] = entry.group.rawValue
            }
            return
        }
        var columns = entry.order
        if location.folderURL != nil {
            columns[Self.groupField] = entry.group.rawValue
        } else {
            columns[Self.groupField] = store.dictionary(forKey: Self.columnsKey)?[Self.groupField]
            change(location) { $0[Self.groupField] = entry.group.rawValue }
        }
        store.set(columns, forKey: Self.columnsKey)
    }

    /// Changes a place's record and makes it the one changed last; a record left empty is taken away. No
    /// more than the limit are kept: the folders and smart folders changed longest ago go first (the few
    /// other places, Recents among them, keep theirs).
    private func change(_ location: Location, _ body: (inout [String: Any]) -> Void) {
        guard let name = Self.name(of: location) else { return }
        var all = store.dictionary(forKey: Self.key) ?? [:]
        var order = store.object(forKey: Self.orderKey) as? [String] ?? []
        var kept = all[name] as? [String: Any] ?? [:]
        body(&kept)
        order.removeAll { $0 == name }
        if kept.isEmpty {
            all[name] = nil
        } else {
            all[name] = kept
            order.append(name)
            while order.count > Self.limit, let oldest = order.firstIndex(where: { $0.contains("/") }) {
                all[order.remove(at: oldest)] = nil
            }
        }
        write(all, order)
    }

    /// Forgets the order chosen for a place in a kind of view, its grouping, and the options and columns
    /// it has of its own in that view: it is shown in the defaults again. (Column view's choices are not
    /// one place's and stay.)
    func forget(_ location: Location, in style: ViewStyle) {
        let kind = Kind(style)
        guard kind != .columns, record(of: location) != nil else { return }
        change(location) { kept in
            kept[kind.rawValue] = nil
            kept[Self.groupField] = nil
            if var all = kept[Self.optionsField] as? [String: Any] {
                all[kind.rawValue] = nil
                kept[Self.optionsField] = all.isEmpty ? nil : all
            }
            if kind == .list { kept[Self.columnsField] = nil }
        }
    }

    /// A folder that was renamed or moved takes its record along.
    func move(from old: Location, to new: Location) {
        guard case .folder = old, case .folder = new,
              let oldName = Self.name(of: old), let newName = Self.name(of: new), oldName != newName else { return }
        var all = store.dictionary(forKey: Self.key) ?? [:]
        guard let kept = all[oldName] else { return }
        var order = store.object(forKey: Self.orderKey) as? [String] ?? []
        all[oldName] = nil
        all[newName] = kept
        order.removeAll { $0 == oldName || $0 == newName }
        order.append(newName)
        write(all, order)
    }

    /// Finder's "Use as Defaults": folders without a choice of their own are shown in this order and
    /// grouping from now on, in this kind of view. (Not for column view, which has one choice anyway.)
    func useAsDefaults(_ entry: Entry, in style: ViewStyle) {
        let kind = Kind(style)
        guard kind != .columns else { return }
        var defaults = store.dictionary(forKey: Self.defaultsKey) ?? [:]
        var kept = entry.order
        kept[Self.groupField] = entry.group.rawValue
        defaults[kind.rawValue] = kept
        store.set(defaults, forKey: Self.defaultsKey)
    }

    private func write(_ all: [String: Any], _ order: [String]) {
        if all.isEmpty {
            store.removeObject(forKey: Self.key)
            store.removeObject(forKey: Self.orderKey)
        } else {
            store.set(all, forKey: Self.key)
            store.set(order, forKey: Self.orderKey)
        }
    }
}

extension BrowserWindowController {
    var viewMemory: ViewMemory { ViewMemory(store: services.store) }

    /// The key Use Groups switches on is the one grouped by last, in any window (Finder remembers it the
    /// same way).
    static let lastGroupKey = "LastGroupKey"

    /// The order and the grouping in use, as a record.
    private var viewInUse: ViewMemory.Entry {
        ViewMemory.Entry(sortKey: state.sort.key, ascending: state.sort.ascending, group: state.group)
    }

    /// What the place shown is to be shown in: its own order and grouping, or the defaults. A folder that
    /// was given an order of its own with "Always open in" before every folder had one keeps it until
    /// another is chosen.
    private var viewInEffect: ViewMemory.Entry {
        let memory = viewMemory
        if state.viewStyle != .column, memory.entry(for: state.location, in: state.viewStyle) == nil,
           let folder = state.location.folderURL, let rule = folderViewRules.rule(for: folder), let key = rule.sortKey {
            return ViewMemory.Entry(sortKey: key, ascending: rule.ascending, group: rule.group ?? .none)
        }
        return memory.entryInEffect(for: state.location, in: state.viewStyle)
    }

    /// Shows the place in the order and the grouping remembered for it in this kind of view: the place's
    /// own, or the defaults. Called when the window is sent to a place and when its view changes.
    func applyViewMemory() {
        guard ViewMemory.name(of: state.location) != nil else { return }
        let entry = viewInEffect
        appliesViewMemory = true
        defer { appliesViewMemory = false }
        let rule = SortRule(key: entry.sortKey, ascending: entry.ascending, foldersFirst: state.sort.foldersFirst)
        if state.sort != rule { state.setSort(rule) }
        if state.group != entry.group { state.setGroup(entry.group) }
    }

    /// A window starts. A new one is shown in what is remembered for its place. One that comes back from
    /// the session file in an order or a grouping nothing is recorded for (chosen before they were
    /// remembered by place) keeps it, and it is the place's from now on.
    func applyViewMemoryAtStart() {
        guard ViewMemory.name(of: state.location) != nil else { return }
        let memory = viewMemory
        let fresh = state.location == .recents && state.viewStyle != .column
            ? ViewMemory.Entry(sortKey: .dateLastOpened) : ViewMemory.Entry(sortKey: .name)
        var kept = viewInEffect
        if !memory.hasOrder(for: state.location, in: state.viewStyle),
           state.sort.key != fresh.sortKey || state.sort.ascending != fresh.ascending {
            kept.sortKey = state.sort.key
            kept.ascending = state.sort.ascending
        }
        if !memory.hasGroup(for: state.location, in: state.viewStyle), state.group != .none {
            kept.group = state.group
        }
        if kept != viewInEffect {
            memory.remember(kept, for: state.location, in: state.viewStyle)
            if kept.group != .none { services.store.set(kept.group.rawValue, forKey: Self.lastGroupKey) }
        }
        applyViewMemory()
    }

    /// The order or the grouping changed: when that was a choice made here (not the place's remembered
    /// ones being put on, and not what the place is shown in anyway), it is the place's from now on.
    func rememberView() {
        guard !appliesViewMemory, ViewMemory.name(of: state.location) != nil else { return }
        guard viewInUse != viewInEffect else { return }
        viewMemory.remember(viewInUse, for: state.location, in: state.viewStyle)
        if state.group != .none { services.store.set(state.group.rawValue, forKey: Self.lastGroupKey) }
    }

    /// The window is at another place. A folder that was renamed or moved takes its record along.
    func viewMemoryPlaceChanged(relocated: Bool) {
        if relocated, let old = viewMemoryPlace { viewMemory.move(from: old, to: state.location) }
        viewMemoryPlace = state.location
    }

    /// True for a folder shown in a view whose order "Use as Defaults" can make every folder's.
    var canUseViewAsDefaults: Bool {
        state.location.folderURL != nil && state.viewStyle != .column
    }

    /// View Options' "Use as Defaults": folders without an order, options or columns of their own are
    /// shown like this one from now on, in this kind of view.
    func useViewAsDefaults() {
        guard canUseViewAsDefaults else { return }
        let style = state.viewStyle
        viewMemory.useAsDefaults(viewInUse, in: style)
        let options = settingsInForce.placeOptions(for: style)
        if style == .list, let columns = viewMemory.columns(of: state.location) {
            services.store.set(columns, forKey: ListColumnSet(for: state.location).layoutKey)
        }
        services.settings.update { settings in
            settings = settings.with(placeOptions: options)
            settings.ownSettings.formUnion(options.keys)
        }
        // (Also when the general options were these already: the lists of other windows take the columns.)
        services.settings.announce()
    }

    /// True when the place shown has an order, a grouping, options or columns of its own in this kind of
    /// view.
    var hasViewOfItsOwn: Bool {
        viewMemory.hasAnythingOfItsOwn(for: state.location, in: state.viewStyle)
    }

    /// View Options' "Restore to Defaults": the place is shown in the defaults again.
    func forgetViewOfItsOwn() {
        guard hasViewOfItsOwn else { return }
        viewMemory.forget(state.location, in: state.viewStyle)
        applyViewMemory()
        services.settings.announce()
    }

    /// True when the place shown keeps the options of the view shown for itself: a place that lists files,
    /// in its list, its icons or its gallery. (Column view's options are every place's.)
    var keepsOptionsOfItsOwn: Bool {
        showsFiles && state.viewStyle != .column && ViewMemory.name(of: state.location) != nil
    }

    /// The settings in force for the place and the view shown: what View Options shows and changes.
    var settingsInForce: BrowserSettings {
        guard keepsOptionsOfItsOwn else { return services.settings.current }
        return content.optionsInForce ?? services.settings.inForce(at: state.location, in: state.viewStyle)
    }

    /// Changes a setting of the view shown. An option a place keeps for itself is the place's own from
    /// then on, with the view's other options as they are in force there; anything else is every place's,
    /// and Explorer's own (`BrowserSettings.ownSettings`).
    func changeViewOption(_ name: String, _ change: (inout BrowserSettings) -> Void) {
        if keepsOptionsOfItsOwn, BrowserSettings.placeOptionNames(for: state.viewStyle).contains(name) {
            services.settings.update(at: state.location, in: state.viewStyle, startingFrom: settingsInForce, change)
        } else {
            services.settings.update { settings in
                change(&settings)
                settings.ownSettings.insert(name)
            }
        }
    }

    /// The key View > Use Groups switches on: the one grouped by last in any window, else the tab's own.
    var groupKeyToSwitchOn: GroupKey? {
        services.store.string(forKey: Self.lastGroupKey).flatMap(GroupKey.init(rawValue:)).flatMap { $0 == .none ? nil : $0 }
    }
}
