import AppKit
import ExplorerCore
import ExplorerSystem
import UniformTypeIdentifiers

// The factory for a window's parts, as `AppServices.live()` uses it. Gallery view is not built yet.

/// The real parts of a window: Finder's sidebar, the column, list and icon views, the preview and Quick
/// Look. Gallery view is not built yet; a window asked for it shows the list view.
final class LiveComponents: BrowserComponentFactory {
    private let sidebarContent: any SidebarContentProviding
    private let volumes: VolumeMonitor
    /// The home folder the sidebar knows the standard folders by (another one for pictures over made-up files).
    private let home: URL

    init(sidebarContent: any SidebarContentProviding, volumes: VolumeMonitor,
         home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.sidebarContent = sidebarContent
        self.volumes = volumes
        self.home = home
    }

    func makeContentView(_ style: ViewStyle, services: AppServices) -> any BrowserContentView {
        switch style {
        case .column: return ColumnStripViewController(services: services)
        case .icon: return IconViewController(services: services)
        case .list: return ListViewController(services: services)
        case .gallery: return GalleryViewController(services: services)
        }
    }

    func makeSidebar(services: AppServices) -> any SidebarComponent {
        SidebarViewController(content: sidebarContent, volumes: volumes, disks: DiskGrouping(), services: services, home: home)
    }

    func makePreview(services: AppServices) -> any PreviewComponent {
        PreviewViewController(services: services)
    }

    func makeQuickLook(for source: any QuickLookSource, services: AppServices) -> any QuickLookComponent {
        QuickLookCoordinator(source: source, services: services)
    }
}
