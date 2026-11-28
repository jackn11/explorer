import AppKit
import CoreServices
import ExplorerCore

/// Move to Trash through Finder: one `delete` event for the whole selection, so that Finder itself moves
/// the items and notes where each one was (its Put Back, in Finder and in Explorer, `TrashRecords`).
/// An experiment found that only this way records Put Back for every item.
///
/// The first time, macOS asks the user whether Explorer may control Finder. When it may not (or Finder cannot
/// be reached), `trash` answers nil and the caller moves the items with the system's own call instead;
/// Explorer's journal then remembers where they were.
///
/// Nothing here runs outside the installed app: no test, and no command-line tool, sends Finder anything.
nonisolated enum FinderTrash {
    static let finder = "com.apple.finder"

    enum Permission: Equatable {
        case allowed
        case wouldAsk
        case denied
        case finderNotRunning
        case other(OSStatus)
    }

    /// Whether Explorer may send Finder events; with `asking`, macOS asks the user when they have not been
    /// asked yet. Blocks: call it off the main thread.
    static func permission(asking: Bool) -> Permission {
        let target = NSAppleEventDescriptor(bundleIdentifier: finder)
        guard let description = target.aeDesc else { return .other(-1) }
        let status = AEDeterminePermissionToAutomateTarget(description, AEEventClass(typeWildCard), AEEventID(typeWildCard), asking)
        switch status {
        case noErr: return .allowed
        case OSStatus(errAEEventWouldRequireUserConsent): return .wouldAsk
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(procNotFound): return .finderNotRunning
        default: return .other(status)
        }
    }

    /// Finder's `delete` event (class `core`, id `delo`) with the items as a list of file URLs.
    static func deleteEvent(for urls: [URL]) -> NSAppleEventDescriptor {
        let target = NSAppleEventDescriptor(bundleIdentifier: finder)
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kAECoreSuite), eventID: AEEventID(kAEDelete),
                                           targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        let list = NSAppleEventDescriptor.list()
        for (index, url) in urls.enumerated() {
            list.insert(NSAppleEventDescriptor(fileURL: url), at: index + 1)
        }
        event.setParam(list, forKeyword: AEKeyword(keyDirectObject))
        return event
    }

    /// Moves items to the Trash through Finder and says, item by item, where each one is now. Nil when
    /// Finder could not be asked at all (not the app, not allowed, not running, or the event failed before
    /// anything went): the caller then moves them itself. Blocks: call it off the main thread.
    static func trash(_ urls: [URL]) -> [Result<URL, FileChangeError>]? {
        // Only the installed app ever sends Finder anything.
        guard Bundle.main.bundleIdentifier == ExplorerInfo.bundleIdentifier, !urls.isEmpty else { return nil }
        var permission = permission(asking: false)
        if permission == .wouldAsk { permission = self.permission(asking: true) }
        guard permission == .allowed else {
            Log.app.info("Finder was not asked to move items to the Trash: \(String(describing: permission), privacy: .public)")
            return nil
        }
        // Each item is found again afterwards by a bookmark, which follows it into the Trash.
        let bookmarks = urls.map { try? $0.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) }
        do {
            _ = try deleteEvent(for: urls).sendEvent(options: [.waitForReply, .neverInteract], timeout: 120)
            // Finder answers once it has moved the items. Should the last of them still be on its way, it
            // gets a moment (two seconds at most) before it is taken for an item that did not go.
            var waited = 0
            while waited < 20, urls.contains(where: { FileChanges.exists($0) }) {
                usleep(100_000)
                waited += 1
            }
        } catch {
            Log.app.error("Finder's delete event failed: \((error as NSError).code, privacy: .public)")
            // Nothing went: the caller moves them itself.
            if urls.allSatisfy({ FileChanges.exists($0) }) { return nil }
        }
        let outcomes = zip(urls, bookmarks).map { relocated($0, $1) }
        let went = outcomes.filter { if case .success = $0 { return true } else { return false } }.count
        Log.app.info("Finder moved \(went, privacy: .public) of \(urls.count, privacy: .public) items to the Trash")
        return outcomes
    }

    /// Where an item went: in a Trash, found by its bookmark; still where it was, or somewhere else, it
    /// did not go.
    static func relocated(_ url: URL, _ bookmark: Data?) -> Result<URL, FileChangeError> {
        if FileChanges.exists(url) { return .failure(.notPermitted(url)) }
        guard let bookmark else { return .failure(.notFound(url)) }
        var stale = false
        guard let found = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil,
                                   bookmarkDataIsStale: &stale),
              Paths.isInTrash(found.path) else { return .failure(.notFound(url)) }
        return .success(found)
    }
}
