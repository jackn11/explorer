import ExplorerCore
import Foundation
import Testing
@testable import ExplorerSystem

@Suite struct FinderPreferencesTests {
    private func finder(_ values: [String: Any]) -> FinderPreferences {
        FinderPreferences(finder: values, global: [:])
    }

    // MARK: Defaults

    @Test func unsetKeysTakeFindersDefaults() {
        let p = FinderPreferences(finder: [:], global: [:])
        #expect(p.preferredViewStyle == .icon)
        #expect(p.showsPathBar == false)
        #expect(p.showsStatusBar == false)
        #expect(p.showsSidebar == true)
        #expect(p.showsPreviewPane == false)
        #expect(p.previewShowsMore == false)
        #expect(p.sidebarWidth == nil)
        #expect(p.previewPaneWidth == 250)
        #expect(p.newWindowTarget == .recents)
        #expect(p.opensFoldersInTabs == true)
        #expect(p.keepsFoldersOnTop == false)
        #expect(p.showsAllExtensions == false)
        #expect(p.warnsBeforeChangingExtension == true)
        #expect(p.warnsBeforeEmptyingTrash == true)
        #expect(p.warnsBeforeRemovingFromICloudDrive == true)
        #expect(p.defaultSearchScope == .thisMac)
        #expect(p.lastSearchScope == .currentFolder)
        #expect(p.initialSearchScope == .thisMac)
        #expect(p.groupBy == .ungrouped)
        #expect(p.groupByWhenEnabled == .name)
        #expect(p.listView == ListViewOptions())
        #expect(p.columnView == ColumnViewOptions())
        #expect(p.iconView == IconViewOptions())
        #expect(p.galleryView == GalleryViewOptions())
        #expect(p.favoriteTagNames.isEmpty)
        #expect(p.springLoading == SpringLoading(isEnabled: true, delay: 0.668))
        #expect(p.sidebarIconSize == .medium)
        #expect(p.listSortOrder == SortRule(key: .name, ascending: true, foldersFirst: false))
    }

    @Test func defaultViewOptionsAreFinders() {
        let list = ListViewOptions()
        #expect(list.columns.map(\.identifier) == ["name", "dateModified", "dateCreated", "size", "kind", "label", "version",
                                                    "comments", "dateLastOpened", "shareOwner", "shareLastEditor"])
        #expect(list.columns.filter(\.isVisible).map(\.identifier) == ["name", "dateModified", "size", "kind"])
        #expect(list.columns.map(\.width) == [300, 181, 181, 97, 115, 100, 75, 300, 200, 200, 200])
        #expect(list.columns.filter { !$0.ascending }.map(\.identifier)
            == ["dateModified", "dateCreated", "size", "dateLastOpened", "shareOwner", "shareLastEditor"])
        #expect(list.sortColumn == "name")
        #expect(list.textSize == 13)
        #expect(list.accessibilityTextSize == nil)
        #expect(list.displayTextSize == 13)
        #expect(list.iconSize == 16)
        #expect(list.usesRelativeDates)
        #expect(!list.calculatesAllSizes)
        #expect(list.showsIconPreview)

        let column = ColumnViewOptions()
        #expect(column.fontSize == 13)
        #expect(column.columnWidth == 245)
        #expect(column.showsIcons && column.showsIconThumbnails && column.showsPreviewColumn && column.showsFolderArrow)

        let icon = IconViewOptions()
        #expect(icon.iconSize == 64)
        #expect(icon.gridSpacing == 54)
        #expect(icon.textSize == 12)
        #expect(icon.displayTextSize == 12)
        #expect(icon.labelOnBottom)
        #expect(!icon.showsItemInfo)
        #expect(icon.showsIconPreview)
        #expect(icon.arrangeBy == .freePlacement)

        let gallery = GalleryViewOptions()
        #expect(gallery.iconSize == 48)
        #expect(gallery.showsIconPreview)
        #expect(gallery.arrangeBy == .sorted(.name))
    }

    // MARK: Windows

    @Test func viewStyleCodes() {
        #expect(finder(["FXPreferredViewStyle": "icnv"]).preferredViewStyle == .icon)
        #expect(finder(["FXPreferredViewStyle": "Nlsv"]).preferredViewStyle == .list)
        #expect(finder(["FXPreferredViewStyle": "clmv"]).preferredViewStyle == .column)
        #expect(finder(["FXPreferredViewStyle": "glyv"]).preferredViewStyle == .gallery)
        // The same code stored as the number its four bytes spell ('Nlsv').
        #expect(finder(["FXPreferredViewStyle": 0x4E6C_7376]).preferredViewStyle == .list)
        // Codes Finder does not know, and values of the wrong shape, show as icons.
        #expect(finder(["FXPreferredViewStyle": "Flwv"]).preferredViewStyle == .icon)
        #expect(finder(["FXPreferredViewStyle": "columns"]).preferredViewStyle == .icon)
        #expect(finder(["FXPreferredViewStyle": 7]).preferredViewStyle == .icon)
        #expect(finder(["FXPreferredViewStyle": true]).preferredViewStyle == .icon)
        #expect(finder(["FXPreferredViewStyle": ["clmv"]]).preferredViewStyle == .icon)
    }

    @Test func barsAndPanes() {
        let p = finder(["ShowPathbar": true, "ShowStatusBar": 1, "ShowSidebar": false, "ShowPreviewPane": "YES",
                        "SidebarWidth2": 159.0, "PreviewPaneWidth": 312, "PreviewPaneInfoExpanded": 1])
        #expect(p.previewShowsMore)
        #expect(p.showsPathBar)
        #expect(p.showsStatusBar)
        #expect(!p.showsSidebar)
        #expect(p.showsPreviewPane)
        #expect(p.sidebarWidth == 159)
        #expect(p.previewPaneWidth == 312)
    }

    @Test func booleansReadAsCoreFoundationReadsThem() {
        #expect(finder(["ShowPathbar": "true"]).showsPathBar)
        #expect(finder(["ShowPathbar": "Yes"]).showsPathBar)
        #expect(finder(["ShowPathbar": "1"]).showsPathBar)
        #expect(finder(["ShowPathbar": 2]).showsPathBar)
        #expect(!finder(["ShowSidebar": "no"]).showsSidebar)
        #expect(!finder(["ShowSidebar": "FALSE"]).showsSidebar)
        #expect(!finder(["ShowSidebar": 0]).showsSidebar)
        // Not a truth value: the default applies (off for the path bar, on for the sidebar).
        #expect(!finder(["ShowPathbar": "maybe"]).showsPathBar)
        #expect(!finder(["ShowPathbar": ["x"]]).showsPathBar)
        #expect(finder(["ShowSidebar": ["a": 1]]).showsSidebar)
        #expect(finder(["ShowSidebar": Data()]).showsSidebar)
    }

    @Test func malformedWidthsCountAsUnset() {
        #expect(finder(["SidebarWidth2": -1]).sidebarWidth == nil)
        #expect(finder(["SidebarWidth2": 0]).sidebarWidth == nil)
        #expect(finder(["SidebarWidth2": "wide"]).sidebarWidth == nil)
        #expect(finder(["SidebarWidth2": true]).sidebarWidth == nil)
        #expect(finder(["SidebarWidth2": Double.nan]).sidebarWidth == nil)
        #expect(finder(["SidebarWidth2": "201.5"]).sidebarWidth == 201.5)
        #expect(finder(["PreviewPaneWidth": -5]).previewPaneWidth == 250)
        #expect(finder(["PreviewPaneWidth": "x"]).previewPaneWidth == 250)
    }

    @Test func newWindowTargets() {
        #expect(finder(["NewWindowTarget": "PfAF"]).newWindowTarget == .recents)
        #expect(finder(["NewWindowTarget": "PfCm"]).newWindowTarget == .computer)
        #expect(finder(["NewWindowTarget": "PfHm"]).newWindowTarget == .home)
        #expect(finder(["NewWindowTarget": "PfDe"]).newWindowTarget == .desktop)
        #expect(finder(["NewWindowTarget": "PfDo"]).newWindowTarget == .documents)
        #expect(finder(["NewWindowTarget": "PfID"]).newWindowTarget == .iCloudDrive)
        // A built-in place ignores a stored location.
        #expect(finder(["NewWindowTarget": "PfHm", "NewWindowTargetPath": "file:///tmp/"]).newWindowTarget == .home)
    }

    /// The path of the folder a setting leads to, or nil when it leads to one of the built-in places.
    private func folderPath(_ values: [String: Any]) -> String? {
        guard case .folder(let url) = finder(values).newWindowTarget, url.isFileURL else { return nil }
        return url.path
    }

    @Test func newWindowTargetLocations() {
        // "Other…": a file URL, percent-encoded as Finder stores it.
        #expect(folderPath(["NewWindowTarget": "PfLo", "NewWindowTargetPath": "file:///Volumes/Work/My%20Project/"]) == "/Volumes/Work/My Project")
        // The startup disk.
        #expect(folderPath(["NewWindowTarget": "PfVo", "NewWindowTargetPath": "file:///"]) == "/")
        // A plain path is understood as well.
        #expect(folderPath(["NewWindowTarget": "PfLo", "NewWindowTargetPath": "/Volumes/Work"]) == "/Volumes/Work")
        // A code Finder handles some other way, with a location: the location.
        #expect(folderPath(["NewWindowTarget": "PfIP", "NewWindowTargetPath": "file:///Volumes/Work/"]) == "/Volumes/Work")
    }

    @Test func newWindowTargetFallsBackAsFinderDoes() {
        // No usable location: the home folder, Finder's own fallback.
        #expect(finder(["NewWindowTarget": "PfLo"]).newWindowTarget == .home)
        #expect(finder(["NewWindowTarget": "PfLo", "NewWindowTargetPath": ""]).newWindowTarget == .home)
        #expect(finder(["NewWindowTarget": "PfLo", "NewWindowTargetPath": "https://example.com/"]).newWindowTarget == .home)
        #expect(finder(["NewWindowTarget": "PfLo", "NewWindowTargetPath": 12]).newWindowTarget == .home)
        #expect(finder(["NewWindowTarget": "Pf??"]).newWindowTarget == .home)
        // Not a code at all: as if unset, which is Recents.
        #expect(finder(["NewWindowTarget": "elsewhere"]).newWindowTarget == .recents)
        #expect(finder(["NewWindowTarget": 3]).newWindowTarget == .recents)
        #expect(finder(["NewWindowTarget": ["PfHm"]]).newWindowTarget == .recents)
        #expect(finder(["NewWindowTargetPath": "file:///tmp/"]).newWindowTarget == .recents)
    }

    @Test func tabsAndAdvancedSwitches() {
        let p = finder(["FinderSpawnTab": false, "_FXSortFoldersFirst": true, "FXEnableExtensionChangeWarning": false,
                        "WarnOnEmptyTrash": false, "FXEnableRemoveFromICloudDriveWarning": 0])
        #expect(!p.opensFoldersInTabs)
        #expect(p.keepsFoldersOnTop)
        #expect(!p.warnsBeforeChangingExtension)
        #expect(!p.warnsBeforeEmptyingTrash)
        #expect(!p.warnsBeforeRemovingFromICloudDrive)
        #expect(p.listSortOrder.foldersFirst)

        let malformed = finder(["FinderSpawnTab": "?", "_FXSortFoldersFirst": [1], "WarnOnEmptyTrash": Date()])
        #expect(malformed.opensFoldersInTabs)
        #expect(!malformed.keepsFoldersOnTop)
        #expect(malformed.warnsBeforeEmptyingTrash)
    }

    @Test func showAllExtensionsComesFromEitherDomain() {
        #expect(FinderPreferences(finder: [:], global: ["AppleShowAllExtensions": true]).showsAllExtensions)
        #expect(FinderPreferences(finder: ["AppleShowAllExtensions": true], global: [:]).showsAllExtensions)
        // Finder's own domain is searched first.
        #expect(!FinderPreferences(finder: ["AppleShowAllExtensions": false], global: ["AppleShowAllExtensions": true]).showsAllExtensions)
        #expect(!FinderPreferences(finder: [:], global: ["AppleShowAllExtensions": "nonsense"]).showsAllExtensions)
    }

    // MARK: Search and grouping

    @Test func searchScopes() {
        #expect(finder(["FXDefaultSearchScope": "SCev"]).defaultSearchScope == .thisMac)
        #expect(finder(["FXDefaultSearchScope": "SCcf"]).defaultSearchScope == .currentFolder)
        #expect(finder(["FXDefaultSearchScope": "SCsp"]).defaultSearchScope == .previousScope)
        // As a number, the way Finder's saved searches store a scope ('SCev').
        #expect(finder(["FXDefaultSearchScope": 1_396_925_814]).defaultSearchScope == .thisMac)
        #expect(finder(["FXDefaultSearchScope": "SCxx"]).defaultSearchScope == .thisMac)
        #expect(finder(["FXDefaultSearchScope": false]).defaultSearchScope == .thisMac)
        #expect(finder(["FXLastSearchScope": "SCev"]).lastSearchScope == .thisMac)
        #expect(finder(["FXLastSearchScope": "SCcf"]).lastSearchScope == .currentFolder)
        // The last scope is a real scope: a tag search's scope, or the setting's own third choice, is not.
        #expect(finder(["FXLastSearchScope": "SCsf"]).lastSearchScope == .currentFolder)
        #expect(finder(["FXLastSearchScope": "SCsp"]).lastSearchScope == .currentFolder)
    }

    @Test func previousScopeMeansTheLastOneUsed() {
        #expect(finder(["FXDefaultSearchScope": "SCsp", "FXLastSearchScope": "SCev"]).initialSearchScope == .thisMac)
        #expect(finder(["FXDefaultSearchScope": "SCsp", "FXLastSearchScope": "SCcf"]).initialSearchScope == .currentFolder)
        #expect(finder(["FXDefaultSearchScope": "SCsp"]).initialSearchScope == .currentFolder)
        #expect(finder(["FXDefaultSearchScope": "SCcf", "FXLastSearchScope": "SCev"]).initialSearchScope == .currentFolder)
    }

    @Test func grouping() {
        let p = finder(["FXPreferredGroupBy": "Kind", "FXArrangeGroupViewBy": "Date Last Opened"])
        #expect(p.groupBy == .kind)
        #expect(p.groupByWhenEnabled == .dateLastOpened)
        for choice in GroupBy.allCases {
            #expect(finder(["FXPreferredGroupBy": choice.rawValue]).groupBy == choice)
        }
        let malformed = finder(["FXPreferredGroupBy": "Colour", "FXArrangeGroupViewBy": 3])
        #expect(malformed.groupBy == .ungrouped)
        #expect(malformed.groupByWhenEnabled == .name)
    }

    // MARK: List view

    private func column(_ identifier: String, visible: Bool, width: Int, ascending: Bool) -> [String: Any] {
        ["identifier": identifier, "visible": visible, "width": width, "ascending": ascending]
    }

    @Test func listViewFromTheExtendedSettings() {
        let settings: [String: Any] = [
            "ExtendedListViewSettingsV2": [
                "columns": [
                    column("name", visible: true, width: 420, ascending: false),
                    column("size", visible: true, width: 88, ascending: true),
                    column("dateAdded", visible: true, width: 150, ascending: false),
                    column("kind", visible: false, width: 115, ascending: true),
                ],
                "sortColumn": "dateAdded",
                "textSize": 16.0,
                "axTextSize": 17.0,
                "iconSize": 32,
                "useRelativeDates": false,
                "calculateAllSizes": true,
                "showIconPreview": false,
            ] as [String: Any],
            // Ignored when the newer form is there.
            "ListViewSettings": ["sortColumn": "kind", "textSize": 9] as [String: Any],
        ]
        let p = finder(["StandardViewSettings": settings, "_FXSortFoldersFirst": true])
        let list = p.listView
        #expect(list.columns == [
            ListViewOptions.Column(identifier: "name", isVisible: true, width: 420, ascending: false),
            ListViewOptions.Column(identifier: "size", isVisible: true, width: 88, ascending: true),
            ListViewOptions.Column(identifier: "dateAdded", isVisible: true, width: 150, ascending: false),
            ListViewOptions.Column(identifier: "kind", isVisible: false, width: 115, ascending: true),
        ])
        #expect(list.sortColumn == "dateAdded")
        #expect(list.textSize == 16)
        #expect(list.accessibilityTextSize == 17)
        #expect(list.displayTextSize == 17)
        #expect(list.iconSize == 32)
        #expect(!list.usesRelativeDates)
        #expect(list.calculatesAllSizes)
        #expect(!list.showsIconPreview)
        #expect(p.listSortOrder == SortRule(key: .dateAdded, ascending: false, foldersFirst: true))
    }

    @Test func listViewFromTheOlderSettings() {
        let settings: [String: Any] = [
            "ListViewSettings": [
                "columns": [
                    "kind": ["index": 2, "visible": true, "width": 110, "ascending": true],
                    "name": ["index": 0, "visible": true, "width": 280, "ascending": true],
                    "size": ["index": 1, "visible": false, "width": 90, "ascending": false],
                    "broken": "not a column",
                ] as [String: Any],
                "sortColumn": "size",
                "textSize": 12,
                "iconSize": 16,
            ] as [String: Any],
        ]
        let list = finder(["StandardViewSettings": settings]).listView
        #expect(list.columns.map(\.identifier) == ["name", "size", "kind"])
        #expect(list.columns.map(\.width) == [280, 90, 110])
        #expect(list.columns.map(\.isVisible) == [true, false, true])
        #expect(list.sortColumn == "size")
        #expect(list.textSize == 12)
        #expect(finder(["StandardViewSettings": settings]).listSortOrder.key == .size)
        #expect(finder(["StandardViewSettings": settings]).listSortOrder.ascending == false)
    }

    @Test func malformedListColumnsAreSkipped() {
        let settings: [String: Any] = [
            "ExtendedListViewSettingsV2": [
                "columns": [
                    "not a dictionary",
                    ["visible": true, "width": 50] as [String: Any],                     // no identifier
                    ["identifier": "", "visible": true] as [String: Any],                // empty identifier
                    ["identifier": "kind", "visible": "yes", "width": "wide", "ascending": 7] as [String: Any],
                    ["identifier": "kind", "visible": false, "width": 1] as [String: Any],  // listed twice: the first counts
                    ["identifier": "name", "visible": false, "width": -3] as [String: Any],
                    ["identifier": "futureColumn"] as [String: Any],
                ] as [Any],
                "sortColumn": "nothingSuch",
                "textSize": 0,
                "iconSize": 99_999,
                "useRelativeDates": "perhaps",
            ] as [String: Any],
        ]
        let list = finder(["StandardViewSettings": settings]).listView
        // Name is always there, first and shown; a bad width gives Finder's width for that column.
        #expect(list.columns == [
            ListViewOptions.Column(identifier: "name", isVisible: true, width: 300, ascending: true),
            ListViewOptions.Column(identifier: "kind", isVisible: true, width: 115, ascending: true),
            ListViewOptions.Column(identifier: "futureColumn", isVisible: false, width: 100, ascending: true),
        ])
        #expect(list.sortColumn == "name")
        #expect(list.textSize == 13)
        #expect(list.iconSize == 16)
        #expect(list.usesRelativeDates)
    }

    @Test func listViewWithoutUsableColumnsGetsFindersColumns() {
        let unusable: [Any] = [[Any](), "columns", ["a", "b"], 5]
        for columns in unusable {
            let settings: [String: Any] = ["ExtendedListViewSettingsV2": ["columns": columns, "textSize": 15] as [String: Any]]
            let list = finder(["StandardViewSettings": settings]).listView
            #expect(list.columns == ListViewOptions.defaultColumns)
            #expect(list.textSize == 15)
        }
        // A list without a Name column gets one.
        let nameless: [String: Any] = ["ExtendedListViewSettingsV2": ["columns": [column("size", visible: true, width: 80, ascending: false)]]]
        #expect(finder(["StandardViewSettings": nameless]).listView.columns.map(\.identifier) == ["name", "size"])
        #expect(finder(["StandardViewSettings": "nonsense"]).listView == ListViewOptions())
        #expect(finder(["StandardViewSettings": ["ExtendedListViewSettingsV2": 3]]).listView == ListViewOptions())
    }

    // MARK: Column, icon and gallery view

    @Test func columnView() {
        let options: [String: Any] = ["ColumnViewOptions": [
            "FontSize": 17.0, "ColumnWidth": 245, "ColumnShowIcons": false, "ShowIconThumbnails": false, "ShowPreview": false,
            "ColumnShowFolderArrow": false, "ArrangeBy": "dnam",
        ] as [String: Any]]
        let column = finder(["StandardViewOptions": options]).columnView
        #expect(column.fontSize == 17)
        #expect(column.columnWidth == 245)
        #expect(!column.showsIcons)
        #expect(!column.showsIconThumbnails)
        #expect(!column.showsPreviewColumn)
        #expect(!column.showsFolderArrow)

        let malformed: [String: Any] = ["ColumnViewOptions": ["FontSize": "big", "ColumnWidth": -20, "ColumnShowIcons": "?"] as [String: Any]]
        #expect(finder(["StandardViewOptions": malformed]).columnView == ColumnViewOptions())
        #expect(finder(["StandardViewOptions": ["ColumnViewOptions": [1, 2]]]).columnView == ColumnViewOptions())
        #expect(finder(["StandardViewOptions": 1]).columnView == ColumnViewOptions())
    }

    @Test func iconView() {
        let settings: [String: Any] = ["IconViewSettings": [
            "iconSize": 104.0, "gridSpacing": 70.0, "textSize": 16.0, "axTextSize": 17.0, "labelOnBottom": false,
            "showItemInfo": true, "showIconPreview": false, "arrangeBy": "dateModified",
        ] as [String: Any]]
        let icon = finder(["StandardViewSettings": settings]).iconView
        #expect(icon.iconSize == 104)
        #expect(icon.gridSpacing == 70)
        #expect(icon.textSize == 16)
        #expect(icon.accessibilityTextSize == 17)
        #expect(icon.displayTextSize == 17)
        #expect(!icon.labelOnBottom)
        #expect(icon.showsItemInfo)
        #expect(!icon.showsIconPreview)
        #expect(icon.arrangeBy == .sorted(.dateModified))

        let malformed: [String: Any] = ["IconViewSettings": ["iconSize": 0, "gridSpacing": "x", "textSize": -1, "axTextSize": false,
                                                             "labelOnBottom": [Int](), "arrangeBy": 4] as [String: Any]]
        #expect(finder(["StandardViewSettings": malformed]).iconView == IconViewOptions())
    }

    @Test func arrangements() {
        func arrangement(_ value: String) -> IconArrangement {
            finder(["StandardViewSettings": ["IconViewSettings": ["arrangeBy": value]]]).iconView.arrangeBy
        }
        #expect(arrangement("none") == .freePlacement)
        #expect(arrangement("grid") == .snapToGrid)
        #expect(arrangement("name") == .sorted(.name))
        #expect(arrangement("kind") == .sorted(.kind))
        #expect(arrangement("dateLastOpened") == .sorted(.dateLastOpened))
        #expect(arrangement("dateAdded") == .sorted(.dateAdded))
        #expect(arrangement("dateModified") == .sorted(.dateModified))
        #expect(arrangement("dateCreated") == .sorted(.dateCreated))
        #expect(arrangement("size") == .sorted(.size))
        #expect(arrangement("label") == .sorted(.tags))
        // Something Explorer cannot arrange by: left as placed.
        #expect(arrangement("comments") == .freePlacement)
        for key in SortKey.general {
            #expect(FinderColumn.identifier(for: key).flatMap(FinderColumn.sortKey(for:)) == key)
        }
        // Finder has no name for the order of a ranking search.
        #expect(FinderColumn.identifier(for: .relevance) == nil)
    }

    @Test func galleryView() {
        let settings: [String: Any] = ["GalleryViewSettings": ["iconSize": 96.0, "showIconPreview": false, "arrangeBy": "kind"] as [String: Any]]
        let gallery = finder(["StandardViewSettings": settings]).galleryView
        #expect(gallery.iconSize == 96)
        #expect(!gallery.showsIconPreview)
        #expect(gallery.arrangeBy == .sorted(.kind))
        #expect(finder(["StandardViewSettings": ["GalleryViewSettings": ["iconSize": "x", "arrangeBy": "?"]]]).galleryView == GalleryViewOptions())
    }

    // MARK: Tags, dragging, sidebar

    @Test func favoriteTagNames() {
        #expect(finder(["FavoriteTagNames": ["", "Red", "Orange", "Urgent"]]).favoriteTagNames == ["Red", "Orange", "Urgent"])
        #expect(finder(["FavoriteTagNames": ["", 3, "Blue", ["x"], ""] as [Any]]).favoriteTagNames == ["Blue"])
        #expect(finder(["FavoriteTagNames": "Red"]).favoriteTagNames.isEmpty)
        #expect(finder(["FavoriteTagNames": ["Red": 1]]).favoriteTagNames.isEmpty)
    }

    @Test func springLoading() {
        let on = FinderPreferences(finder: [:], global: ["com.apple.springing.enabled": true, "com.apple.springing.delay": 0.5])
        #expect(on.springLoading == SpringLoading(isEnabled: true, delay: 0.5))
        let off = FinderPreferences(finder: [:], global: ["com.apple.springing.enabled": 0, "com.apple.springing.delay": 0])
        #expect(off.springLoading == SpringLoading(isEnabled: false, delay: 0))
        let malformed = FinderPreferences(finder: [:], global: ["com.apple.springing.enabled": "sometimes", "com.apple.springing.delay": -1])
        #expect(malformed.springLoading == SpringLoading(isEnabled: true, delay: SpringLoading.defaultDelay))
        // These are system settings: Finder's own domain does not hold them.
        let wrongDomain = FinderPreferences(finder: ["com.apple.springing.enabled": false], global: [:])
        #expect(wrongDomain.springLoading.isEnabled)
    }

    @Test func sidebarIconSize() {
        func size(_ value: Any) -> SidebarIconSize {
            FinderPreferences(finder: [:], global: ["NSTableViewDefaultSizeMode": value]).sidebarIconSize
        }
        #expect(size(1) == .small)
        #expect(size(2) == .medium)
        #expect(size(3) == .large)
        #expect(size("3") == .large)
        #expect(size(0) == .medium)
        #expect(size(9) == .medium)
        #expect(size("large") == .medium)
        #expect(size(true) == .medium)
    }

    // MARK: Values

    @Test func fourCharacterCodes() {
        #expect(PreferenceValue.fourCharCode("clmv") == "clmv")
        #expect(PreferenceValue.fourCharCode(0x636C_6D76) == "clmv")
        #expect(PreferenceValue.fourCharCode("clm") == nil)
        #expect(PreferenceValue.fourCharCode("clmvx") == nil)
        #expect(PreferenceValue.fourCharCode("") == nil)
        #expect(PreferenceValue.fourCharCode(0) == nil)
        #expect(PreferenceValue.fourCharCode(-5) == nil)
        #expect(PreferenceValue.fourCharCode(0x0102_0304) == nil)         // not letters
        #expect(PreferenceValue.fourCharCode(Int64(UInt32.max) + 10) == nil)
        #expect(PreferenceValue.fourCharCode(true) == nil)
        #expect(PreferenceValue.fourCharCode(nil) == nil)
    }

    // MARK: Live

    /// The real settings are read; nothing about their values is asserted, printed or kept.
    @Test func loadReturns() async {
        let started = ContinuousClock.now
        let loaded = await offMain { FinderPreferences.load() }
        let elapsed = ContinuousClock.now - started
        // Reading again gives the same snapshot: the read is repeatable and changes nothing.
        let again = await offMain { FinderPreferences.load() }
        #expect(loaded.listView.columns.first?.identifier == "name")
        #expect(loaded.listView.columns.map(\.identifier).count == Set(loaded.listView.columns.map(\.identifier)).count)
        #expect(loaded.previewPaneWidth > 0)
        #expect(loaded.columnView.fontSize > 0)
        #expect(loaded.preferredViewStyle == again.preferredViewStyle)
        #expect(elapsed < .seconds(10))
    }
}
