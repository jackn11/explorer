import Foundation
import Testing
@testable import ExplorerSystem

/// The secrets' once-in-a-run reading, against a stand-in store that counts what it is asked. Nothing here touches
/// a Keychain, and every value is made up.
struct FilingSecretsTests {
    /// A store in memory. An item in `foreign` was saved by another copy of the app: it can be read only through
    /// the dialog, which the person answers with `allows`.
    final class Fake: @unchecked Sendable {
        // The lock guards everything below.
        private let lock = NSLock()
        private var values: [FilingKeychain.Item: String]
        private var foreign: Set<FilingKeychain.Item>
        private var allowing = false
        private var refusingPuts = false
        private var dialogSeconds = 0.0
        private var counted = (quiet: 0, dialogs: 0, puts: 0, exists: 0)

        init(_ values: [FilingKeychain.Item: String] = [:], foreign: Set<FilingKeychain.Item> = []) {
            self.values = values
            self.foreign = foreign
        }

        private func locked<Value>(_ body: () -> Value) -> Value {
            lock.lock()
            defer { lock.unlock() }
            return body()
        }

        var allows: Bool {
            get { locked { allowing } }
            set { locked { allowing = newValue } }
        }
        var refusesPuts: Bool {
            get { locked { refusingPuts } }
            set { locked { refusingPuts = newValue } }
        }
        /// How long the person takes to answer the dialog.
        var dialogTakes: Double {
            get { locked { dialogSeconds } }
            set { locked { dialogSeconds = newValue } }
        }
        var quietLooks: Int { locked { counted.quiet } }
        var dialogs: Int { locked { counted.dialogs } }
        var puts: Int { locked { counted.puts } }
        var existsAsked: Int { locked { counted.exists } }
        func isForeign(_ item: FilingKeychain.Item) -> Bool { locked { foreign.contains(item) } }

        var store: FilingSecrets.Store {
            FilingSecrets.Store(
                look: { [self] item, asking in
                    let (value, guarded, wait) = locked { () -> (String?, Bool, Double) in
                        if asking { counted.dialogs += foreign.contains(item) ? 1 : 0 } else { counted.quiet += 1 }
                        return (values[item], foreign.contains(item), dialogSeconds)
                    }
                    guard let value else { return .absent }
                    guard guarded else { return .found(value) }
                    guard asking else { return .wouldAsk }
                    if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                    return allows ? .found(value) : .refused
                },
                exists: { [self] item in
                    locked {
                        counted.exists += 1
                        return values[item] != nil
                    }
                },
                put: { [self] value, item in
                    locked {
                        counted.puts += 1
                        if refusingPuts { return false }
                        values[item] = (value ?? "").isEmpty ? nil : value
                        foreign.remove(item)           // saved by this copy: its own from now on
                        return true
                    }
                })
        }
    }

    @Test func aValueIsReadFromTheStoreOnceAndThenKnown() {
        let fake = Fake([.ownKey: "sk-made-up"])
        let secrets = FilingSecrets(store: fake.store)
        #expect(secrets.read(.ownKey) == "sk-made-up")
        #expect(secrets.read(.ownKey) == "sk-made-up" && secrets.read(.ownKey, quietly: true) == "sk-made-up")
        #expect(secrets.has(.ownKey))
        // One look, without the dialog; nothing saved, and "is it there" answered from what is known.
        #expect(fake.quietLooks == 1 && fake.dialogs == 0 && fake.puts == 0 && fake.existsAsked == 0)
    }

    @Test func whatIsNotThereIsKnownTooAndASaveUpdatesWhatIsKnown() {
        let fake = Fake()
        let secrets = FilingSecrets(store: fake.store)
        // Before anything is read, "is it there" asks the store without reading the item, once: the answer is
        // remembered (a page asks at every redraw).
        #expect(!secrets.has(.creditKey) && fake.existsAsked == 1 && fake.quietLooks == 0)
        #expect(!secrets.has(.creditKey) && !secrets.has(.creditKey) && fake.existsAsked == 1)
        #expect(secrets.read(.creditKey) == nil && secrets.read(.creditKey) == nil && !secrets.has(.creditKey))
        #expect(fake.quietLooks == 1 && fake.dialogs == 0 && fake.existsAsked == 1)

        #expect(secrets.save("sk-new", as: .creditKey))
        #expect(secrets.read(.creditKey) == "sk-new" && secrets.has(.creditKey))
        #expect(secrets.save(nil, as: .creditKey))
        #expect(secrets.read(.creditKey) == nil && !secrets.has(.creditKey))
        #expect(secrets.save("", as: .creditKey) && secrets.read(.creditKey) == nil)
        // All of it from what the saves left: the store was not read again.
        #expect(fake.quietLooks == 1 && fake.puts == 3)

        // A save the store refused leaves nothing known: the next read looks.
        fake.refusesPuts = true
        #expect(!secrets.save("sk-unkept", as: .creditKey))
        #expect(secrets.read(.creditKey) == nil && fake.quietLooks == 2)
    }

    @Test func whetherAnItemIsThereIsRememberedUntilASaveOrAReadSaysMore() {
        let fake = Fake([.ownKey: "sk-made-up"])
        let secrets = FilingSecrets(store: fake.store)
        for _ in 0..<4 { #expect(secrets.has(.ownKey)) }
        #expect(fake.existsAsked == 1 && fake.quietLooks == 0)
        // A save: what is kept is known from it, the store is not asked again.
        #expect(secrets.save(nil, as: .ownKey) && !secrets.has(.ownKey) && fake.existsAsked == 1)
        #expect(secrets.save("sk-another", as: .ownKey) && secrets.has(.ownKey) && fake.existsAsked == 1)
        // A save the store refused leaves nothing known or remembered: the store is asked afresh.
        fake.refusesPuts = true
        #expect(!secrets.save("sk-unkept", as: .ownKey) && secrets.has(.ownKey) && fake.existsAsked == 2)
        // Each secret by itself.
        #expect(!secrets.has(.creditAccount) && !secrets.has(.creditAccount) && fake.existsAsked == 3)
    }

    @Test func anItemAnotherCopySavedIsAskedForOnceAndBecomesThisCopysOwn() {
        let fake = Fake([.ownKey: "sk-from-before"], foreign: [.ownKey])
        fake.allows = true
        let secrets = FilingSecrets(store: fake.store)
        #expect(secrets.read(.ownKey) == "sk-from-before")
        // The dialog once, and the value saved again so that it is this copy's.
        #expect(fake.dialogs == 1 && fake.puts == 1 && !fake.isForeign(.ownKey))
        #expect(secrets.read(.ownKey) == "sk-from-before" && secrets.read(.ownKey, quietly: true) == "sk-from-before")
        #expect(fake.dialogs == 1 && fake.puts == 1 && fake.quietLooks == 1)

        // The next launch reads it without asking, whichever button was pressed.
        let nextLaunch = FilingSecrets(store: fake.store)
        #expect(nextLaunch.read(.ownKey, quietly: true) == "sk-from-before")
        #expect(fake.dialogs == 1 && fake.puts == 1)
    }

    @Test func aRefusalIsRememberedUntilThePersonActsAgain() {
        let fake = Fake([.creditAccount: "xc_made_up"], foreign: [.creditAccount])
        let secrets = FilingSecrets(store: fake.store)
        #expect(secrets.read(.creditAccount) == nil && fake.dialogs == 1)
        // Nothing asks again by itself, however often it is read; the item is still known to be there.
        for _ in 0..<5 { #expect(secrets.read(.creditAccount) == nil) }
        #expect(secrets.read(.creditAccount, quietly: true) == nil && secrets.has(.creditAccount))
        #expect(fake.dialogs == 1 && fake.quietLooks == 1 && fake.puts == 0 && fake.existsAsked == 0)

        // The person opens the sheet again: asked once more, and refuses once more.
        secrets.askAgain()
        #expect(secrets.read(.creditAccount) == nil && secrets.read(.creditAccount) == nil && fake.dialogs == 2)
        // And once more, allowing it this time.
        fake.allows = true
        secrets.askAgain()
        #expect(secrets.read(.creditAccount) == "xc_made_up" && fake.dialogs == 3 && fake.puts == 1)
        // What is known and was not refused stays known through `askAgain`.
        secrets.askAgain()
        #expect(secrets.read(.creditAccount) == "xc_made_up" && fake.dialogs == 3)
    }

    @Test func aQuietReadNeverAsksAndLeavesTheAskingForLater() {
        let fake = Fake([.ownKey: "sk-from-before"], foreign: [.ownKey])
        fake.allows = true
        let secrets = FilingSecrets(store: fake.store)
        #expect(secrets.read(.ownKey, quietly: true) == nil && secrets.read(.ownKey, quietly: true) == nil)
        #expect(fake.dialogs == 0 && fake.puts == 0 && fake.quietLooks == 2)
        // Not taken for a refusal: the person's own read asks, and from then on the quiet read has the value.
        #expect(secrets.read(.ownKey) == "sk-from-before" && fake.dialogs == 1)
        #expect(secrets.read(.ownKey, quietly: true) == "sk-from-before" && fake.dialogs == 1)
    }

    @Test func readsAtTheSameMomentBringUpOneDialog() async {
        let fake = Fake([.creditKey: "sk-made-up"], foreign: [.creditKey])
        fake.allows = true
        fake.dialogTakes = 0.3
        let secrets = FilingSecrets(store: fake.store)
        let started = Date()
        async let first = Task.detached { secrets.read(.creditKey) }.value
        async let second = Task.detached { secrets.read(.creditKey) }.value
        async let third = Task.detached { secrets.read(.creditKey) }.value
        // While the dialog is up, a quiet read does not wait for it.
        try? await Task.sleep(for: .milliseconds(100))
        let quietStarted = Date()
        let quiet = await Task.detached { secrets.read(.creditKey, quietly: true) }.value
        #expect(quiet == nil && Date().timeIntervalSince(quietStarted) < 0.15)
        let all = await [first, second, third]
        #expect(all == ["sk-made-up", "sk-made-up", "sk-made-up"])
        #expect(fake.dialogs == 1 && fake.puts == 1 && Date().timeIntervalSince(started) < 2)
    }
}
