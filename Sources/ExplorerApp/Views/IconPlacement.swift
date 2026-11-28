import AppKit
import ExplorerCore

/// How the icons of icon view are arranged: Finder's View > Sort By for icon view.
public nonisolated enum IconPlacementMode: String, Sendable {
    /// Kept in the window's sort order, row after row.
    case sorted
    /// Sort By > None: every icon stays where it was put.
    case free
    /// Sort By > Snap to Grid: as `free`, with every icon on a place of the grid.
    case grid

    /// True when icons can be put anywhere by hand.
    public var isByHand: Bool { self != .sorted }
}

/// The grid icons stand on: places one cell apart, starting a margin in from the top left.
public nonisolated struct IconGrid: Equatable, Sendable {
    /// One place of the grid.
    public struct Slot: Hashable, Sendable {
        public var column: Int
        public var row: Int

        public init(column: Int, row: Int) {
            self.column = column
            self.row = row
        }
    }

    public var cell: CGSize
    public var inset: CGFloat

    public init(cell: CGSize, inset: CGFloat = 10) {
        self.cell = CGSize(width: max(cell.width, 1), height: max(cell.height, 1))
        self.inset = inset
    }

    /// How many places a row has in a view this wide (at least one).
    public func columns(inWidth width: CGFloat) -> Int {
        max(1, Int(((width - 2 * inset) / cell.width).rounded(.down)))
    }

    /// Where the cell at a place starts (its top left corner; the view's y grows downwards).
    public func origin(of slot: Slot) -> CGPoint {
        CGPoint(x: inset + CGFloat(slot.column) * cell.width, y: inset + CGFloat(slot.row) * cell.height)
    }

    /// The place nearest to where a cell starts.
    public func slot(nearest origin: CGPoint) -> Slot {
        Slot(column: max(0, Int(((origin.x - inset) / cell.width).rounded())), row: max(0, Int(((origin.y - inset) / cell.height).rounded())))
    }

    /// The places in the order they fill up: row after row, `columns` to a row.
    public func slot(at index: Int, columns: Int) -> Slot {
        let columns = max(columns, 1)
        return Slot(column: index % columns, row: index / columns)
    }

    /// The first place, row after row, that none of `taken` stands on.
    public func firstFree(_ taken: Set<Slot>, columns: Int) -> Slot {
        var index = 0
        while taken.contains(slot(at: index, columns: columns)) { index += 1 }
        return slot(at: index, columns: columns)
    }

    /// Every cell moved onto the grid: each to the place nearest to it, and when that place is taken by an
    /// earlier one, to the free place nearest to that (searched ring by ring around it). Finder's Clean Up.
    public func snapped(_ origins: [CGPoint]) -> [CGPoint] {
        var taken: Set<Slot> = []
        return origins.map { origin in
            let wanted = slot(nearest: origin)
            var chosen = wanted
            var ring = 0
            search: while taken.contains(chosen) {
                ring += 1
                for row in (wanted.row - ring)...(wanted.row + ring) {
                    for column in (wanted.column - ring)...(wanted.column + ring)
                    where row >= 0 && column >= 0 && (abs(row - wanted.row) == ring || abs(column - wanted.column) == ring) {
                        let candidate = Slot(column: column, row: row)
                        if !taken.contains(candidate) {
                            chosen = candidate
                            break search
                        }
                    }
                }
            }
            taken.insert(chosen)
            return self.origin(of: chosen)
        }
    }

    /// Cells in grid order: the first at the first place, row after row. Finder's Clean Up By.
    public func inOrder(count: Int, columns: Int) -> [CGPoint] {
        (0..<count).map { origin(of: slot(at: $0, columns: columns)) }
    }

    /// Where the cells without a place of their own go: each to the first free place, row after row, among
    /// the cells that have one. `origins[i]` is nil for a cell without a place.
    public func filled(_ origins: [CGPoint?], columns: Int) -> [CGPoint] {
        var taken = Set(origins.compactMap { $0 }.map { slot(nearest: $0) })
        return origins.map { origin in
            if let origin { return origin }
            let free = firstFree(taken, columns: columns)
            taken.insert(free)
            return self.origin(of: free)
        }
    }
}

/// Where a folder's icons were put by hand, and whether the folder is arranged by hand at all. Explorer's
/// own record, kept in its settings store by folder: Finder keeps its own in each folder's hidden settings
/// file, which Explorer reads (for a folder first arranged here, the icons start where Finder has them) and
/// never writes.
struct IconPlacementStore {
    struct Entry: Equatable {
        var mode: IconPlacementMode
        /// Where each item's cell starts, by the item's name.
        var origins: [String: CGPoint]
    }

    static let key = "IconPlacements"
    /// At most this many folders are remembered; the ones arranged longest ago go first.
    static let limit = 300
    let store: any KeyValueStoring

    private static func name(of folder: URL) -> String {
        folder.standardizedFileURL.path
    }

    func entry(for folder: URL) -> Entry? {
        guard let kept = store.dictionary(forKey: Self.key)?[Self.name(of: folder)] as? [String: Any],
              let mode = (kept["mode"] as? String).flatMap(IconPlacementMode.init(rawValue:)) else { return nil }
        var origins: [String: CGPoint] = [:]
        for (name, value) in kept["origins"] as? [String: [Double]] ?? [:] where value.count == 2 {
            origins[name] = CGPoint(x: value[0], y: value[1])
        }
        return Entry(mode: mode, origins: origins)
    }

    /// Remembers a folder's arrangement, or (nil) forgets it: the folder is kept sorted again. (A record
    /// that says "sorted" is kept for a folder Finder has arranged by hand: without it the folder would
    /// start as Finder has it again at every visit.)
    func set(_ entry: Entry?, for folder: URL) {
        var all = store.dictionary(forKey: Self.key) ?? [:]
        var order = store.object(forKey: Self.key + "Order") as? [String] ?? []
        let name = Self.name(of: folder)
        order.removeAll { $0 == name }
        if let entry {
            all[name] = ["mode": entry.mode.rawValue,
                         "origins": entry.origins.mapValues { [Double($0.x), Double($0.y)] }] as [String: Any]
            order.append(name)
            while order.count > Self.limit {
                all[order.removeFirst()] = nil
            }
        } else {
            all[name] = nil
        }
        if all.isEmpty {
            store.removeObject(forKey: Self.key)
            store.removeObject(forKey: Self.key + "Order")
        } else {
            store.set(all, forKey: Self.key)
            store.set(order, forKey: Self.key + "Order")
        }
    }
}

/// The layout of icons arranged by hand: every cell stands where its origin says. The collection view
/// scrolls as far as the farthest cell reaches.
final class FreeIconLayout: NSCollectionViewLayout {
    var itemSize = NSSize(width: 100, height: 100) {
        didSet { if itemSize != oldValue { invalidateLayout() } }
    }
    /// Where each item's cell starts, by the item's place in the list.
    var origins: [CGPoint] = [] {
        didSet { invalidateLayout() }
    }
    var margin: CGFloat = 10

    private func frame(at index: Int) -> NSRect? {
        origins.indices.contains(index) ? NSRect(origin: origins[index], size: itemSize) : nil
    }

    override var collectionViewContentSize: NSSize {
        let reach = origins.reduce(NSSize.zero) { size, origin in
            NSSize(width: max(size.width, origin.x + itemSize.width + margin), height: max(size.height, origin.y + itemSize.height + margin))
        }
        let visible = collectionView?.enclosingScrollView?.contentSize ?? .zero
        return NSSize(width: max(reach.width, visible.width), height: max(reach.height, visible.height))
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard let frame = frame(at: indexPath.item) else { return nil }
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attributes.frame = frame
        return attributes
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        origins.indices.compactMap { index in
            guard let frame = frame(at: index), frame.intersects(rect) else { return nil }
            return layoutAttributesForItem(at: IndexPath(item: index, section: 0))
        }
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        // The content is at least as large as what is in view.
        true
    }

    /// No gap opens between icons while files are dragged over them.
    override func layoutAttributesForInterItemGap(before indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        nil
    }
}
