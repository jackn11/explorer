import ExplorerCore
import Foundation

// The per-view parts of `FinderPreferences`: what View > Show View Options sets with "Use as Defaults".
//
// Where these defaults come from: Finder keeps the options as whole dictionaries (`StandardViewSettings`,
// `StandardViewOptions`) whose built-in default is "no dictionary", so its table of defaults has no value
// per option. The values used here when an option is missing are the ones macOS 27.0 starts with in the copy of the same settings that the Open and Save panels keep under `FK_StandardViewSettings`,
// `FK_DefaultListViewSettings` and `FK_StandardViewOptions2`, which nobody has changed there, and for
// gallery view (which has no such copy) the values in Finder's own settings. Apple documents the options
// but not their starting values, so these are observations, not documented defaults.

/// The column identifiers Finder stores for list view, and how they map to Explorer's sort keys.
///
/// The identifiers are the strings in Finder 27.0's settings and binary: `name`, `dateModified`,
/// `dateCreated`, `dateLastOpened`, `dateAdded`, `size`, `kind`, `label` (the Tags column), `version`,
/// `comments`, `shareOwner` (Shared By), `shareLastEditor` (Last Modified By), `invitationStatus` and
/// `ubiquity` (iCloud Status).
public enum FinderColumn {
    /// The sort key for a column or arrangement identifier, or nil for a column Explorer cannot sort by
    /// yet (Version, Comments, the sharing columns, iCloud Status).
    public static func sortKey(for identifier: String) -> SortKey? {
        switch identifier {
        case "name": return .name
        case "kind": return .kind
        case "dateLastOpened": return .dateLastOpened
        case "dateAdded": return .dateAdded
        case "dateModified": return .dateModified
        case "dateCreated": return .dateCreated
        case "size": return .size
        case "label": return .tags
        default: return nil
        }
    }

    /// The identifier Finder stores for a sort key; nil for relevance, which Finder has no name for.
    public static func identifier(for key: SortKey) -> String? {
        switch key {
        case .name: return "name"
        case .kind: return "kind"
        case .dateLastOpened: return "dateLastOpened"
        case .dateAdded: return "dateAdded"
        case .dateModified: return "dateModified"
        case .dateCreated: return "dateCreated"
        case .size: return "size"
        case .tags: return "label"
        case .relevance: return nil
        }
    }
}

/// List view's options.
public struct ListViewOptions: Sendable, Equatable {
    /// One column of the list view, as Finder saves it.
    public struct Column: Sendable, Equatable {
        /// Finder's identifier for the column (see `FinderColumn`).
        public var identifier: String
        /// Whether the column is shown. The Name column always is.
        public var isVisible: Bool
        /// The column's width in points.
        public var width: Double
        /// The direction the column sorts in when it is the sort column.
        public var ascending: Bool

        /// A column with the given saved state.
        public init(identifier: String, isVisible: Bool, width: Double, ascending: Bool) {
            self.identifier = identifier
            self.isVisible = isVisible
            self.width = width
            self.ascending = ascending
        }
    }

    /// The columns in Finder's order, hidden ones included. Always starts with a Name column.
    public var columns: [Column]
    /// The identifier of the column the list is sorted by (default `name`).
    public var sortColumn: String
    /// "Text size" in points (default 13).
    public var textSize: Double
    /// A second text size Finder saves next to `textSize` as `axTextSize` when a larger text size for
    /// Finder is chosen in System Settings > Accessibility > Display. Nil when absent.
    public var accessibilityTextSize: Double?
    /// "Icon size": 16 (small) or 32 (large) points (default 16).
    public var iconSize: Double
    /// "Use relative dates": Today and Yesterday instead of the date (default on).
    public var usesRelativeDates: Bool
    /// "Calculate all sizes": show folder sizes too (default off).
    public var calculatesAllSizes: Bool
    /// "Show icon preview": thumbnails instead of generic icons (default on).
    public var showsIconPreview: Bool

    /// The size text is drawn at: the accessibility size when Finder saved one, else `textSize`.
    ///
    /// Which of the two Finder draws with was not observed directly. The reading rests on column view,
    /// which saves a single size: with a larger text size chosen, that one equals the other views'
    /// `axTextSize`, not their `textSize`.
    public var displayTextSize: Double { accessibilityTextSize ?? textSize }

    /// Finder's own list columns with their default widths, visibility and directions.
    public static let defaultColumns: [Column] = [
        Column(identifier: "name", isVisible: true, width: 300, ascending: true),
        Column(identifier: "dateModified", isVisible: true, width: 181, ascending: false),
        Column(identifier: "dateCreated", isVisible: false, width: 181, ascending: false),
        Column(identifier: "size", isVisible: true, width: 97, ascending: false),
        Column(identifier: "kind", isVisible: true, width: 115, ascending: true),
        Column(identifier: "label", isVisible: false, width: 100, ascending: true),
        Column(identifier: "version", isVisible: false, width: 75, ascending: true),
        Column(identifier: "comments", isVisible: false, width: 300, ascending: true),
        Column(identifier: "dateLastOpened", isVisible: false, width: 200, ascending: false),
        Column(identifier: "shareOwner", isVisible: false, width: 200, ascending: false),
        Column(identifier: "shareLastEditor", isVisible: false, width: 200, ascending: false),
    ]

    /// Finder's defaults.
    public init() {
        self.init(extended: nil, legacy: nil)
    }

    /// Parses `ExtendedListViewSettingsV2` (columns as an ordered array), falling back to the older
    /// `ListViewSettings` (columns as a dictionary with an `index` each), then to the defaults.
    init(extended: [String: Any]?, legacy: [String: Any]?) {
        let source = extended ?? legacy ?? [:]
        var parsed = ListViewOptions.columns(fromArray: PreferenceValue.array(extended?["columns"]))
        if parsed.isEmpty {
            parsed = ListViewOptions.columns(fromDictionary: PreferenceValue.dictionary(legacy?["columns"]))
        }
        if parsed.isEmpty {
            parsed = ListViewOptions.defaultColumns
        }
        // Finder always shows Name, and shows it first.
        if let index = parsed.firstIndex(where: { $0.identifier == "name" }) {
            var name = parsed.remove(at: index)
            name.isVisible = true
            parsed.insert(name, at: 0)
        } else {
            parsed.insert(ListViewOptions.defaultColumns[0], at: 0)
        }
        columns = parsed

        let sort = PreferenceValue.string(source["sortColumn"]) ?? "name"
        sortColumn = parsed.contains { $0.identifier == sort } ? sort : "name"
        textSize = ViewOptionValue.size(source["textSize"]) ?? 13
        accessibilityTextSize = ViewOptionValue.size(source["axTextSize"])
        iconSize = ViewOptionValue.size(source["iconSize"]) ?? 16
        usesRelativeDates = PreferenceValue.bool(source["useRelativeDates"]) ?? true
        calculatesAllSizes = PreferenceValue.bool(source["calculateAllSizes"]) ?? false
        showsIconPreview = PreferenceValue.bool(source["showIconPreview"]) ?? true
    }

    private static func column(identifier: String, from entry: [String: Any]) -> Column {
        let standard = defaultColumns.first { $0.identifier == identifier }
        return Column(
            identifier: identifier,
            isVisible: PreferenceValue.bool(entry["visible"]) ?? standard?.isVisible ?? false,
            width: ViewOptionValue.size(entry["width"]) ?? standard?.width ?? 100,
            ascending: PreferenceValue.bool(entry["ascending"]) ?? standard?.ascending ?? true)
    }

    private static func columns(fromArray array: [Any]?) -> [Column] {
        var seen = Set<String>()
        var result: [Column] = []
        for case let entry as [String: Any] in array ?? [] {
            guard let identifier = PreferenceValue.string(entry["identifier"]), !identifier.isEmpty,
                  seen.insert(identifier).inserted else { continue }
            result.append(column(identifier: identifier, from: entry))
        }
        return result
    }

    private static func columns(fromDictionary dictionary: [String: Any]?) -> [Column] {
        var indexed: [(index: Int, column: Column)] = []
        for (identifier, value) in dictionary ?? [:] {
            guard !identifier.isEmpty, let entry = value as? [String: Any] else { continue }
            indexed.append((PreferenceValue.int(entry["index"]) ?? Int.max, column(identifier: identifier, from: entry)))
        }
        // Dictionaries have no order of their own: by saved index, then by name so the result is stable.
        indexed.sort { ($0.index, $0.column.identifier) < ($1.index, $1.column.identifier) }
        return indexed.map(\.column)
    }
}

/// Column view's options.
public struct ColumnViewOptions: Sendable, Equatable {
    /// "Text size" in points (`FontSize`; default 13).
    public var fontSize: Double
    /// The width new columns get, in points (`ColumnWidth`; default 245).
    public var columnWidth: Double
    /// "Show icons" (`ColumnShowIcons`; default on).
    public var showsIcons: Bool
    /// "Show icon preview": thumbnails instead of generic icons (`ShowIconThumbnails`; default on).
    public var showsIconThumbnails: Bool
    /// "Show preview column" (`ShowPreview`; default on).
    public var showsPreviewColumn: Bool
    /// Whether folders show the arrow at the right edge of their row (`ColumnShowFolderArrow`; default on).
    public var showsFolderArrow: Bool

    /// Finder's defaults.
    public init() {
        self.init([:])
    }

    init(_ options: [String: Any]) {
        fontSize = ViewOptionValue.size(options["FontSize"]) ?? 13
        columnWidth = ViewOptionValue.size(options["ColumnWidth"]) ?? 245
        showsIcons = PreferenceValue.bool(options["ColumnShowIcons"]) ?? true
        showsIconThumbnails = PreferenceValue.bool(options["ShowIconThumbnails"]) ?? true
        showsPreviewColumn = PreferenceValue.bool(options["ShowPreview"]) ?? true
        showsFolderArrow = PreferenceValue.bool(options["ColumnShowFolderArrow"]) ?? true
    }
}

/// How icon view (and gallery view) keeps its items in order: View > Sort By, Clean Up, Snap to Grid.
public enum IconArrangement: Sendable, Equatable {
    /// Sort By > None: icons stay where they are put (`none`).
    case freePlacement
    /// "Snap to Grid": free placement on the grid (`grid`).
    case snapToGrid
    /// Kept sorted by a key (`name`, `kind`, `dateModified` and the other column identifiers).
    case sorted(SortKey)

    /// Reads Finder's `arrangeBy` string. An arrangement Explorer does not know reads as nil.
    init?(identifier: String) {
        switch identifier {
        case "none": self = .freePlacement
        case "grid": self = .snapToGrid
        default:
            guard let key = FinderColumn.sortKey(for: identifier) else { return nil }
            self = .sorted(key)
        }
    }
}

/// Icon view's options.
public struct IconViewOptions: Sendable, Equatable {
    /// "Icon size" in points (default 64).
    public var iconSize: Double
    /// "Grid spacing" in points (default 54).
    public var gridSpacing: Double
    /// "Text size" in points (default 12).
    public var textSize: Double
    /// The second text size Finder saves as `axTextSize` (see `ListViewOptions.accessibilityTextSize`).
    public var accessibilityTextSize: Double?
    /// "Label position": true for Bottom, false for Right (default Bottom).
    public var labelOnBottom: Bool
    /// "Show item info": a second line with the item count, size or dimensions (default off).
    public var showsItemInfo: Bool
    /// "Show icon preview": thumbnails instead of generic icons (default on).
    public var showsIconPreview: Bool
    /// "Sort By" (default None: free placement).
    public var arrangeBy: IconArrangement

    /// The size labels are drawn at (see `ListViewOptions.displayTextSize`).
    public var displayTextSize: Double { accessibilityTextSize ?? textSize }

    /// Finder's defaults.
    public init() {
        self.init([:])
    }

    init(_ settings: [String: Any]) {
        iconSize = ViewOptionValue.size(settings["iconSize"]) ?? 64
        gridSpacing = ViewOptionValue.size(settings["gridSpacing"]) ?? 54
        textSize = ViewOptionValue.size(settings["textSize"]) ?? 12
        accessibilityTextSize = ViewOptionValue.size(settings["axTextSize"])
        labelOnBottom = PreferenceValue.bool(settings["labelOnBottom"]) ?? true
        showsItemInfo = PreferenceValue.bool(settings["showItemInfo"]) ?? false
        showsIconPreview = PreferenceValue.bool(settings["showIconPreview"]) ?? true
        arrangeBy = PreferenceValue.string(settings["arrangeBy"]).flatMap(IconArrangement.init(identifier:)) ?? .freePlacement
    }
}

/// Gallery view's options.
public struct GalleryViewOptions: Sendable, Equatable {
    /// "Thumbnail size": the height of the strip's thumbnails in points (default 48).
    public var iconSize: Double
    /// "Show icon preview" (default on).
    public var showsIconPreview: Bool
    /// "Sort By" (default Name).
    public var arrangeBy: IconArrangement
    /// "Show preview column": the preview pane at the right of the gallery (default on: a new Finder
    /// window in gallery view shows it, seen 2026-11-26).
    public var showsPreviewColumn: Bool

    /// Finder's defaults.
    public init() {
        self.init([:])
    }

    init(_ settings: [String: Any]) {
        iconSize = ViewOptionValue.size(settings["iconSize"]) ?? 48
        showsIconPreview = PreferenceValue.bool(settings["showIconPreview"]) ?? true
        arrangeBy = PreferenceValue.string(settings["arrangeBy"]).flatMap(IconArrangement.init(identifier:)) ?? .sorted(.name)
        showsPreviewColumn = PreferenceValue.bool(settings["showPreviewColumn"] ?? settings["ShowPreview"] ?? settings["showPreview"]) ?? true
    }
}

enum ViewOptionValue {
    /// A size in points: a positive number of a plausible magnitude. Anything else counts as missing, so a
    /// damaged setting can never produce a zero-sized or absurdly large row.
    static func size(_ value: Any?) -> Double? {
        guard let number = PreferenceValue.double(value), number > 0, number <= 4096 else { return nil }
        return number
    }
}
