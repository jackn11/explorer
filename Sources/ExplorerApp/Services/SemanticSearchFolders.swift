import Foundation

/// The folders Semantic Search reads: the ones chosen behind the "Folders…" button of a search by
/// meaning, kept in the app's store, or the usual places for documents until any are chosen.
public enum SemanticSearchFolders {
    /// Where the chosen folders are kept (their paths), in the app's store.
    public static let key = "SemanticSearchFolders"
    /// Read until other folders are chosen: the usual places for documents, in the home folder.
    public static let defaultNames = ["Documents", "Desktop", "Downloads"]

    public static func defaults(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        defaultNames.map { home.appendingPathComponent($0, isDirectory: true) }
    }

    /// The folders chosen, or the defaults when none were ever chosen.
    public static func current(in store: any KeyValueStoring, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        guard let paths = store.object(forKey: key) as? [String] else { return defaults(home: home) }
        return paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// Keeps the folders chosen and has the search read them from now on.
    public static func choose(_ folders: [URL], services: AppServices) {
        var seen = Set<String>()
        let unique = folders.map(\.standardizedFileURL).filter { seen.insert($0.path).inserted }
        services.store.set(unique.map(\.path), forKey: key)
        services.semanticSearch?.setFolders(unique)
    }
}
