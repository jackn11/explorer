import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// Where column view starts for a folder, and the colours of tags: both answered from fixture snapshots.
/// None of the paths exists; nothing here can touch a disk.
@Suite struct SidebarPlacesTests {
    private func folder(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true) }

    private func favourite(_ id: Int, _ path: String) -> SidebarItem {
        SidebarItem(id: "favorite:\(id)", title: (path as NSString).lastPathComponent, kind: .folder(folder(path)), url: folder(path))
    }

    private func places(favorites: [SidebarItem] = [], locations: [SidebarItem] = Fixture.locations) -> SidebarPlaces {
        SidebarPlaces(content: FixtureSidebarContent(Fixture.snapshot(favorites: favorites, locations: locations)), home: Fixture.home)
    }

    @Test func theRootIsTheDeepestFavouriteThatContainsTheFolder() {
        // Nested favourites: the home folder, a folder in it, and a folder in that one.
        let places = places(favorites: [favourite(1, "/Users/tester/Projects"), favourite(2, "/Users/tester/Projects/Site")])
        #expect(places.root(for: folder("/Users/tester/Projects/Site/pages/drafts")).path == "/Users/tester/Projects/Site")
        #expect(places.root(for: folder("/Users/tester/Projects/Other")).path == "/Users/tester/Projects")
        // A favourite is its own root.
        #expect(places.root(for: folder("/Users/tester/Projects")).path == "/Users/tester/Projects")
        #expect(places.root(for: folder("/Users/tester/Projects/Site/")).path == "/Users/tester/Projects/Site")
        // A folder beside the favourites starts at the home folder, which is a Locations row.
        #expect(places.root(for: folder("/Users/tester/Music/Albums")).path == "/Users/tester")
        // A name that only begins like a favourite's is not inside it.
        #expect(places.root(for: folder("/Users/tester/Projects2/x")).path == "/Users/tester")
        // However the path is written.
        #expect(places.root(for: folder("/Users/tester/Projects/../Projects/Site/./pages")).path == "/Users/tester/Projects/Site")
        #expect(places.root(for: folder("/Users/tester/Projects")).hasDirectoryPath)
    }

    @Test func aFolderOnAnotherVolumeStartsAtThatVolume() {
        let places = places(favorites: [favourite(1, "/Users/tester/Projects")])
        #expect(places.root(for: folder("/Volumes/Stick/photos/2024")).path == "/Volumes/Stick")
        #expect(places.root(for: folder("/Volumes/Stick")).path == "/Volumes/Stick")
        // A favourite on that volume is deeper than the volume.
        let deeper = self.places(favorites: [favourite(1, "/Volumes/Stick/photos")])
        #expect(deeper.root(for: folder("/Volumes/Stick/photos/2024")).path == "/Volumes/Stick/photos")
    }

    @Test func aFolderOutsideEveryPlaceStartsAtItsVolumeAsThePathTellsIt() {
        // With the startup disk in the sidebar, everything else on it starts there.
        #expect(places().root(for: folder("/usr/local/bin")).path == "/")
        // Without any volume row (hard disks hidden in Finder's settings): worked out from the path.
        let bare = places(locations: [Fixture.iCloudRow, Fixture.trashRow])
        #expect(bare.root(for: folder("/usr/local/bin")).path == "/")
        #expect(bare.root(for: folder("/")).path == "/")
        #expect(bare.root(for: folder("/Volumes/Unlisted/a/b")).path == "/Volumes/Unlisted")
        #expect(bare.root(for: folder("/Volumes")).path == "/")
        #expect(bare.root(for: folder("/Users/tester/Music")).path == "/")
    }

    @Test func iCloudDriveAndTheTrashArePlacesOfTheirOwn() {
        let places = places()
        #expect(places.root(for: folder("/Users/tester/Library/Mobile Documents/com~apple~CloudDocs/Papers")).path
            == "/Users/tester/Library/Mobile Documents/com~apple~CloudDocs")
        #expect(places.root(for: folder("/Users/tester/.Trash/old")).path == "/Users/tester/.Trash")
        // Rows that are not folders (a file, a favourite that cannot be reached, a tag) are never roots.
        let odd = self.places(favorites: [Fixture.notesRow, Fixture.goneRow], locations: [Fixture.startupRow])
        #expect(odd.root(for: folder("/Users/tester/Notes.txt/x")).path == "/")
    }

    @Test func thePlacesFollowTheSidebar() {
        let content = FixtureSidebarContent(Fixture.snapshot(favorites: []))
        let places = SidebarPlaces(content: content, home: Fixture.home)
        #expect(places.root(for: folder("/Users/tester/Projects/a")).path == "/Users/tester")
        content.set(Fixture.snapshot(favorites: [favourite(1, "/Users/tester/Projects")]))
        #expect(places.root(for: folder("/Users/tester/Projects/a")).path == "/Users/tester/Projects")
    }

    // MARK: Tag colours

    private let systemLabels = ["None", "Gray", "Green", "Purple", "Blue", "Yellow", "Red", "Orange"]

    @Test func tagColoursComeFromFindersListWithItsCustomColours() {
        let custom = [
            SidebarTag(name: "Red", colorIndex: 6),
            SidebarTag(name: "Urgent", colorIndex: 7),
            SidebarTag(name: "Later", colorIndex: 4, isVisible: false),
            SidebarTag(name: "Plain", colorIndex: 0),
            // A tag named like a colour but given another one in Finder: the list wins.
            SidebarTag(name: "Green", colorIndex: 3),
        ]
        let colors = FinderTagColors(content: FixtureSidebarContent(Fixture.snapshot(tags: [Fixture.allTagsRow]), allTags: custom),
                                     standardLabels: systemLabels)
        #expect(colors.labelNumber(forTag: "Red") == 6)
        #expect(colors.labelNumber(forTag: "Urgent") == 7)
        // Also for a tag Finder keeps out of the sidebar.
        #expect(colors.labelNumber(forTag: "Later") == 4)
        #expect(colors.labelNumber(forTag: "Plain") == 0)
        #expect(colors.labelNumber(forTag: "Green") == 3)
    }

    @Test func unknownTagsFallBackToTheStandardColourNames() {
        let colors = FinderTagColors(content: FixtureSidebarContent(Fixture.snapshot(tags: [Fixture.allTagsRow]), allTags: []),
                                     standardLabels: ["None", "Grau", "Grün", "Lila", "Blau", "Gelb", "Rot", "Orange"])
        // The system's names for the seven labels, and Finder's English ones.
        #expect(colors.labelNumber(forTag: "Grün") == 2)
        #expect(colors.labelNumber(forTag: "Rot") == 6)
        #expect(colors.labelNumber(forTag: "Red") == 6)
        #expect(colors.labelNumber(forTag: "Gray") == 1)
        #expect(colors.labelNumber(forTag: "Orange") == 7)
        // Anything else has no colour; "None" is not a tag.
        #expect(colors.labelNumber(forTag: "Holiday") == 0)
        #expect(colors.labelNumber(forTag: "None") == 0)
        #expect(colors.labelNumber(forTag: "red") == 0)
    }

    @Test func tagColoursAreKnownFromTheSidebarBeforeTheWholeListIsReadAndFollowIt() {
        // Only the snapshot so far: the tags the sidebar shows carry their colours.
        let content = FixtureSidebarContent(Fixture.snapshot(tags: [
            SidebarItem(id: "tag:Urgent", title: "Urgent", kind: .tag(name: "Urgent", colorIndex: 7)), Fixture.allTagsRow,
        ]), allTags: [])
        let colors = FinderTagColors(content: content, standardLabels: systemLabels)
        #expect(colors.labelNumber(forTag: "Urgent") == 7)
        #expect(colors.labelNumber(forTag: "Later") == 0)
        // The whole list arrives, then a tag is recoloured in Finder.
        content.set(allTags: [SidebarTag(name: "Urgent", colorIndex: 7), SidebarTag(name: "Later", colorIndex: 4, isVisible: false)])
        #expect(colors.labelNumber(forTag: "Later") == 4)
        content.set(Fixture.snapshot(tags: [
            SidebarItem(id: "tag:Urgent", title: "Urgent", kind: .tag(name: "Urgent", colorIndex: 2)), Fixture.allTagsRow,
        ]), allTags: [SidebarTag(name: "Urgent", colorIndex: 2), SidebarTag(name: "Later", colorIndex: 4, isVisible: false)])
        #expect(colors.labelNumber(forTag: "Urgent") == 2)
    }
}
