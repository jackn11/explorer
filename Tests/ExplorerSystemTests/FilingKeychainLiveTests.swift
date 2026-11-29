import Foundation
import Testing
@testable import ExplorerSystem

/// The login Keychain itself, which the other tests replace with a stand-in: the queries, the dates and comments
/// they return, and this build's name. It runs only on request (EXPLORER_SNAPSHOT_DIR ending in "keychain-live"),
/// because it writes to the Keychain of whoever runs it: items under a service made up for the one run, removed
/// again at the end. The items are the test run's own, which never brings up a dialog, and the dialog is switched
/// off for the whole of it all the same. What it cannot show is another build's item: that takes two builds.
@Suite(.serialized) struct FilingKeychainLiveTests {
    static var requested: Bool {
        (ProcessInfo.processInfo.environment["EXPLORER_SNAPSHOT_DIR"] ?? "").hasSuffix("keychain-live")
    }

    @Test(.enabled(if: FilingKeychainLiveTests.requested)) func aBuildsOwnItemsAreKeptReadChangedAndRemovedInTheLoginKeychain() {
        let service = "Explorer filing test \(UUID().uuidString.prefix(8))"
        let items = KeychainItems.loginKeychain(service: service)
        let build = KeychainItems.thisBuild
        func secrets() -> FilingSecrets { FilingSecrets(store: .copies(in: items, copy: build, service: service)) }
        KeychainItems.withoutDialog {
            defer { for entry in items.list() { _ = items.delete(entry.account) } }
            #expect(items.list().isEmpty)
            let first = secrets()
            #expect(first.read(.ownKey, quietly: true) == nil && !first.has(.ownKey))

            // Kept: one item, called by the secret and this build, changed just now, with no comment.
            #expect(first.save("a made-up value", as: .ownKey))
            let listed = items.list()
            #expect(listed.map(\.account) == ["Own key (\(build))"])
            #expect(listed.first.map { abs($0.changed.timeIntervalSinceNow) < 300 } == true && listed.first?.comment == nil)
            // The next launch reads it with the dialog off, replaces it, and reads that.
            let second = secrets()
            #expect(second.has(.ownKey) && second.read(.ownKey, quietly: true) == "a made-up value")
            #expect(second.save("another made-up value", as: .ownKey))
            #expect(secrets().read(.ownKey, quietly: true) == "another made-up value" && items.list().count == 1)

            // An item called by the secret's name alone, as builds before this left it (the test run's own here,
            // so it can be read and deleted): found, and tidied away when the secret is kept anew.
            #expect(items.add("Credit key", "from before", "\(service): Credit key", nil))
            #expect(!items.add("Credit key", "twice", "\(service): Credit key", nil))
            let third = secrets()
            #expect(third.has(.creditKey) && third.read(.creditKey, quietly: true) == "from before")
            #expect(third.save("kept anew", as: .creditKey))
            #expect(Set(items.list().map(\.account)) == ["Own key (\(build))", "Credit key (\(build))"])
            // A comment is kept and listed (the mark of a forgotten secret).
            #expect(items.add("Credit account", "-", "\(service): Credit account", FilingSecrets.Store.forgotten))
            #expect(items.list().first { $0.account == "Credit account" }?.comment == FilingSecrets.Store.forgotten)
            #expect(!secrets().has(.creditAccount) && secrets().read(.creditAccount, quietly: true) == nil)

            // Forgotten: nothing of the two is left.
            #expect(third.save(nil, as: .ownKey) && third.save(nil, as: .creditKey))
            #expect(items.list().map(\.account) == ["Credit account"])
        }
        #expect(items.list().isEmpty)
        print("FilingKeychainLiveTests: this build is called \(build)")
    }
}
