import CoreServices
import Foundation

/// The dates files were last opened. Only Spotlight records them (`kMDItemLastUsedDate`); the file system
/// does not. Finder's Date Last Opened column and sort show these.
public enum LastOpenedDates {
    /// The dates for a batch of files, as Spotlight has them. A file it has no date for (never opened, or
    /// on a volume it does not index) is left out. One lookup per file in Spotlight's store: call it off
    /// the main thread.
    public static func read(_ urls: [URL]) -> [URL: Date] {
        var dates: [URL: Date] = [:]
        for url in urls {
            guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL),
                  let date = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date else { continue }
            dates[url] = date
        }
        return dates
    }

    /// `read`, run on a background thread.
    @concurrent public static func load(_ urls: [URL]) async -> [URL: Date] {
        read(urls)
    }
}
