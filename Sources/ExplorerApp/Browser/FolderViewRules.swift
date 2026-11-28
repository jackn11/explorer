import AppKit
import ExplorerCore

/// Finder's "Always open in … view" and "Browse in … view" (View Options), kept by Explorer for itself in
/// its settings store. (Finder keeps its own in each folder's hidden settings file, which Explorer reads
/// for icon view's options but never writes.)
///
/// A folder with the box ticked has a view of its own, and with it its own order and grouping, as a folder
/// of Finder's has: it opens in them whatever the window had, and what is changed while it is shown is the
/// folder's from then on.
struct FolderViewRules {
    /// A folder's rule: the view it always opens in, whether the folders opened from it keep that view,
    /// and the order and grouping it is shown in (nil in rules written before those were kept).
    struct Rule: Equatable {
        var viewStyle: ViewStyle
        var browses: Bool
        var sortKey: SortKey?
        var ascending = true
        var group: GroupKey?

        init(viewStyle: ViewStyle, browses: Bool, sortKey: SortKey? = nil, ascending: Bool = true, group: GroupKey? = nil) {
            self.viewStyle = viewStyle
            self.browses = browses
            self.sortKey = sortKey
            self.ascending = ascending
            self.group = group
        }
    }

    static let key = "FolderViewRules"
    let store: any KeyValueStoring

    private static func name(of folder: URL) -> String {
        folder.standardizedFileURL.path
    }

    func rule(for folder: URL) -> Rule? {
        guard let kept = store.dictionary(forKey: Self.key)?[Self.name(of: folder)] as? [String: Any],
              let style = (kept["view"] as? String).flatMap(ViewStyle.init(rawValue:)) else { return nil }
        return Rule(viewStyle: style, browses: kept["browses"] as? Bool ?? true,
                    sortKey: (kept["sort"] as? String).flatMap(SortKey.init(rawValue:)), ascending: kept["ascending"] as? Bool ?? true,
                    group: (kept["group"] as? String).flatMap(GroupKey.init(rawValue:)))
    }

    /// Sets a folder's rule, or (nil) takes it away.
    func set(_ rule: Rule?, for folder: URL) {
        var all = store.dictionary(forKey: Self.key) ?? [:]
        all[Self.name(of: folder)] = rule.map { rule -> [String: Any] in
            var kept: [String: Any] = ["view": rule.viewStyle.rawValue, "browses": rule.browses]
            if let key = rule.sortKey {
                kept["sort"] = key.rawValue
                kept["ascending"] = rule.ascending
            }
            if let group = rule.group { kept["group"] = group.rawValue }
            return kept
        }
        if all.isEmpty {
            store.removeObject(forKey: Self.key)
        } else {
            store.set(all, forKey: Self.key)
        }
    }
}

/// The rule that put a window in a folder's own view, and what the window had before.
struct FolderViewInForce {
    var rule: FolderViewRules.Rule
    var before: ViewStyle
    var sortBefore: SortRule
    var groupBefore: GroupKey
}

extension BrowserWindowController {
    var folderViewRules: FolderViewRules { FolderViewRules(store: services.store) }

    /// The window was sent to a place (a click in the sidebar, a typed path, Back, a folder opened; not the
    /// file view browsing on by itself, as column view does). A folder that always opens in a view is
    /// shown in it, in its own order and grouping. Leaving such a folder for one without a rule, the window
    /// goes back to what it had before, unless the rule says that folders opened from it keep the view
    /// ("Browse in … view").
    func applyFolderViewRule() {
        if let folder = state.location.folderURL, let rule = folderViewRules.rule(for: folder) {
            folderViewInForce = FolderViewInForce(rule: rule, before: folderViewInForce?.before ?? state.viewStyle,
                                                  sortBefore: folderViewInForce?.sortBefore ?? state.sort,
                                                  groupBefore: folderViewInForce?.groupBefore ?? state.group)
            if state.viewStyle != rule.viewStyle { state.setViewStyle(rule.viewStyle) }
            if let key = rule.sortKey { state.setSort(SortRule(key: key, ascending: rule.ascending, foldersFirst: state.sort.foldersFirst)) }
            if let group = rule.group { state.setGroup(group) }
        } else if let active = folderViewInForce {
            folderViewInForce = nil
            guard !active.rule.browses else { return }
            if state.viewStyle == active.rule.viewStyle, active.before != state.viewStyle { state.setViewStyle(active.before) }
            if active.rule.sortKey != nil { state.setSort(active.sortBefore) }
            if active.rule.group != nil { state.setGroup(active.groupBefore) }
        }
    }

    /// The view, the order or the grouping was changed in a folder that always opens in a view: the folder
    /// opens that way from now on (the box in View Options is named after the view shown, as Finder's is).
    func keepFolderViewRuleInStep() {
        guard let folder = state.location.folderURL, var rule = folderViewRules.rule(for: folder) else { return }
        let now = FolderViewRules.Rule(viewStyle: state.viewStyle, browses: rule.browses, sortKey: state.sort.key,
                                       ascending: state.sort.ascending, group: state.group)
        guard now != rule else { return }
        rule = now
        folderViewRules.set(rule, for: folder)
        if folderViewInForce != nil { folderViewInForce?.rule = rule }
    }

    /// View Options' two boxes for the folder shown.
    func setAlwaysOpensInThisView(_ on: Bool) {
        guard let folder = state.location.folderURL else { return }
        let rule = on ? FolderViewRules.Rule(viewStyle: state.viewStyle, browses: true, sortKey: state.sort.key,
                                             ascending: state.sort.ascending, group: state.group) : nil
        folderViewRules.set(rule, for: folder)
        folderViewInForce = rule.map {
            FolderViewInForce(rule: $0, before: folderViewInForce?.before ?? state.viewStyle,
                              sortBefore: folderViewInForce?.sortBefore ?? state.sort, groupBefore: folderViewInForce?.groupBefore ?? state.group)
        }
    }

    func setBrowsesInThisView(_ on: Bool) {
        guard let folder = state.location.folderURL, var rule = folderViewRules.rule(for: folder) else { return }
        rule.browses = on
        folderViewRules.set(rule, for: folder)
        if folderViewInForce != nil { folderViewInForce?.rule = rule }
    }

    // MARK: The Library folder

    /// The user's Library folder, which macOS keeps hidden.
    var libraryFolder: URL { places.home.appendingPathComponent("Library", isDirectory: true) }

    /// Whether the Library folder is shown now (its hidden mark is off). False when there is none.
    var showsLibraryFolder: Bool {
        var library = libraryFolder
        library.removeAllCachedResourceValues()
        guard let values = try? library.resourceValues(forKeys: [.isHiddenKey]) else { return false }
        return values.isHidden == false
    }

    /// Finder's "Show Library Folder" (View Options, in the home folder). The mark is the folder's own, so
    /// Finder and every other app see the change too: that is said, and asked, first.
    func setShowsLibraryFolder(_ shows: Bool) async {
        guard shows != showsLibraryFolder else { return }
        let alert = NSAlert()
        alert.messageText = shows ? "Do you want to show the Library folder?" : "Do you want to hide the Library folder?"
        alert.informativeText = "Whether the Library folder is hidden is kept with the folder itself, so this changes it in Finder too."
        alert.addButton(withTitle: shows ? "Show" : "Hide")
        alert.addButton(withTitle: "Cancel")
        guard await services.windows.ask(alert, in: window) == .alertFirstButtonReturn else { return }
        var library = libraryFolder
        var values = URLResourceValues()
        values.isHidden = !shows
        do {
            try library.setResourceValues(values)
        } catch {
            services.feedback.errorSound()
        }
    }
}
