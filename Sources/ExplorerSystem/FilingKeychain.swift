import Foundation
import Security

/// What the filing assistant keeps secret, in the user's login Keychain (never in a file or in Explorer's
/// settings), under "Explorer filing".
///
/// The Keychain guards each item by the build of the program that saved it. To a newer build an older build's
/// item is a stranger's: reading it brings up the system's dialogs (they want the Mac's password, and their
/// default button allows one read only), and it can be neither changed nor deleted. So:
/// - every build keeps an item of its own (`FilingSecrets.Store.copies`), which it reads without any dialog;
///   an older build's item is read once, after an update, and what it held is kept as this build's own;
/// - the Keychain is asked for an item at most once in a run of the app, a refusal included (`FilingSecrets`);
/// - a quiet read never brings a dialog up.
public enum FilingKeychain {
    public enum Item: String, Sendable, CaseIterable {
        /// The key the user brought for a server of their choice.
        case ownKey = "Own key"
        /// The token that names this user's account with the credit service.
        case creditAccount = "Credit account"
        /// The key the credit service gave that account for asking the model.
        case creditKey = "Credit key"
    }

    static let service = "Explorer filing"
    static let shared = FilingSecrets(store: .copies(in: .loginKeychain(service: service), copy: KeychainItems.thisBuild, service: service))

    /// The item's value, or nil when there is none or it was refused. `quietly`: without ever bringing up the
    /// Keychain's dialog, for work nobody asked for just now; nil then also when the dialog would be needed.
    public static func read(_ item: Item, quietly: Bool = false) -> String? { shared.read(item, quietly: quietly) }

    /// Whether the item is there, without reading it: never a dialog.
    public static func has(_ item: Item) -> Bool { shared.has(item) }

    /// Keeps the value, or forgets it when nil. False when the Keychain refused.
    @discardableResult
    public static func save(_ value: String?, as item: Item) -> Bool { shared.save(value, as: item) }

    /// The person has just done something that needs the secrets (opened the sheet, pressed Suggest Places): an
    /// item they refused earlier may be asked for once more.
    public static func askAgain() { shared.askAgain() }
}

/// Secrets read from a store at most once each for as long as the app runs.
///
/// - A value or "there is none" is kept in memory after the first read; a save updates what is kept.
/// - A refusal (the dialog's Deny, or the dialog dismissed) is kept too: nothing asks again by itself, not a
///   look at the credit every few seconds either. `askAgain` forgets the refusals, for a person's own action.
/// - A read first tries without the dialog. Only when the store says the dialog is needed, and the read is not a
///   quiet one, is the person asked; a value that came that way is put into the store again, which keeps it as
///   this build's own: the next launch gets it without asking, whichever button was pressed.
/// - While one read waits on the dialog, another read of the same item waits for its answer instead of bringing
///   up a second dialog; a quiet read does not wait and gives nil.
public final class FilingSecrets: @unchecked Sendable {
    /// What one look into the store gave.
    public enum Looked: Sendable, Equatable {
        case found(String)
        case absent
        /// The person, or the store, said no.
        case refused
        /// Nothing was shown, and the value cannot be had without asking the person.
        case wouldAsk
    }

    public struct Store: Sendable {
        /// Reads the item. `asking` false: no dialog may come up; `.wouldAsk` when one would be needed.
        public var look: @Sendable (_ item: FilingKeychain.Item, _ asking: Bool) -> Looked
        /// Whether the item is there, told without reading it (never a dialog).
        public var exists: @Sendable (FilingKeychain.Item) -> Bool
        /// Keeps the value, or forgets the item when nil. False when the store refused.
        public var put: @Sendable (String?, FilingKeychain.Item) -> Bool

        public init(look: @escaping @Sendable (FilingKeychain.Item, Bool) -> Looked, exists: @escaping @Sendable (FilingKeychain.Item) -> Bool,
                    put: @escaping @Sendable (String?, FilingKeychain.Item) -> Bool) {
            self.look = look
            self.exists = exists
            self.put = put
        }
    }

    private enum Known {
        case value(String)
        case none
        case refused
    }

    let store: Store
    // The condition guards `known` and `asking`, and wakes the reads that wait for a dialog's answer.
    private let condition = NSCondition()
    private var known: [FilingKeychain.Item: Known] = [:]
    private var asking: Set<FilingKeychain.Item> = []
    /// Whether an item not read yet is there, as the store last said: the page asks at every redraw.
    private var there: [FilingKeychain.Item: Bool] = [:]

    public init(store: Store) {
        self.store = store
    }

    public func read(_ item: FilingKeychain.Item, quietly: Bool = false) -> String? {
        condition.lock()
        while true {
            if let known = known[item] {
                condition.unlock()
                if case .value(let value) = known { return value }
                return nil
            }
            guard asking.contains(item) else { break }
            // Someone is being asked about this item right now.
            if quietly {
                condition.unlock()
                return nil
            }
            condition.wait()
        }
        asking.insert(item)
        condition.unlock()

        var looked = store.look(item, false)
        var asked = false
        if looked == .wouldAsk, !quietly {
            looked = store.look(item, true)
            asked = true
        }
        // The dialog was needed and the person allowed the read: put again, the value is this build's own.
        if asked, case .found(let value) = looked { _ = store.put(value, item) }

        condition.lock()
        switch looked {
        case .found(let value): known[item] = .value(value)
        case .absent: known[item] = Known.none
        case .refused: known[item] = .refused
        case .wouldAsk: break          // a quiet read: the next read that may ask finds out
        }
        asking.remove(item)
        there[item] = nil
        condition.broadcast()
        condition.unlock()
        if case .found(let value) = looked { return value }
        return nil
    }

    public func has(_ item: FilingKeychain.Item) -> Bool {
        condition.lock()
        let known = known[item]
        let remembered = there[item]
        condition.unlock()
        switch known {
        case .value?, .refused?: return true
        case Known.none?: return false
        case nil:
            if let remembered { return remembered }
            // Asked of the store once, then remembered until a read or a save says more.
            let exists = store.exists(item)
            condition.lock()
            there[item] = exists
            condition.unlock()
            return exists
        }
    }

    @discardableResult
    public func save(_ value: String?, as item: FilingKeychain.Item) -> Bool {
        let kept = store.put(value, item)
        condition.lock()
        if kept {
            known[item] = value.flatMap { $0.isEmpty ? nil : Known.value($0) } ?? Known.none
        } else {
            known[item] = nil
        }
        there[item] = nil
        condition.unlock()
        return kept
    }

    public func askAgain() {
        condition.lock()
        for (item, state) in known {
            if case .refused = state { known[item] = nil }
        }
        condition.unlock()
    }
}

/// The items kept under one service in a Keychain, as plainly as the Keychain has them: the login Keychain in the
/// app, a stand-in in tests.
public struct KeychainItems: Sendable {
    public struct Entry: Sendable, Equatable {
        public var account: String
        /// When the item was last changed.
        public var changed: Date
        public var comment: String?

        public init(account: String, changed: Date, comment: String? = nil) {
            self.account = account
            self.changed = changed
            self.comment = comment
        }
    }

    /// Every item under the service, by what it is called, never by what it holds: no dialog.
    public var list: @Sendable () -> [Entry]
    /// What one item holds. `asking` false: no dialog may come up; `.wouldAsk` where one would be needed.
    public var read: @Sendable (_ account: String, _ asking: Bool) -> FilingSecrets.Looked
    /// Adds an item. False when the Keychain refused (one of that name is there already).
    public var add: @Sendable (_ account: String, _ value: String, _ label: String, _ comment: String?) -> Bool
    /// Deletes an item. False when the Keychain refused: another build's item cannot be deleted.
    public var delete: @Sendable (_ account: String) -> Bool

    public init(list: @escaping @Sendable () -> [Entry], read: @escaping @Sendable (String, Bool) -> FilingSecrets.Looked,
                add: @escaping @Sendable (String, String, String, String?) -> Bool, delete: @escaping @Sendable (String) -> Bool) {
        self.list = list
        self.read = read
        self.add = add
        self.delete = delete
    }
}

extension FilingSecrets.Store {
    /// The comment on an item that says "this secret was forgotten": it stands in for a delete where an older
    /// build's item cannot be deleted.
    static let forgotten = "forgotten"

    /// What `copy` (one build of the app) calls its own item for a secret: "Own key (3f9a1c…)". Items from before
    /// builds kept their own are called by the secret's name alone.
    static func ownAccount(_ item: FilingKeychain.Item, copy: String) -> String { "\(item.rawValue) (\(copy))" }

    /// Whether an item of that name holds this secret, whichever build's it is.
    static func holds(_ account: String, _ item: FilingKeychain.Item) -> Bool {
        account == item.rawValue || (account.hasPrefix(item.rawValue + " (") && account.hasSuffix(")"))
    }

    /// Secrets kept as an item of this build's own beside whatever older builds left.
    ///
    /// - A look reads this build's own item, which needs no dialog. Where there is none, it is the newest item
    ///   another build left: that one may need the dialog, once; `FilingSecrets` then puts the value back, which
    ///   makes this build's own item.
    /// - A put replaces this build's own item and deletes the others where the Keychain lets it: it does once
    ///   the person chose Always Allow for this build, and otherwise refuses without a dialog, so that the older
    ///   items stay behind, guarded as before. An older build's item is never changed in place: the Keychain
    ///   would allow that silently, and from then on ask the build that saved it for its own item.
    /// - Forgetting a secret deletes what can be deleted; where an older item stays, this build keeps an item
    ///   marked as forgotten, which every later look takes for "there is none".
    public static func copies(in items: KeychainItems, copy: String, service: String) -> FilingSecrets.Store {
        @Sendable func kept(_ item: FilingKeychain.Item) -> (own: KeychainItems.Entry?, others: [KeychainItems.Entry]) {
            let all = items.list().filter { holds($0.account, item) }
            let own = ownAccount(item, copy: copy)
            // The newest first: the build before this one, or a later one this Mac also ran.
            return (all.first { $0.account == own }, all.filter { $0.account != own }.sorted { $0.changed > $1.changed })
        }
        return FilingSecrets.Store(
            look: { item, asking in
                let (own, others) = kept(item)
                guard let entry = own ?? others.first else { return .absent }
                if entry.comment == forgotten { return .absent }
                let quiet = items.read(entry.account, false)
                return quiet == .wouldAsk && asking ? items.read(entry.account, true) : quiet
            },
            exists: { item in
                let (own, others) = kept(item)
                guard let entry = own ?? others.first else { return false }
                return entry.comment != forgotten
            },
            put: { value, item in
                let (own, others) = kept(item)
                let account = ownAccount(item, copy: copy)
                if own != nil, !items.delete(account) { return false }
                let label = "\(service): \(item.rawValue)"
                guard let value, !value.isEmpty else {
                    let left = others.filter { !items.delete($0.account) }
                    return left.isEmpty || items.add(account, "-", label, forgotten)
                }
                guard items.add(account, value, label, nil) else { return false }
                for other in others { _ = items.delete(other.account) }
                return true
            })
    }
}

extension KeychainItems {
    /// A name for this build of the app that no other build shares: the start of its code's hash, which is how
    /// the Keychain itself tells one build from another. "unsigned" where the running code has no signature.
    public static let thisBuild: String = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return "unsigned" }
        var fixed: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &fixed) == errSecSuccess, let fixed else { return "unsigned" }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(fixed, [], &information) == errSecSuccess,
              let hash = (information as? [String: Any])?[kSecCodeInfoUnique as String] as? Data, !hash.isEmpty else { return "unsigned" }
        return hash.prefix(6).map { String(format: "%02x", $0) }.joined()
    }()

    /// Runs `body` with the login Keychain's dialog switched off for the whole process: what would need the
    /// dialog fails instead of showing it.
    static func withoutDialog<Value>(_ body: () -> Value) -> Value { QuietKeychain.switch.withoutDialog(body) }

    /// The user's login Keychain, generic passwords under `service`.
    public static func loginKeychain(service: String) -> KeychainItems {
        @Sendable func match(_ account: String) -> [String: Any] {
            [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        }
        // One read at a time: a read that must not ask switches the dialog off for the whole process while it
        // runs, which a read that may ask must not run into.
        let reading = NSLock()
        return KeychainItems(
            list: {
                // Attributes only: what an item is called is not guarded, only what it holds.
                let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                            kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
                var found: CFTypeRef?
                guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let entries = found as? [[String: Any]] else { return [] }
                return entries.compactMap { entry in
                    guard let account = entry[kSecAttrAccount as String] as? String else { return nil }
                    return Entry(account: account, changed: entry[kSecAttrModificationDate as String] as? Date ?? .distantPast,
                                 comment: entry[kSecAttrComment as String] as? String)
                }
            },
            read: { account, asking in
                var query = match(account)
                query[kSecReturnData as String] = true
                query[kSecMatchLimit as String] = kSecMatchLimitOne
                let asked = query as CFDictionary
                var found: CFTypeRef?
                let status: OSStatus
                if asking {
                    reading.lock()
                    defer { reading.unlock() }
                    status = SecItemCopyMatching(asked, &found)
                } else {
                    // Without the dialog: the read fails where the person would have to be asked. That is said
                    // with the login Keychain's own switch for the whole process; what a query can say about
                    // authentication (`kSecUseAuthenticationUI`, an `LAContext`) is for the Keychain of newer
                    // items and is not obeyed by this dialog (seen on macOS 26: the dialog came up all the
                    // same). While another read waits on the dialog this one does not wait: the value is not to
                    // be had quietly just now.
                    guard reading.try() else { return .wouldAsk }
                    defer { reading.unlock() }
                    status = withoutDialog { SecItemCopyMatching(asked, &found) }
                }
                switch status {
                case errSecSuccess:
                    let value = (found as? Data).map { String(decoding: $0, as: UTF8.self) } ?? ""
                    return value.isEmpty ? .absent : .found(value)
                case errSecItemNotFound:
                    return .absent
                default:
                    // Whatever the Keychain calls it (a quiet read of another build's item fails as "not
                    // correct", -25293): asked, it is a no; unasked, it would have had to ask.
                    return asking ? .refused : .wouldAsk
                }
            },
            add: { account, value, label, comment in
                var adding = match(account)
                adding[kSecValueData as String] = Data(value.utf8)
                adding[kSecAttrLabel as String] = label
                if let comment { adding[kSecAttrComment as String] = comment }
                return SecItemAdd(adding as CFDictionary, nil) == errSecSuccess
            },
            delete: { account in
                let status = SecItemDelete(match(account) as CFDictionary)
                return status == errSecSuccess || status == errSecItemNotFound
            })
    }
}

/// The login Keychain's switch for its dialog: off, a read that would need the dialog fails instead of showing it.
/// The switch is the process's, from the Keychain's older interface, which the system marks as deprecated and has
/// not replaced for items a dialog guards; it is reached through a protocol so that the one deliberate use does
/// not show as a warning at every build.
private protocol KeychainDialogSwitch: Sendable {
    func withoutDialog<Value>(_ body: () -> Value) -> Value
}

private enum QuietKeychain {
    static let `switch`: any KeychainDialogSwitch = LoginKeychainSwitch()
}

private struct LoginKeychainSwitch: KeychainDialogSwitch {
    @available(macOS, deprecated: 10.10)
    func withoutDialog<Value>(_ body: () -> Value) -> Value {
        var allowed: DarwinBoolean = true
        SecKeychainGetUserInteractionAllowed(&allowed)
        SecKeychainSetUserInteractionAllowed(false)
        defer { SecKeychainSetUserInteractionAllowed(allowed.boolValue) }
        return body()
    }
}
