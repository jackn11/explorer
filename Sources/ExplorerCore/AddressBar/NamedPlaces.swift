import Foundation

/// The places the address bar knows by name, typed as words: "Downloads", "Recents", "Trash", as in
/// Windows' address bar, where a place's name can be typed instead of its path. Windows' own names work
/// too: "Recycle Bin" for the Trash, "This PC" for Computer.
///
/// A name typed in the address bar is first taken as a folder inside the one shown (a folder called
/// "Downloads" there wins); only when nothing is there is it a place's name.
public enum NamedPlace: String, CaseIterable, Sendable {
    case recents, shared, desktop, documents, downloads, home, applications, utilities, library, iCloudDrive, movies, music,
         pictures, publicFolder, airDrop, network, computer, trash

    /// The name the address bar suggests: Finder's own (its sidebar and Go menu).
    public var name: String {
        switch self {
        case .recents: return "Recents"
        case .shared: return "Shared"
        case .desktop: return "Desktop"
        case .documents: return "Documents"
        case .downloads: return "Downloads"
        case .home: return "Home"
        case .applications: return "Applications"
        case .utilities: return "Utilities"
        case .library: return "Library"
        case .iCloudDrive: return "iCloud Drive"
        case .movies: return "Movies"
        case .music: return "Music"
        case .pictures: return "Pictures"
        case .publicFolder: return "Public"
        case .airDrop: return "AirDrop"
        case .network: return "Network"
        case .computer: return "Computer"
        case .trash: return "Trash"
        }
    }

    /// Other words for it.
    var otherNames: [String] {
        switch self {
        case .trash: return ["Recycle Bin", "Bin"]
        case .computer: return ["This PC", "My Computer"]
        case .iCloudDrive: return ["iCloud"]
        case .recents: return ["Recent", "Quick Access"]
        case .home: return ["~"]
        default: return []
        }
    }

    /// True for the places that are a folder of the home folder (the others are opened as places).
    public var homeFolderName: String? {
        switch self {
        case .desktop: return "Desktop"
        case .documents: return "Documents"
        case .downloads: return "Downloads"
        case .movies: return "Movies"
        case .music: return "Music"
        case .pictures: return "Pictures"
        case .publicFolder: return "Public"
        case .library: return "Library"
        default: return nil
        }
    }

    /// Lower case, without spaces: "icloud drive" and "iCloudDrive" are the same name.
    private static func folded(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: " ", with: "")
    }

    /// The place `typed` names, ignoring case and spaces ("downloads", "recycle bin"); nil for anything
    /// else, or for text with a "/" in it.
    public static func named(_ typed: String) -> NamedPlace? {
        let key = folded(typed)
        guard !key.isEmpty, !typed.contains("/") else { return nil }
        return allCases.first { place in ([place.name] + place.otherNames).contains { folded($0) == key } }
    }

    /// The places whose name, or another word for them, starts with `typed`, in this order (Recents first,
    /// then the folders, then the rest). Nothing for empty text or text with a "/" in it.
    public static func matching(_ typed: String) -> [NamedPlace] {
        let key = folded(typed)
        guard !key.isEmpty, !typed.contains("/"), !typed.hasPrefix("~") else { return [] }
        return allCases.filter { place in ([place.name] + place.otherNames).contains { folded($0).hasPrefix(key) } }
    }
}
