import Testing
@testable import ExplorerCore

/// The places the address bar knows by name.
@Suite struct NamedPlacesTests {
    @Test func namesAreFindersAndWindowsWordsWorkToo() {
        #expect(NamedPlace.named("Downloads") == .downloads)
        #expect(NamedPlace.named(" downloads ") == .downloads)
        #expect(NamedPlace.named("icloud drive") == .iCloudDrive)
        #expect(NamedPlace.named("iCloudDrive") == .iCloudDrive)
        #expect(NamedPlace.named("iCloud") == .iCloudDrive)
        #expect(NamedPlace.named("Recycle Bin") == .trash)
        #expect(NamedPlace.named("This PC") == .computer)
        #expect(NamedPlace.named("airdrop") == .airDrop)
        #expect(NamedPlace.named("Public") == .publicFolder)
        // Part of a name, a path or nothing names no place.
        #expect(NamedPlace.named("Down") == nil)
        #expect(NamedPlace.named("Downloads/") == nil)
        #expect(NamedPlace.named("") == nil)
        #expect(NamedPlace.named("   ") == nil)
    }

    @Test func partOfANameOffersThePlacesItStartsInFindersOrder() {
        #expect(NamedPlace.matching("do") == [.documents, .downloads])
        #expect(NamedPlace.matching("a") == [.applications, .airDrop])
        // "Recycle Bin" is the Trash's other name.
        #expect(NamedPlace.matching("re") == [.recents, .trash])
        #expect(NamedPlace.matching("/Us").isEmpty)
        #expect(NamedPlace.matching("~").isEmpty)
        #expect(NamedPlace.matching("").isEmpty)
        #expect(NamedPlace.matching("zzz").isEmpty)
    }

    @Test func theFoldersOfTheHomeFolderSayTheirNames() {
        #expect(NamedPlace.downloads.homeFolderName == "Downloads")
        #expect(NamedPlace.publicFolder.homeFolderName == "Public")
        #expect(NamedPlace.recents.homeFolderName == nil)
        #expect(NamedPlace.trash.homeFolderName == nil)
    }
}
