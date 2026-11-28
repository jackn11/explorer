import AppKit

/// The sizes of one file row in a column pane or in the list view, worked out from the text size alone.
///
/// Where the numbers come from: a Finder window measured at a text size of 17 points: column rows are 28
/// points apart, list rows 26; in both the icon is a 22-point square at the cell's left edge (the folder
/// drawn in it is 20 wide) and the name's field starts 4 points after it; a column's rows start 6 points
/// under the toolbar. The other known pair is Finder's defaults: 13-point text with a 16-point icon, and
/// AppKit's own 24-point table row. One rule fits both pairs for each number: a column row is the text size
/// plus 11, a list row the text size plus 9, the icon one and a half times the text size less 3.5. Sizes in
/// between follow the rule and have not been measured.
public nonisolated struct FileRowMetrics: Equatable, Sendable {
    /// Which kind of row: Finder's list rows are closer together than its column rows.
    public nonisolated enum Kind: Sendable {
        case column
        case list
    }

    /// The size of the name, in points. Whole numbers between 9 and 64, as the settings offer them.
    public let textSize: CGFloat
    public let kind: Kind

    /// Metrics for a text size from the settings (`columnTextSize`, `listTextSize`).
    public init(textSize: CGFloat, kind: Kind = .column) {
        let usable = textSize.isFinite ? textSize : 13
        self.textSize = min(max(usable.rounded(), 9), 64)
        self.kind = kind
    }

    /// From one row's top edge to the next row's.
    public var rowHeight: CGFloat { textSize + (kind == .list ? 9 : 11) }
    /// The icon is a square of this size.
    public var iconSize: CGFloat { max(12, (textSize * 1.5 - 3.5).rounded()) }
    /// Space between the cell's left edge and the icon. (An outline's cell starts 1 point sooner than
    /// Finder's list cell does: 15 points from the row's edge against 16, both measured.)
    public var leadingPadding: CGFloat { kind == .list ? 1 : 0 }
    /// Space between the icon and the name's field. (Finder's field starts 4 points after the icon and its
    /// text 1 point sooner in it than a label's: the letters land on the same pixels with 3.)
    public var iconGap: CGFloat { 3 }
    /// Space between the last mark (tag dots, cloud mark, folder arrow) and the cell's right edge. Less
    /// than nothing: Finder's arrow ends half a point outside where the cell does (measured), and a
    /// symbol is drawn a point and a half inside its box.
    public var trailingPadding: CGFloat { -1 }
    /// The folder arrow is drawn at this size: Finder's is a small bold one, 3.5 by 6 points at 17-point
    /// text. (A bold chevron of 7 points came out 4 by 6.5, measured pixel by pixel on 2026-11-26; one of
    /// 6.5 points is Finder's size.)
    public var arrowPointSize: CGFloat { max(6, ((textSize * 0.41) * 2).rounded() / 2 - 0.5) }
    /// Space between the name and the marks, and between one mark and the next.
    public var markGap: CGFloat { 5 }
    /// The diameter of one tag dot.
    public var dotDiameter: CGFloat { max(8, (textSize * 0.62).rounded()) }
    /// How far each further tag dot is shifted: they overlap, as Finder's do.
    public var dotStep: CGFloat { (dotDiameter * 0.55).rounded() }
    /// The cloud status mark is a square of this size.
    public var cloudSize: CGFloat { textSize + 3 }
    /// The width kept for the folder arrow. The name runs up to it, as Finder's does (its name field ends
    /// 2 points before the arrow).
    public var arrowWidth: CGFloat { max(6, (textSize * 0.41).rounded()) }

    /// The font names are drawn in.
    @MainActor public var font: NSFont { .systemFont(ofSize: textSize) }
    /// The font dates are drawn in: the same, with digits all as wide as each other, as Finder writes its
    /// dates (seen pixel by pixel, 2026-11-26: "11/24/26, 5:16 PM" is 9 points wider in Finder's list than in
    /// the ordinary font, each "1" as wide as a "4").
    @MainActor public var dateFont: NSFont { .monospacedDigitSystemFont(ofSize: textSize, weight: .regular) }
}
