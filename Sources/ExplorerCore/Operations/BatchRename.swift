import Foundation

/// The new names for several items renamed at once, as Finder's "Rename N Items…" window gives them
/// ("Rename Finder Items:" Replace Text, Add Text or Format, read from Finder 27.0's `BulkRenameWindow.nib`).
///
/// Each rule changes the part of the name before its extension; the extension stays ("report.pdf" stays a
/// PDF, a folder's dots are part of its name). **Our reading** of Finder's details, to be compared with
/// names Finder gives: Replace Text matches case for case; Format puts the number right after the custom
/// text with no space between ("Vacation1"; a space typed at the end of the text comes out as typed); Name
/// and Counter is five digits ("Vacation00001"); Name and Date is the text, a space, and the date and time
/// as "2026-11-26 at 01.45.30".
public enum BatchRename {
    /// Where added text, or a number, goes.
    public enum Place: String, Sendable, CaseIterable {
        case afterName = "after name"
        case beforeName = "before name"
    }

    /// Finder's "Name Format:" choices.
    public enum Format: String, Sendable, CaseIterable {
        case nameAndIndex = "Name and Index"
        case nameAndCounter = "Name and Counter"
        case nameAndDate = "Name and Date"
    }

    public enum Rule: Equatable, Sendable {
        /// Replace Text: every "Find:" in the name becomes "Replace with:".
        case replace(find: String, with: String)
        /// Add Text: the text before or after the name.
        case add(text: String, place: Place)
        /// Format: a new name, "Custom Format:" with a number (or the date) after or before it, numbers
        /// starting at "Start numbers at:".
        case format(Format, text: String, place: Place, startAt: Int)
    }

    /// The new name of each item, in the order given (the order the items are shown in: Format numbers them
    /// so). `isFolder` says which have no extension. `date` is the moment Name and Date writes.
    public static func newNames(for names: [String], isFolder: [Bool], rule: Rule, date: Date = Date()) -> [String] {
        names.enumerated().map { index, name in
            let folder = index < isFolder.count ? isFolder[index] : false
            let ext = folder ? "" : FileNames.fileExtension(of: name)
            let stem = String(name.dropLast(ext.count))
            let newStem: String
            switch rule {
            case .replace(let find, let with):
                newStem = find.isEmpty ? stem : stem.replacingOccurrences(of: find, with: with)
            case .add(let text, let place):
                newStem = place == .afterName ? stem + text : text + stem
            case .format(let format, let text, let place, let startAt):
                let mark: String
                switch format {
                case .nameAndIndex: mark = String(startAt + index)
                case .nameAndCounter: mark = String(format: "%05d", startAt + index)
                case .nameAndDate: mark = dateText(date)
                }
                if format == .nameAndDate {
                    newStem = place == .afterName ? text + " " + mark : mark + " " + text
                } else {
                    newStem = place == .afterName ? text + mark : mark + text
                }
            }
            return newStem + ext
        }
    }

    private static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter.string(from: date)
    }

    /// Why a set of new names cannot be used, or nil when it can: a name that is empty or begins with a
    /// dot, two items given the same name, or a name another item in the folder already has. Names are
    /// compared without regard to case, as most Mac disks do.
    public enum Refusal: Equatable, Sendable {
        case empty
        /// The name holds a colon, which cannot be typed into a name (on disk it is how a "/" is written,
        /// and the item would show under another name than the one asked for), or is "." or "..".
        case notAllowed(String)
        case beginsWithDot(String)
        case sameNameTwice(String)
        case taken(String)
    }

    /// Checks the new names of items in one folder. `existing` is every name in that folder, the items'
    /// own included. A new name that any item there has now is refused, even one of the items being
    /// renamed (names shifted along a set, "Photo1" to "Photo2" while "Photo2" becomes "Photo3", would
    /// have to pass through a third name, and could not be undone one by one).
    public static func refusal(old: [String], new: [String], existing: [String]) -> Refusal? {
        let folded: (String) -> String = { $0.folding(options: [.caseInsensitive], locale: nil) }
        var seen = Set<String>()
        let taken = Set(existing.map(folded))
        for (before, after) in zip(old, new) {
            if after.trimmingCharacters(in: .whitespaces).isEmpty { return .empty }
            // (As for one name typed in place, `FileNames.refusal`. An item whose name does not change is
            // left alone, whatever its name is.)
            if after != before, after.contains(":") || after == "." || after == ".." { return .notAllowed(after) }
            if after.hasPrefix("."), !before.hasPrefix(".") { return .beginsWithDot(after) }
            let key = folded(after)
            if !seen.insert(key).inserted { return .sameNameTwice(after) }
            // (A change of case only is the item's own name.)
            if key != folded(before), taken.contains(key) { return .taken(after) }
        }
        return nil
    }
}
