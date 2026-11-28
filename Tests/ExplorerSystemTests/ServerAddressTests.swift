import Foundation
import Testing
@testable import ExplorerSystem

/// The addresses Connect to Server takes. (Nothing here reaches a server.)
@Suite struct ServerAddressTests {
    @Test func addressesWithTheirKindAreTakenAsTyped() {
        #expect(ServerAddress.url("smb://nas.local/Share")?.absoluteString == "smb://nas.local/Share")
        #expect(ServerAddress.url("  nfs://10.0.0.2/export ")?.absoluteString == "nfs://10.0.0.2/export")
        #expect(ServerAddress.url("https://dav.example.com/files")?.host() == "dav.example.com")
        // AFP is recognised everywhere, so that a macOS without an AFP client can say so.
        #expect(ServerAddress.url("afp://old.local")?.scheme == "afp")
        #expect(ServerAddress.url("gopher://x") == nil)
        #expect(ServerAddress.url("smb://") == nil)
    }

    @Test func aBareNameIsTakenAsSMB() {
        #expect(ServerAddress.url("nas.local")?.absoluteString == "smb://nas.local")
        #expect(ServerAddress.url("192.168.1.20/Media")?.absoluteString == "smb://192.168.1.20/Media")
        // Paths and words are not addresses.
        #expect(ServerAddress.url("/Users") == nil)
        #expect(ServerAddress.url("~/Documents") == nil)
        #expect(ServerAddress.url("two words") == nil)
        #expect(ServerAddress.url("") == nil)
    }

    @Test func theAddressBarTreatsOnlyAddressesWithAKindAsServers() {
        #expect(ServerAddress.isServerAddress("smb://nas.local"))
        #expect(ServerAddress.isServerAddress("AFP://old.local"))
        #expect(!ServerAddress.isServerAddress("file:///Users"))
        #expect(!ServerAddress.isServerAddress("nas.local"))
        #expect(!ServerAddress.isServerAddress("/Volumes/nas"))
    }

    @Test func anAFPAddressIsRefusedWithoutReachingAnythingWhereTheSystemHasNoAFPClient() async {
        let result = await NetFSServerMounter(connectsToAFP: false).mount(URL(string: "afp://old.local")!)
        #expect(result == .failure(.notSupported))
    }

    @Test func afpIsConnectedToOnlyBeforeMacOS27() {
        // macOS 26 has an AFP client; macOS 27 has none.
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        #expect(ServerAddress.systemConnectsToAFP == (major < 27))
        #expect(NetFSServerMounter().connectsToAFP == ServerAddress.systemConnectsToAFP)
    }
}
