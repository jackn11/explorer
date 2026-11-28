import Foundation

/// The Locked box of Get Info, read and set for one item.
///
/// A locked item cannot be renamed, so it cannot be moved either: a lock the user agreed to pass over is
/// taken off for the move and put back on the item where it ends up, which is how Finder leaves a locked
/// item in the Trash (it is still locked there, and Empty Trash says so).
public enum FileLocks {
    /// True when the item is locked now (read from the disk, never from a value the URL remembers).
    public static func isLocked(_ url: URL) -> Bool {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        return (try? fresh.resourceValues(forKeys: [.isUserImmutableKey]))?.isUserImmutable ?? false
    }

    /// Locks or unlocks the item. False when that was refused.
    @discardableResult
    public static func set(_ locked: Bool, on url: URL) -> Bool {
        var target = url
        var values = URLResourceValues()
        values.isUserImmutable = locked
        do {
            try target.setResourceValues(values)
            return true
        } catch {
            return false
        }
    }
}

/// What has to be asked or said before items go to the Trash, worked out first: the questions are then
/// Explorer's own, in Finder's words, and whoever moves the items afterwards (Finder, through its delete
/// event, or the system's call) never has a reason to ask anything.
///
/// Finder's rules, reproduced: a locked item is asked about; an item in iCloud Drive leaves every device,
/// which is said first unless Finder's warning for it is off; an item on a disk that cannot be written
/// stays.
///
/// Whether a disk keeps a Trash at all (most servers do not) is not worked out here. Foundation's call for
/// it (`url(for: .trashDirectory, in:appropriateFor:create:)`) says "not supported" for a disk on which
/// moving to the Trash works (seen 2026-11-26 on a disk image attached out of sight), so it cannot be
/// believed beforehand. The move itself says it (`FileOperations.TrashResult.withoutTrash`), and the
/// question about removing for good is asked then.
public struct TrashPlan: Sendable, Equatable {
    /// Go to the Trash as they are.
    public var plain: [URL] = []
    /// Locked: each is asked about, and goes only with the user's yes.
    public var locked: [URL] = []
    /// On a disk nothing can be written to: they stay, and that is said.
    public var onReadOnlyDisk: [URL] = []
    /// Those of `plain` and `locked` that are kept in iCloud Drive.
    public var inCloud: [URL] = []

    public init() {}

    /// The items that go to the Trash when every question is answered with yes, in the order given.
    public var bound: [URL] {
        let going = Set(plain).union(locked)
        return order.filter { going.contains($0) }
    }
    private var order: [URL] = []

    /// How the facts about an item are found. The app's reads the disk (`system`); a test answers from
    /// memory, so that nothing of the user's is asked about.
    public struct Probe: Sendable {
        public var isLocked: @Sendable (URL) -> Bool
        public var isOnReadOnlyDisk: @Sendable (URL) -> Bool
        public var isInCloud: @Sendable (URL) -> Bool

        public init(isLocked: @escaping @Sendable (URL) -> Bool, isOnReadOnlyDisk: @escaping @Sendable (URL) -> Bool,
                    isInCloud: @escaping @Sendable (URL) -> Bool) {
            self.isLocked = isLocked
            self.isOnReadOnlyDisk = isOnReadOnlyDisk
            self.isInCloud = isInCloud
        }

        /// The disk's own answers.
        public static let system = Probe(
            isLocked: FileLocks.isLocked,
            isOnReadOnlyDisk: { url in
                var fresh = url
                fresh.removeAllCachedResourceValues()
                return (try? fresh.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? false
            },
            isInCloud: { url in
                var fresh = url
                fresh.removeAllCachedResourceValues()
                return (try? fresh.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem ?? false
            })

        /// Locks are read from the disk; every disk is taken to be writable and nothing to be in iCloud.
        /// For tests, which work in scratch folders.
        public static let locksOnly = Probe(isLocked: FileLocks.isLocked, isOnReadOnlyDisk: { _ in false }, isInCloud: { _ in false })
    }

    /// Sorts the items by what has to happen first. Reads the disk: call it off the main thread.
    public static func make(for items: [URL], probe: Probe = .system) -> TrashPlan {
        var plan = TrashPlan()
        plan.order = items
        for item in items {
            if probe.isOnReadOnlyDisk(item) {
                plan.onReadOnlyDisk.append(item)
            } else {
                if probe.isLocked(item) { plan.locked.append(item) } else { plan.plain.append(item) }
                if probe.isInCloud(item) { plan.inCloud.append(item) }
            }
        }
        return plan
    }
}
