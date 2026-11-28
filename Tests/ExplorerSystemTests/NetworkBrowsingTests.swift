import Foundation
import Testing
@testable import ExplorerSystem

/// The computers the Network page lists: what they are called and the address each is connected to by.
@Suite struct NetworkBrowsingTests {
    @Test func aComputersAddressIsItsBonjourNameAsFinderWritesIt() throws {
        let nas = NetworkComputer(name: "nas")
        #expect(nas.address?.absoluteString == "smb://nas._smb._tcp.local")
        #expect(nas.id == "nas|local.")
        // A name with a space and an apostrophe is written so that it is one address.
        let iMac = NetworkComputer(name: "Alex’s iMac", domain: "local.")
        let address = try #require(iMac.address)
        #expect(address.scheme == "smb")
        #expect(address.host(percentEncoded: false) == "Alex’s iMac._smb._tcp.local")
        #expect(!address.absoluteString.contains(" "))
        // Another domain than the local one is kept.
        #expect(NetworkComputer(name: "files", domain: "example.com.").address?.absoluteString == "smb://files._smb._tcp.example.com")
    }

    @Test func noNetworkFindsNothingAndEnds() async {
        var seen: [NetworkUpdate] = []
        for await update in NoNetwork().updates() { seen.append(update) }
        #expect(seen == [.computers([])])
    }
}
