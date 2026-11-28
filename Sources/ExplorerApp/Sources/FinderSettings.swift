import ExplorerCore
import ExplorerSystem
import Foundation

/// How Explorer's browsing settings are filled from Finder's.
///
/// Two kinds of settings:
/// - What Explorer lets the user change in its own windows (the view, the bars, the pane widths, hidden
///   files) is copied from Finder once, at first use, and is Explorer's own from then on.
/// - What only Finder has a setting for (text sizes, the icon size and grid spacing of icon view, the
///   width of new columns, the preview column, folders on top, folders in tabs, the new-window target,
///   relative dates) is followed: read again at every launch and whenever Explorer becomes the active app.
/// Finder's settings are never written.
nonisolated extension BrowserSettings {
    /// The settings Explorer starts with the first time it runs: everything as Finder has it.
    public init(finder: FinderPreferences) {
        self.init()
        viewStyle = finder.preferredViewStyle
        showsSidebar = finder.showsSidebar
        showsPathBar = finder.showsPathBar
        showsStatusBar = finder.showsStatusBar
        showsPreviewPane = finder.showsPreviewPane
        previewShowsMore = finder.previewShowsMore
        if let width = finder.sidebarWidth, width.isFinite, width > 0 { sidebarWidth = CGFloat(width) }
        if finder.previewPaneWidth.isFinite, finder.previewPaneWidth > 0 { previewPaneWidth = CGFloat(finder.previewPaneWidth) }
        if finder.galleryPreviewPaneWidth.isFinite, finder.galleryPreviewPaneWidth > 0 {
            galleryPreviewWidth = CGFloat(finder.galleryPreviewPaneWidth)
        }
        galleryShowsPreview = finder.galleryView.showsPreviewColumn
        follow(finder)
    }

    /// Brings the followed settings in line with Finder's. Everything else is left as it is.
    public mutating func follow(_ finder: FinderPreferences) {
        let previous = self
        func size(_ value: Double, else fallback: CGFloat) -> CGFloat {
            value.isFinite && value >= 9 && value <= 64 ? CGFloat(value) : fallback
        }
        columnTextSize = size(finder.columnView.fontSize, else: columnTextSize)
        listTextSize = size(finder.listView.displayTextSize, else: listTextSize)
        iconTextSize = size(finder.iconView.displayTextSize, else: iconTextSize)
        if finder.iconView.iconSize.isFinite, finder.iconView.iconSize >= 16, finder.iconView.iconSize <= 512 {
            iconViewIconSize = CGFloat(finder.iconView.iconSize)
        }
        if finder.iconView.gridSpacing.isFinite, finder.iconView.gridSpacing >= 1, finder.iconView.gridSpacing <= 200 {
            iconGridSpacing = CGFloat(finder.iconView.gridSpacing)
        }
        if finder.galleryView.iconSize.isFinite, finder.galleryView.iconSize >= 16, finder.galleryView.iconSize <= 256 {
            galleryThumbnailSize = CGFloat(finder.galleryView.iconSize)
        }
        galleryShowsThumbnails = finder.galleryView.showsIconPreview
        defer { keepOwn(from: previous) }
        if finder.columnView.columnWidth.isFinite, finder.columnView.columnWidth >= 100 {
            columnWidth = CGFloat(finder.columnView.columnWidth)
        }
        columnShowsPreview = finder.columnView.showsPreviewColumn
        columnShowsThumbnails = finder.columnView.showsIconThumbnails
        listShowsThumbnails = finder.listView.showsIconPreview
        iconShowsThumbnails = finder.iconView.showsIconPreview
        iconLabelOnBottom = finder.iconView.labelOnBottom
        iconShowsItemInfo = finder.iconView.showsItemInfo
        warnsBeforeChangingExtension = finder.warnsBeforeChangingExtension
        warnsBeforeEmptyingTrash = finder.warnsBeforeEmptyingTrash
        warnsBeforeRemovingFromICloudDrive = finder.warnsBeforeRemovingFromICloudDrive
        usesRelativeDates = finder.listView.usesRelativeDates
        listCalculatesAllSizes = finder.listView.calculatesAllSizes
        keepsFoldersOnTop = finder.keepsFoldersOnTop
        opensFoldersInTabs = finder.opensFoldersInTabs
        newWindowTarget = finder.newWindowTarget
        favoriteTagNames = finder.favoriteTagNames.isEmpty ? Self.colourTagNames : finder.favoriteTagNames
    }

    /// The settings changed in Explorer's View Options keep Explorer's values (`ownSettings`).
    private mutating func keepOwn(from previous: BrowserSettings) {
        let sizes: [(String, WritableKeyPath<BrowserSettings, CGFloat>)] = [
            ("columnTextSize", \.columnTextSize), ("listTextSize", \.listTextSize), ("iconTextSize", \.iconTextSize),
            ("iconViewIconSize", \.iconViewIconSize), ("iconGridSpacing", \.iconGridSpacing),
            ("galleryThumbnailSize", \.galleryThumbnailSize),
        ]
        for (name, path) in sizes where ownSettings.contains(name) { self[keyPath: path] = previous[keyPath: path] }
        let flags: [(String, WritableKeyPath<BrowserSettings, Bool>)] = [
            ("columnShowsPreview", \.columnShowsPreview), ("columnShowsThumbnails", \.columnShowsThumbnails),
            ("listShowsThumbnails", \.listShowsThumbnails), ("iconShowsThumbnails", \.iconShowsThumbnails),
            ("usesRelativeDates", \.usesRelativeDates), ("listCalculatesAllSizes", \.listCalculatesAllSizes),
            ("iconLabelOnBottom", \.iconLabelOnBottom), ("iconShowsItemInfo", \.iconShowsItemInfo),
            ("galleryShowsThumbnails", \.galleryShowsThumbnails), ("galleryShowsPreview", \.galleryShowsPreview),
        ]
        for (name, path) in flags where ownSettings.contains(name) { self[keyPath: path] = previous[keyPath: path] }
    }
}
