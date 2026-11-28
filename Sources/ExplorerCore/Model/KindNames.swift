import Foundation

/// Finder's shorter names for kinds of files.
///
/// In a list whose Kind column is too narrow for "PDF document", Finder writes "PDF"; for "MPEG-4 movie",
/// "Movie"; for "Keynote Presentation", "Keynote" (seen in a Kind column 115 points wide, on 2026-11-25). The words come from a table of Finder's own: for each kind a row of names
/// from the longest to the shortest (`KIND_FORMATTER_<kind>_<form>` in Finder 27.0's
/// `LocalizableMerged.strings`, copied here in its order). Finder shows the longest name of the row that
/// fits, starting from the name the system gives the file: a name is only ever made shorter. A kind that
/// is in no row is written as it is (and cut by the text field when it does not fit).
public enum KindNames {
    /// Finder's rows, each from the longest name to the shortest.
    public static let rows: [[String]] = [
        ["Graphics Interchange Format (GIF)", "Graphics Interchange Format", "GIF Image", "GIF"],
        ["JPEG image", "JPEG"],
        ["TIFF image", "TIFF"],
        ["Portable Network Graphics image", "PNG image", "PNG"],
        ["Plain Text Document", "Plain Text", "Text"],
        ["Rich Text Document", "RTF Document", "RTF"],
        ["Rich Text Document with Attachments", "RTF Document with Attachments", "RTF with Attachments", "RTFD"],
        ["Portable Document Format (PDF)", "Portable Document Format", "PDF Document", "PDF"],
        ["HTML document", "HTML"],
        ["ZIP archive", "ZIP"],
        ["QuickTime movie", "QT movie", "Movie"],
        ["Keynote Presentation", "Keynote"],
        ["Keynote Document", "Keynote"],
        ["Numbers Spreadsheet", "Numbers"],
        ["Numbers Document", "Numbers"],
        ["Pages Publication", "Pages"],
        ["Pages Document", "Pages"],
        ["Web internet location", "Internet location", "URL"],
        ["Internet location", "URL"],
        ["App Library", "Library"],
        ["Application", "App"],
        ["Office Open XML word processing document", "Office word processing document", "Word document", "Word"],
        ["Microsoft Word Open XML word processing document", "Microsoft word processing document", "Word document", "Word"],
        ["Microsoft Word 97 - 2004 document", "Microsoft Word document", "Word document", "Word"],
        ["Office Open XML spreadsheet", "Office spreadsheet", "Spreadsheet"],
        ["Apple MPEG-4 movie", "MPEG-4 movie", "Movie"],
        ["Startup Volume", "Startup"],
        ["Local Volume", "Local"],
        ["Removable Volume", "Removable"],
        ["Remote Volume", "Remote"],
        ["Objective-C Source", "Objective-C", "ObjC"],
        ["Objective-C++ Source", "Objective-C++", "ObjC++"],
        ["Document", "Doc"],
        ["TextEdit Document", "TextEdit"],
        ["High Efficiency Image File Format", "High Efficiency Image", "HEIF Image", "HEIF"],
        ["Electronic Publication (EPUB)", "EPUB"],
    ]

    /// Where each name stands: by the name without regard to case (the system writes "PDF document", the
    /// table "PDF Document"), the first row it is in and its place there.
    private static let places: [String: (row: Int, form: Int)] = {
        var places: [String: (row: Int, form: Int)] = [:]
        for (row, names) in rows.enumerated() {
            for (form, name) in names.enumerated() where places[name.lowercased()] == nil {
                places[name.lowercased()] = (row, form)
            }
        }
        return places
    }()

    /// The names Finder may write instead of `kind`, from the longest to the shortest: the ones after it in
    /// its row. Empty for a kind that is in no row, and for a name that is its row's shortest.
    public static func shorterForms(of kind: String) -> [String] {
        guard let place = places[kind.lowercased()] else { return [] }
        return Array(rows[place.row][(place.form + 1)...])
    }

    /// What to write for `kind` where `fits` says how much there is room for: the kind itself when it
    /// fits, else the longest of its shorter names that does, else the shortest there is.
    public static func fitting(_ kind: String, fits: (String) -> Bool) -> String {
        if fits(kind) { return kind }
        let shorter = shorterForms(of: kind)
        return shorter.first(where: fits) ?? shorter.last ?? kind
    }
}
