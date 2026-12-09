import ExplorerCore
import Foundation

/// The order and the grouping of each place, remembered the way Finder remembers them. A folder has its
/// own, which come back whenever the folder is shown, in any window and after a restart: an order for its
/// list, one for its icons and one for its gallery, and one grouping for the three. Column view has one
/// order and grouping for every place. Recents and the other places that are searches have their own. A
/// place nothing was chosen for is shown in the defaults (View Options: "Use as Defaults").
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
            group = (kept["group"] as? String).flatMap(GroupKey.init(rawValue:)) ?? .none
        }

        fileprivate var kept: [String: Any] {
            ["sort": sortKey.rawValue, "ascending": ascending, "group": group.rawValue]
        }
    }

    /// Which order a view reads. List, icon and gallery view each have their own for a place, as Finder's
    /// do (a folder sorted by date as a list is not thereby sorted by date as icons); a place's grouping
    /// is the same in the three.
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

    /// The places' own records, by place and kind of view.
    static let key = "ViewMemory"
    /// The places with a record, the one changed longest ago first.
    static let orderKey = "ViewMemoryOrder"
    /// Column view's one record.
    static let columnsKey = "ViewMemoryColumns"
    /// What folders without a record of their own are shown in, by kind of view.
    static let defaultsKey = "ViewMemoryDefaults"
    /// At most this many places are remembered; the ones changed longest ago go first.
    static let limit = 2000
    /// Where a place's record holds its grouping (beside its orders, which are by kind of view).
    private static let groupField = "group"
    let store: any KeyValueStoring

    /// The name a place's record is kept under; nil for the places that list no files. A folder's is its
    /// path (which begins with a slash, so no other name can be one).
    static func name(of location: Location) -> String? {
        switch location {
        case .folder(let url): return url.standardizedFileURL.path
        case .savedSearch(let url): return "saved:" + url.standardizedFileURL.path
        case .recents: return "recents"
        case .shared: return "shared"
        case .tag: return "tags"
        case .search: return "searches"
        case .computer: return "computer"
        case .airDrop, .network, .semanticSearch, .filing: return nil
        }
    }

    /// What was chosen for a place in a kind of view; nil when nothing was. In column view that is the
    /// one choice made for every place. Elsewhere the order is the kind of view's and the grouping the
    /// place's: with only one of them chosen, the other is the default.
    func entry(for location: Location, in style: ViewStyle) -> Entry? {
        let kind = Kind(style)
        if kind == .columns { return Entry(store.object(forKey: Self.columnsKey)) }
        guard let name = Self.name(of: location),
              let kept = store.dictionary(forKey: Self.key)?[name] as? [String: Any] else { return nil }
        let order = Entry(kept[kind.rawValue])
        let group = (kept[Self.groupField] as? String).flatMap(GroupKey.init(rawValue:))
        guard order != nil || group != nil else { return nil }
        let rest = defaultEntry(for: location, in: style)
        return Entry(sortKey: order?.sortKey ?? rest.sortKey, ascending: order?.ascending ?? rest.ascending, group: group ?? rest.group)
    }

    /// What a place nothing was chosen for is shown in: Recents newest opened first, as Finder's; a folder
    /// in the defaults; everything else by name.
    func defaultEntry(for location: Location, in style: ViewStyle) -> Entry {
        let kind = Kind(style)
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

    /// Remembers what was chosen for a place in a kind of view. In column view the choice is every
    /// place's.
    func remember(_ entry: Entry, for location: Location, in style: ViewStyle) {
        let kind = Kind(style)
        if kind == .columns {
            store.set(entry.kept, forKey: Self.columnsKey)
            return
        }
        guard let name = Self.name(of: location) else { return }
        var all = store.dictionary(forKey: Self.key) ?? [:]
        var order = store.object(forKey: Self.orderKey) as? [String] ?? []
        var kept = all[name] as? [String: Any] ?? [:]
        kept[kind.rawValue] = ["sort": entry.sortKey.rawValue, "ascending": entry.ascending] as [String: Any]
        kept[Self.groupField] = entry.group.rawValue
        all[name] = kept
        order.removeAll { $0 == name }
        order.append(name)
        while order.count > Self.limit {
            all[order.removeFirst()] = nil
        }
        store.set(all, forKey: Self.key)
        store.set(order, forKey: Self.orderKey)
    }

    /// Forgets the order chosen for a place in a kind of view, and its grouping: it is shown in the
    /// defaults again. (Column view's one choice is not a place's and stays.)
    func forget(_ location: Location, in style: ViewStyle) {
        let kind = Kind(style)
        guard kind != .columns, let name = Self.name(of: location) else { return }
        var all = store.dictionary(forKey: Self.key) ?? [:]
        guard var kept = all[name] as? [String: Any] else { return }
        kept[kind.rawValue] = nil
        kept[Self.groupField] = nil
        var order = store.object(forKey: Self.orderKey) as? [String] ?? []
        if kept.isEmpty {
            all[name] = nil
            order.removeAll { $0 == name }
        } else {
            all[name] = kept
        }
        write(all, order)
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
        defaults[kind.rawValue] = entry.kept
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
    /// the session file in an order nothing is recorded for (it was chosen before orders were remembered
    /// by place) keeps that order, which is the place's from now on.
    func applyViewMemoryAtStart() {
        guard ViewMemory.name(of: state.location) != nil else { return }
        let fresh = state.location == .recents && state.viewStyle != .column
            ? ViewMemory.Entry(sortKey: .dateLastOpened) : ViewMemory.Entry(sortKey: .name)
        if viewInUse != fresh, viewMemory.entry(for: state.location, in: state.viewStyle) == nil {
            rememberView()
        } else {
            applyViewMemory()
        }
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

    /// View Options' "Use as Defaults": folders without an order of their own are shown like this one.
    func useViewAsDefaults() {
        guard canUseViewAsDefaults else { return }
        viewMemory.useAsDefaults(viewInUse, in: state.viewStyle)
    }

    /// True when the place shown has an order or a grouping of its own in this kind of view.
    var hasViewOfItsOwn: Bool {
        state.viewStyle != .column && viewMemory.entry(for: state.location, in: state.viewStyle) != nil
    }

    /// View Options' "Restore to Defaults": the place is shown in the defaults again.
    func forgetViewOfItsOwn() {
        guard hasViewOfItsOwn else { return }
        viewMemory.forget(state.location, in: state.viewStyle)
        applyViewMemory()
    }

    /// The key View > Use Groups switches on: the one grouped by last in any window, else the tab's own.
    var groupKeyToSwitchOn: GroupKey? {
        services.store.string(forKey: Self.lastGroupKey).flatMap(GroupKey.init(rawValue:)).flatMap { $0 == .none ? nil : $0 }
    }
}
