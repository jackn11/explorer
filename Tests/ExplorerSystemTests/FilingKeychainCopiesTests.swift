import Foundation
import Testing
@testable import ExplorerSystem

/// Each build's own item beside what older builds left, against a stand-in Keychain that behaves as the login
/// Keychain was seen to (macOS 26, two differently signed builds): a build reads, replaces and deletes only what
/// it saved itself; another build's item is read through the dialog or not at all, and can be neither deleted
/// nor replaced. Nothing here touches a Keychain, and every value is made up.
struct FilingKeychainCopiesTests {
    final class Keychain: @unchecked Sendable {
        struct Kept {
            var value: String
            var owner: String
            var changed: Date
            var comment: String?
        }

        // The lock guards everything below.
        private let lock = NSLock()
        private var items: [String: Kept] = [:]
        private var clock = Date(timeIntervalSince1970: 1_900_000_000)
        private var allowing = true
        private var shown = 0

        private func locked<Value>(_ body: () -> Value) -> Value {
            lock.lock()
            defer { lock.unlock() }
            return body()
        }

        /// Whether the person allows a read when the dialog asks.
        var allows: Bool {
            get { locked { allowing } }
            set { locked { allowing = newValue } }
        }
        var dialogs: Int { locked { shown } }
        var accounts: [String] { locked { items.keys.sorted() } }
        func owner(of account: String) -> String? { locked { items[account]?.owner } }

        /// The Keychain as one build of the app meets it.
        func seen(by build: String) -> KeychainItems {
            KeychainItems(
                list: { [self] in locked { items.map { KeychainItems.Entry(account: $0.key, changed: $0.value.changed, comment: $0.value.comment) } } },
                read: { [self] account, asking in
                    locked {
                        guard let kept = items[account] else { return .absent }
                        if kept.owner == build { return .found(kept.value) }
                        guard asking else { return .wouldAsk }
                        shown += 1
                        return allowing ? .found(kept.value) : .refused
                    }
                },
                add: { [self] account, value, _, comment in
                    locked {
                        guard items[account] == nil else { return false }
                        clock += 60
                        items[account] = Kept(value: value, owner: build, changed: clock, comment: comment)
                        return true
                    }
                },
                delete: { [self] account in
                    locked {
                        guard let kept = items[account] else { return true }
                        guard kept.owner == build else { return false }
                        items[account] = nil
                        return true
                    }
                })
        }

        func secrets(for build: String) -> FilingSecrets {
            FilingSecrets(store: .copies(in: seen(by: build), copy: build, service: "A made-up service"))
        }
    }

    @Test func aBuildKeepsItsOwnItemAndReadsItWithoutEverAsking() {
        let keychain = Keychain()
        let secrets = keychain.secrets(for: "aaaa")
        #expect(secrets.read(.ownKey) == nil && !secrets.has(.ownKey))
        #expect(secrets.save("sk-first", as: .ownKey))
        #expect(keychain.accounts == ["Own key (aaaa)"])
        // The next launch of the same build: the value without a dialog, quietly too.
        let again = keychain.secrets(for: "aaaa")
        #expect(again.has(.ownKey) && again.read(.ownKey, quietly: true) == "sk-first")
        // Changed, and forgotten: its own item is its to replace and to delete.
        #expect(again.save("sk-second", as: .ownKey) && keychain.secrets(for: "aaaa").read(.ownKey, quietly: true) == "sk-second")
        #expect(again.save(nil, as: .ownKey) && keychain.accounts.isEmpty)
        #expect(keychain.dialogs == 0)
    }

    @Test func afterAnUpdateTheOlderBuildsItemIsReadOnceAndKeptAsThisBuildsOwn() {
        let keychain = Keychain()
        // A build from before builds kept their own: the item is called by the secret's name alone.
        #expect(keychain.seen(by: "old").add("Own key", "sk-from-before", "label", nil))
        let updated = keychain.secrets(for: "bbbb")
        // Nothing asks by itself: the key is known to be kept, and is not to be had quietly.
        #expect(updated.has(.ownKey) && updated.read(.ownKey, quietly: true) == nil && keychain.dialogs == 0)
        // The person's own read: the dialog once, and the value kept as this build's own beside the old item,
        // which this build cannot delete.
        #expect(updated.read(.ownKey) == "sk-from-before" && keychain.dialogs == 1)
        #expect(keychain.accounts == ["Own key", "Own key (bbbb)"] && keychain.owner(of: "Own key") == "old")
        // Every later launch of this build: no dialog, whichever button was pressed.
        for _ in 0..<3 { #expect(keychain.secrets(for: "bbbb").read(.ownKey, quietly: true) == "sk-from-before") }
        #expect(keychain.dialogs == 1)

        // The next update reads the newest item left behind, not the oldest: a key changed meanwhile is the one.
        #expect(keychain.secrets(for: "bbbb").save("sk-changed", as: .ownKey))
        let later = keychain.secrets(for: "cccc")
        #expect(later.read(.ownKey, quietly: true) == nil && later.read(.ownKey) == "sk-changed" && keychain.dialogs == 2)
        #expect(keychain.accounts == ["Own key", "Own key (bbbb)", "Own key (cccc)"])
        #expect(keychain.secrets(for: "cccc").read(.ownKey, quietly: true) == "sk-changed" && keychain.dialogs == 2)
    }

    @Test func aRefusedDialogKeepsNothingAndTheNextAskingCanStillSucceed() {
        let keychain = Keychain()
        #expect(keychain.seen(by: "old").add("Credit account", "xc_made_up", "label", nil))
        keychain.allows = false
        let secrets = keychain.secrets(for: "bbbb")
        #expect(secrets.read(.creditAccount) == nil && secrets.read(.creditAccount) == nil && keychain.dialogs == 1)
        #expect(secrets.has(.creditAccount) && keychain.accounts == ["Credit account"])
        keychain.allows = true
        secrets.askAgain()
        #expect(secrets.read(.creditAccount) == "xc_made_up" && keychain.dialogs == 2)
        #expect(keychain.accounts == ["Credit account", "Credit account (bbbb)"])
    }

    @Test func savingANewKeyWorksThoughAnOlderBuildsItemCannotBeReplaced() {
        let keychain = Keychain()
        #expect(keychain.seen(by: "old").add("Own key", "sk-from-before", "label", nil))
        let secrets = keychain.secrets(for: "bbbb")
        #expect(secrets.save("sk-typed-now", as: .ownKey))
        // This build's own item is the one that counts, and no dialog was needed for any of it.
        #expect(keychain.secrets(for: "bbbb").read(.ownKey, quietly: true) == "sk-typed-now" && keychain.dialogs == 0)
        #expect(keychain.accounts == ["Own key", "Own key (bbbb)"])
        // The credit key the service gives is kept the same way, beside an older build's.
        #expect(keychain.seen(by: "old").add("Credit key", "sk-older-credit", "label", nil))
        #expect(secrets.read(.creditKey, quietly: true) == nil && secrets.save("sk-made-up-credit", as: .creditKey))
        #expect(secrets.read(.creditKey, quietly: true) == "sk-made-up-credit" && keychain.dialogs == 0)
    }

    @Test func aForgottenSecretStaysForgottenThoughAnOlderItemCannotBeDeleted() {
        let keychain = Keychain()
        #expect(keychain.seen(by: "old").add("Own key", "sk-from-before", "label", nil))
        let secrets = keychain.secrets(for: "bbbb")
        #expect(secrets.save(nil, as: .ownKey))
        // The old item stays; this build's marker overrules it, for this build and for the ones after it.
        #expect(keychain.accounts == ["Own key", "Own key (bbbb)"])
        #expect(!secrets.has(.ownKey) && secrets.read(.ownKey) == nil)
        let relaunched = keychain.secrets(for: "bbbb")
        #expect(!relaunched.has(.ownKey) && relaunched.read(.ownKey) == nil)
        let later = keychain.secrets(for: "cccc")
        #expect(!later.has(.ownKey) && later.read(.ownKey) == nil && keychain.dialogs == 0)
        // A key given after that is kept and found as ever.
        #expect(later.save("sk-new", as: .ownKey) && keychain.secrets(for: "cccc").read(.ownKey, quietly: true) == "sk-new")
    }

    @Test func anItemIsToldByItsSecretsNameWhicheverBuildsItIs() {
        #expect(FilingSecrets.Store.ownAccount(.ownKey, copy: "3f9a1c0b77d2") == "Own key (3f9a1c0b77d2)")
        #expect(FilingSecrets.Store.holds("Own key", .ownKey) && FilingSecrets.Store.holds("Own key (3f9a1c0b77d2)", .ownKey))
        #expect(!FilingSecrets.Store.holds("Own key (3f9a1c0b77d2)", .creditKey) && !FilingSecrets.Store.holds("Credit key", .creditAccount))
        #expect(!FilingSecrets.Store.holds("Own key of another program", .ownKey) && !FilingSecrets.Store.holds("Own key (", .ownKey))
        // The secrets do not see each other's items.
        let keychain = Keychain()
        let secrets = keychain.secrets(for: "aaaa")
        #expect(secrets.save("sk-own", as: .ownKey) && secrets.save("xc_made_up", as: .creditAccount))
        #expect(!secrets.has(.creditKey) && secrets.read(.creditKey) == nil)
        #expect(secrets.read(.creditAccount) == "xc_made_up" && secrets.read(.ownKey) == "sk-own")
        // A build's name is short, and the same for as long as the app runs.
        #expect(!KeychainItems.thisBuild.isEmpty && KeychainItems.thisBuild == KeychainItems.thisBuild)
    }
}
