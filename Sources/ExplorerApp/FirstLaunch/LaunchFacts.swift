import AppKit
import ExplorerCore
import ExplorerSystem

/// A few facts about what the app could read, written to the log at each launch, so that a problem on a Mac
/// (a list of Finder's that stopped answering, a permission that is missing) can be seen from the log alone
/// (`scripts/mac-logs.sh`). Counts and yes or no only: never a name or a path.
enum LaunchFacts {
    /// The facts about the sidebar: how many rows each of Finder's lists gave.
    struct Sidebar: Equatable {
        var favorites = 0
        var locations = 0
        var tags = 0
        var allTags = 0
        var volumes = 0

        init(snapshot: SidebarSnapshot, allTags: Int, volumes: Int) {
            for section in snapshot.sections {
                switch section.kind {
                case .top: break
                case .favorites: favorites = section.items.count
                case .locations: locations = section.items.count
                case .tags: tags = section.items.count
                }
            }
            self.allTags = allTags
            self.volumes = volumes
        }

        /// The line for the log.
        var line: String {
            "sidebar read; favorites: \(favorites), locations: \(locations), tags shown: \(tags), tags in all: \(allTags), volumes: \(volumes)"
        }
    }

    /// Writes the sidebar's facts once, when Finder's lists have been read for the first time. `keeper`
    /// keeps the observation alive (the app's services do).
    static func recordSidebar(_ content: any SidebarContentProviding, volumes: @escaping () -> Int, keeper: AnyObject,
                              write: @escaping (String) -> Void = { line in Log.system.info("\(line, privacy: .public)") }) {
        var written = false
        let record = { [weak content] in
            guard !written, let content, !content.snapshot.sections.isEmpty else { return }
            written = true
            write(Sidebar(snapshot: content.snapshot, allTags: content.allTags.count, volumes: volumes()).line)
        }
        content.observe(keeper) { record() }
        record()
    }

    /// Writes whether the folders macOS protects can be read (Full Disk Access).
    static func recordAccess(_ state: FullDiskAccess.State,
                             write: (String) -> Void = { line in Log.system.info("\(line, privacy: .public)") }) {
        write("launch; full disk access: \(String(describing: state))")
    }
}
