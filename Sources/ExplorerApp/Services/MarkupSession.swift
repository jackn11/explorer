import AppKit
import ExplorerCore
import UniformTypeIdentifiers

/// One use of the system's Markup editor (the one behind Finder's "Markup" button) on a file.
///
/// The editor is a system extension that any app can ask for by name through the sharing services; it
/// comes up over the window the file is shown in. When the user is done, the editor hands back the marked
/// file, and it is put in the place of the one it was made from, in one step and only when it is the same
/// kind of file: a picture stays that kind of picture, a PDF a PDF. Anything else is left alone.
@MainActor final class MarkupSession: NSObject, NSSharingServiceDelegate {
    /// The editor's name among the sharing services. (It has no constant in the system's headers; it is
    /// the identifier of the Markup extension.)
    static let serviceName = NSSharingService.Name("com.apple.MarkupUI.Markup")

    /// The sessions under way: a sharing service does not keep its delegate.
    private static var open: Set<MarkupSession> = []

    private let url: URL
    private weak var window: NSWindow?
    private var service: NSSharingService?

    private init(url: URL, window: NSWindow?) {
        self.url = url
        self.window = window
    }

    /// Opens the editor for `url` over `window`. False when the editor is not there or cannot take the file.
    static func begin(_ url: URL, over window: NSWindow?) -> Bool {
        guard let service = NSSharingService(named: serviceName), service.canPerform(withItems: [url]) else {
            Log.app.error("markup: the editor cannot take the file")
            return false
        }
        let session = MarkupSession(url: url, window: window)
        session.service = service
        service.delegate = session
        open.insert(session)
        service.perform(withItems: [url])
        return true
    }

    private func end() {
        service?.delegate = nil
        service = nil
        Self.open.remove(self)
    }

    // MARK: NSSharingServiceDelegate

    func sharingService(_ sharingService: NSSharingService, sourceWindowForShareItems items: [Any],
                        sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>) -> NSWindow? {
        window
    }

    func sharingService(_ sharingService: NSSharingService, sourceFrameOnScreenForShareItem item: Any) -> NSRect {
        window?.frame ?? .zero
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        Log.app.info("markup: done, \(items.count, privacy: .public) item(s) back: \(items.map { String(describing: type(of: $0)) }.joined(separator: ","), privacy: .public)")
        let original = url
        for item in items {
            if let marked = item as? URL {
                // The file itself: the editor wrote into it. Another file: it takes the original's place.
                if marked.standardizedFileURL != original.standardizedFileURL {
                    Task { await Self.put(marked, inPlaceOf: original) }
                }
            } else if let provider = item as? NSItemProvider {
                let wanted = Self.contentType(of: original)
                guard let type = provider.registeredTypeIdentifiers.first(where: { identifier in
                    guard let offered = UTType(identifier), let wanted else { return false }
                    return offered == wanted || offered.conforms(to: wanted)
                }) else {
                    Log.app.error("markup: nothing of the file's kind came back (\(provider.registeredTypeIdentifiers.joined(separator: ","), privacy: .public))")
                    continue
                }
                _ = provider.loadFileRepresentation(forTypeIdentifier: type) { @Sendable file, _ in
                    guard let file else { return }
                    // The file is the provider's until this returns: it is copied beside the original first.
                    let aside = original.deletingLastPathComponent().appendingPathComponent(".explorer-\(UUID().uuidString.prefix(8)).partial")
                    guard (try? FileManager.default.copyItem(at: file, to: aside)) != nil else { return }
                    Task { await Self.put(aside, inPlaceOf: original, removing: true) }
                }
            }
        }
        end()
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
        // (Cancel comes this way too.)
        Log.app.info("markup: ended without a file (\((error as NSError).code, privacy: .public))")
        end()
    }

    // MARK: Putting the marked file in place

    private nonisolated static func contentType(of url: URL) -> UTType? {
        (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
    }

    /// `marked` takes the place of `original` when it is a file of the same kind; otherwise nothing changes.
    private nonisolated static func put(_ marked: URL, inPlaceOf original: URL, removing: Bool = false) async {
        await Task.detached {
            defer { if removing { try? FileManager.default.removeItem(at: marked) } }
            guard let wanted = contentType(of: original), let made = Self.kind(ofFileAt: marked, named: original), made == wanted || made.conforms(to: wanted) else {
                Log.app.error("markup: what came back is not the file's kind; the file was left as it was")
                return
            }
            var coordinationError: NSError?
            var replaced = false
            NSFileCoordinator().coordinate(writingItemAt: original, options: [], error: &coordinationError) { target in
                // A copy takes the place, so that what came back stays whose it was.
                let aside = target.deletingLastPathComponent().appendingPathComponent(".explorer-\(UUID().uuidString.prefix(8)).partial")
                guard (try? FileManager.default.copyItem(at: marked, to: aside)) != nil else { return }
                replaced = (try? FileManager.default.replaceItemAt(target, withItemAt: aside)) != nil
                if !replaced { try? FileManager.default.removeItem(at: aside) }
            }
            Log.app.info("markup: the marked file \(replaced ? "took the file's place" : "could not be put in place", privacy: .public)")
        }.value
    }

    /// What kind of file `url` holds, judged by its contents where its name says nothing (a file handed
    /// back under a made-up name): a PDF starts with "%PDF", a picture is one the system can read.
    private nonisolated static func kind(ofFileAt url: URL, named original: URL) -> UTType? {
        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            if let start = try? handle.read(upToCount: 5), String(decoding: start, as: UTF8.self).hasPrefix("%PDF") { return .pdf }
        }
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil), let type = CGImageSourceGetType(source), CGImageSourceGetCount(source) > 0 {
            return UTType(type as String)
        }
        return nil
    }
}
