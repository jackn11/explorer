import Foundation

/// How long a copy still has to go, worked out from how fast it has been going, in the words of Finder's
/// progress window ("About 5 seconds", "About a minute", "About 3 minutes").
///
/// The speed is the average over the last ten seconds, so one slow moment does not throw the number about,
/// and nothing is said for the first two seconds: until then the line reads "Estimating time remaining…",
/// as Finder's does.
public struct TimeRemaining: Sendable {
    private var samples: [(time: TimeInterval, bytes: Int64)] = []

    /// How far back the speed is measured, and how long must have been watched before anything is said.
    public static let window: TimeInterval = 10
    public static let warmUp: TimeInterval = 2

    public init() {}

    /// Notes how much is done at a moment (seconds on any clock that only goes forward).
    public mutating func note(bytesDone: Int64, at time: TimeInterval) {
        // A count that went down is another copy's: start again.
        if let last = samples.last, bytesDone < last.bytes || time < last.time { samples.removeAll() }
        samples.append((time, bytesDone))
        // Keep the last ten seconds, and always the sample just before them, so the speed spans the window.
        while samples.count > 2, time - samples[1].time >= Self.window { samples.removeFirst() }
    }

    /// The seconds left until `bytesTotal` is reached at the speed of the last ten seconds. Nil while too
    /// little has been watched, or nothing moved.
    public func secondsLeft(bytesTotal: Int64) -> TimeInterval? {
        guard let first = samples.first, let last = samples.last else { return nil }
        let elapsed = last.time - first.time
        let moved = last.bytes - first.bytes
        guard elapsed >= Self.warmUp, moved > 0 else { return nil }
        let left = max(0, bytesTotal - last.bytes)
        return Double(left) / (Double(moved) / elapsed)
    }

    /// Finder's words for a time left (its U20 to U26.1). Seconds go in steps of five; from a minute and a
    /// half on, whole minutes; then hours and days the same way.
    public static func words(for seconds: TimeInterval) -> String {
        let seconds = max(0, seconds)
        if seconds < 57.5 {
            let rounded = max(5, Int((seconds / 5).rounded()) * 5)
            return "About \(rounded) seconds"
        }
        if seconds < 90 { return "About a minute" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "About \(minutes) minutes" }
        if seconds < 90 * 60 { return "About an hour" }
        let hours = Int((seconds / 3600).rounded())
        if hours < 24 { return "About \(hours) hours" }
        if seconds < 36 * 3600 { return "About a day" }
        return "About \(Int((seconds / 86400).rounded())) days"
    }

    /// What Finder's line says while nothing can be said yet (PW2).
    public static let estimating = "Estimating time remaining…"
}
