import ExplorerSystem
import Foundation

/// Whether Semantic Search reads pictures and videos by what they show, as it was chosen in Settings. Until
/// it is chosen either way, the search decides: it does when the picture model is here already or the disk
/// has room to spare for it (`LiveSemanticSearch.roomForPictures`).
public enum SemanticSearchPictures {
    /// Where the choice is kept (yes or no), in the app's store; nothing there while nothing was chosen.
    public static let key = "SemanticSearchPictures"

    /// What was chosen; nil while nothing was.
    public static func chosen(in store: any KeyValueStoring) -> Bool? {
        store.object(forKey: key) as? Bool
    }

    /// Keeps the choice and has the search follow it from now on.
    public static func choose(_ wanted: Bool, services: AppServices) {
        services.store.set(wanted, forKey: key)
        services.semanticSearch?.setPictures(wanted)
    }
}
