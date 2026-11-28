import Foundation

/// Something that produces the items of one `Location` and keeps them current: a folder being read and
/// watched, a live Spotlight query, the list of volumes.
///
/// Contract:
///  - `start` may be called once. Events arrive on the main actor, in order.
///  - The first event is `.reset`. Then `.added` batches as the listing is read (large folders arrive in
///    several batches, so the view can paint before the read ends), then `.finishedInitialLoad`.
///  - After that, `.added`, `.removed` and `.updated` report changes as they happen on disk.
///  - `.failed` ends the listing (the folder is gone, or may not be read); `.reset` may follow if it
///    becomes readable again.
///  - `.relocated` says the folder being listed was renamed or moved and where it is now. Every item
///    delivered before has a new URL as well, so `.reset` and a fresh listing from the new place follow.
///  - `stop` ends delivery immediately: no event arrives after it returns.
///  - All disk access happens off the main thread.
public protocol ItemSource: AnyObject, Sendable {
    @MainActor func start(_ handler: @escaping @MainActor (ItemSourceEvent) -> Void)
    @MainActor func stop()
}

public enum ItemSourceEvent: Sendable {
    /// Forget everything delivered so far; a fresh listing follows.
    case reset
    case added([FileItem])
    /// Items that are gone (deleted, moved away or renamed; a rename is a removal plus an addition).
    case removed([URL])
    /// Items whose attributes changed; each has the URL of an item delivered before.
    case updated([FileItem])
    case finishedInitialLoad
    case failed(ListingFailure)
    /// The folder being listed was renamed or moved (also into the Trash) and is now at this URL. A window
    /// uses this to follow its folder, as Finder does. `.reset` and a fresh listing follow.
    case relocated(URL)
}

/// Why a location could not be listed.
public enum ListingFailure: Error, Sendable, Equatable {
    case notFound(URL)
    case notAFolder(URL)
    /// The system refused (missing privacy permission such as Full Disk Access, or file permissions).
    case noPermission(URL)
    /// Anything else, with the system's own description.
    case other(String)
}
