import ExplorerCore
import Foundation

/// Writes an item's values the way Finder's list view does.
///
/// - Dates: "Today at 10:30 AM", "Yesterday at 4:05 PM", then "Nov 20, 2026 at 3:14 PM"; without "Use
///   relative dates" every date is written out. A date column writes all its dates in the longest of
///   Finder's forms that fits its width (`DateStyle`): in a Finder window at 17-point text the 181-point
///   Date Modified column reads "9/3/26, 3:34 AM" and "Yesterday, 5:16 PM" (measured 2026-11-25).
/// - Sizes: Foundation's file style ("5 bytes", "123 KB", "3.2 GB"); an empty file is "Zero bytes".
/// - A value that is missing, and the size of a folder, is "--" (Finder's own string for an empty value).
/// - Tags: the names, separated by commas.
public final class FileValueFormatter {
    /// What a column shows when there is no value.
    public static let missing = "--"

    /// The forms a date column can take, longest first.
    public nonisolated enum DateStyle: Int, CaseIterable, Sendable {
        /// "Wednesday, September 3, 2026 at 3:34 AM"
        case full
        /// "September 3, 2026 at 3:34 AM"
        case long
        /// "Sep 3, 2026 at 3:34 AM"
        case medium
        /// "9/3/26, 3:34 AM"
        case short
        /// "9/3/26"
        case dateOnly
    }

    /// Whether today's and yesterday's dates are written as words.
    public let usesRelativeDates: Bool
    private let dates = DateFormatter()
    private var styled: [DateStyle: DateFormatter] = [:]
    private var widest: [DateStyle: String] = [:]
    private let locale: Locale
    private let timeZone: TimeZone
    private let sizes = ByteCountFormatter()
    private let emptySize: String

    /// `locale` and `timeZone` are the user's own in the app; tests fix them so the text is the same
    /// everywhere.
    public init(usesRelativeDates: Bool, locale: Locale = .current, timeZone: TimeZone = .current) {
        self.usesRelativeDates = usesRelativeDates
        self.locale = locale
        self.timeZone = timeZone
        dates.locale = locale
        dates.timeZone = timeZone
        dates.dateStyle = .medium
        dates.timeStyle = .short
        dates.doesRelativeDateFormatting = usesRelativeDates
        sizes.countStyle = .file
        // The file style writes an empty file as "Zero KB"; counted in bytes alone it is "Zero bytes" (both
        // read on macOS 27.0). The second is used, since nothing else in the column is a zero of a larger
        // unit. What Finder writes for an empty file has not been compared.
        let bytesOnly = ByteCountFormatter()
        bytesOnly.countStyle = .file
        bytesOnly.allowedUnits = .useBytes
        emptySize = bytesOnly.string(fromByteCount: 0)
    }

    /// A date column's text.
    public func date(_ date: Date?, style: DateStyle = .medium) -> String {
        guard let date else { return Self.missing }
        return formatter(for: style).string(from: date)
    }

    /// A date about as wide as dates get in `style`, written out (never "Today"): what a column is
    /// measured against when its form is chosen.
    public func widestDate(in style: DateStyle) -> String {
        if let known = widest[style] { return known }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        // Wednesday, September 27, 2028 at 10:38 PM: the longest weekday and month names, two-digit day,
        // hour and minute.
        let sample = calendar.date(from: DateComponents(year: 2028, month: 9, day: 27, hour: 22, minute: 38)) ?? Date(timeIntervalSince1970: 1_853_000_000)
        let plain = DateFormatter()
        configure(plain, style, relative: false)
        let text = plain.string(from: sample)
        widest[style] = text
        return text
    }

    /// The longest form whose widest date is no wider than `width` when measured by `measure`.
    public func dateStyle(fitting width: CGFloat, measure: (String) -> CGFloat) -> DateStyle {
        for style in DateStyle.allCases where measure(widestDate(in: style)) <= width { return style }
        return .dateOnly
    }

    private func formatter(for style: DateStyle) -> DateFormatter {
        if style == .medium { return dates }
        if let made = styled[style] { return made }
        let made = DateFormatter()
        configure(made, style, relative: usesRelativeDates)
        styled[style] = made
        return made
    }

    private func configure(_ formatter: DateFormatter, _ style: DateStyle, relative: Bool) {
        formatter.locale = locale
        formatter.timeZone = timeZone
        switch style {
        case .full: formatter.dateStyle = .full
        case .long: formatter.dateStyle = .long
        case .medium: formatter.dateStyle = .medium
        case .short, .dateOnly: formatter.dateStyle = .short
        }
        formatter.timeStyle = style == .dateOnly ? .none : .short
        formatter.doesRelativeDateFormatting = relative
    }

    /// The Size column's text. A folder has no size until someone adds up what is in it, so it shows "--".
    public func size(of item: FileItem) -> String {
        guard let size = item.size else { return Self.missing }
        return size == 0 ? emptySize : sizes.string(fromByteCount: size)
    }

    /// The Kind column's text.
    public func kind(of item: FileItem) -> String {
        guard let kind = item.kind, !kind.isEmpty else { return Self.missing }
        return kind
    }

    /// The Tags column's text.
    public func tags(of item: FileItem) -> String {
        item.tags.isEmpty ? Self.missing : item.tags.joined(separator: ", ")
    }
}
