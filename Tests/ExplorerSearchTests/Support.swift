import CoreServices
import Foundation
import MachO
import Synchronization
import Testing
@testable import ExplorerSearch

/// Parent of the suites that put Spotlight to work with queries of their own (counts against mdfind, the
/// runner's behaviour, queries with two hundred thousand results). `.serialized` covers the suites nested
/// in it, so those tests run one at a time.
///
/// Why: run all at once, these tests get in each other's way. Queries with two hundred thousand results
/// keep Spotlight busy for seconds, in which a small query that another test times, or holds the main
/// thread for, takes seconds instead of milliseconds; the measurements of time and memory read whatever
/// else is going on; and two tests cannot both hold the main thread still. One at a time the tests
/// behave the same every run.
///
/// Outside it, and so running in parallel: the suites that only build strings and read property lists,
/// and the live tests, which spend their time waiting for Spotlight to index a few new files. The live
/// tests and the tests in here take turns, though (`SpotlightLoad`).
@Suite(.serialized, SpotlightLoadScope(.heavy)) struct SpotlightTests {}

/// Keeps two kinds of tests from running at the same time: the ones that load Spotlight with large
/// queries (`heavy`, one at a time), and the ones that wait for Spotlight to index new files (`light`, any
/// number together).
///
/// Why: while the large-query tests run, Spotlight indexes nothing new. Seen three runs in a row: the
/// files the live tests had made were all reported after 42 to 44 seconds, which is how long the
/// large-query tests take, where they are reported after 2 seconds when nothing else is going on. The
/// live tests go first when both kinds are waiting: they are short.
actor SpotlightLoad {
    enum Kind: Sendable { case heavy, light }

    static let shared = SpotlightLoad()

    private var lightInside = 0
    private var heavyInside = false
    private var lightWaiting: [CheckedContinuation<Void, Never>] = []
    private var heavyWaiting: [CheckedContinuation<Void, Never>] = []

    /// Returns when a test of this kind may run. Whoever is made to wait is counted as inside by the one
    /// that wakes it.
    func enter(_ kind: Kind) async {
        switch kind {
        case .light:
            if heavyInside {
                await withCheckedContinuation { lightWaiting.append($0) }
            } else {
                lightInside += 1
            }
        case .heavy:
            if heavyInside || lightInside > 0 {
                await withCheckedContinuation { heavyWaiting.append($0) }
            } else {
                heavyInside = true
            }
        }
    }

    func leave(_ kind: Kind) {
        switch kind {
        case .light:
            lightInside -= 1
            if lightInside == 0, !heavyWaiting.isEmpty {
                heavyInside = true
                heavyWaiting.removeFirst().resume()
            }
        case .heavy:
            if !lightWaiting.isEmpty {
                heavyInside = false
                lightInside = lightWaiting.count
                for waiting in lightWaiting { waiting.resume() }
                lightWaiting.removeAll()
            } else if !heavyWaiting.isEmpty {
                heavyWaiting.removeFirst().resume()
            } else {
                heavyInside = false
            }
        }
    }
}

/// Puts every test of the suite it is applied to (and of the suites nested in it) under `SpotlightLoad`.
struct SpotlightLoadScope: TestTrait, SuiteTrait, TestScoping {
    let kind: SpotlightLoad.Kind
    var isRecursive: Bool { true }

    init(_ kind: SpotlightLoad.Kind) {
        self.kind = kind
    }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        await SpotlightLoad.shared.enter(kind)
        do {
            try await function()
        } catch {
            await SpotlightLoad.shared.leave(kind)
            throw error
        }
        await SpotlightLoad.shared.leave(kind)
    }
}

/// True when the search tests have this process to themselves. Only then may a test hold the main thread
/// for seconds: UI tests wait on the main thread, three seconds at most for most of what they wait for.
///
/// Today `swift test` builds every test target of this package as a bundle of its own and runs them one
/// after the other, each in its own process, so this is always true. Should the targets ever be linked
/// into one bundle (the image this process runs would then not be called ExplorerSearchTests), the one
/// test that holds the main thread for long steps aside.
let theSearchTestsHaveThisProcessToThemselves: Bool = (0..<_dyld_image_count()).contains { index in
    _dyld_get_image_name(index).map { String(cString: $0).hasSuffix("/ExplorerSearchTests") } ?? false
}

/// How long a test waits for Spotlight to report something a test has just done to a file.
///
/// A new file is usually reported 1 to 2 seconds after it is made, and a removal after about
/// 1 second. But every so often a new file takes a good deal longer: sampled with one live query and a new
/// file every 8 to 10 seconds, 41 of 50 files were reported after 0.3 to 2.4 s and the other 9 after 13.7
/// to 29.8 s (the 50 removals all after 1.1 s). A limit of 30 seconds therefore fails by a hair now and
/// then, and while the Mac is busy with other work Spotlight has been seen to fall further
/// behind still. Two minutes leaves room for both.
let livePatience = Duration.seconds(120)

/// Whether Spotlight is keeping up with new files at this moment, asked of Apple's own `mdfind` with no
/// code of this module in between.
///
/// When the Mac is busy with other work Spotlight has been seen to index nothing new for two to three
/// minutes (for instance while other tests make files by the ten thousand). A live test started in such a moment would say nothing about the runner.
/// So every live test first waits here until a file made a moment ago is found, and fails with a plain
/// statement if that takes longer than `limit`.
actor SpotlightIndex {
    static let shared = SpotlightIndex()

    /// Spotlight did not index a new file in time.
    struct Behind: Error, CustomStringConvertible {
        let description: String
    }

    private var lastKeptUp: ContinuousClock.Instant?
    private var lastFailure: (at: ContinuousClock.Instant, error: Behind)?
    private var check: Task<Duration, any Error>?

    /// Returns how long Spotlight took to find a new file (zero when it was seen keeping up within the
    /// last 15 seconds). Tests that ask at the same moment share one check. A failure is remembered for
    /// half a minute, so that tests which start right after one that waited in vain say so at once.
    @discardableResult
    func waitUntilKeepingUp(limit: Duration = .seconds(240)) async throws -> Duration {
        if let lastKeptUp, ContinuousClock.now - lastKeptUp < .seconds(15) { return .zero }
        if let lastFailure, ContinuousClock.now - lastFailure.at < .seconds(30) { throw lastFailure.error }
        if let check { return try await check.value }
        let running = Task { try await Self.findANewFile(within: limit) }
        check = running
        defer { check = nil }
        do {
            let took = try await running.value
            lastKeptUp = .now
            return took
        } catch let error as Behind {
            lastFailure = (.now, error)
            throw error
        }
    }

    /// Makes a file in a scratch folder of its own and asks mdfind for it once a second.
    private static func findANewFile(within limit: Duration) async throws -> Duration {
        let scratch = try ScratchFolder()
        defer { scratch.remove() }
        let name = "\(scratch.word) canary.txt"
        try scratch.create(name)
        let started = ContinuousClock.now
        while ContinuousClock.now - started < limit {
            if (try? await Mdfind.count(literal: "kMDItemFSName == \"\(name)\"", in: scratch.path)) == 1 {
                return ContinuousClock.now - started
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw Behind(description: """
            Spotlight did not index a new file within \(limit): it is behind (the Mac is busy with other work), \
            and the live tests can say nothing about the runner until it has caught up
            """)
    }
}

/// Waits until what a live runner has delivered satisfies `condition`, and returns how long that took.
/// When `patience` runs out first the test ends there, saying what the runner did deliver and what
/// Apple's own `mdfind` finds in the folder at that moment: that tells a Spotlight which has fallen behind
/// from a runner which missed something.
@discardableResult
func waitFor(_ what: String, in log: EventLog, _ scratch: ScratchFolder, patience: Duration = livePatience,
             sourceLocation: SourceLocation = #_sourceLocation,
             until condition: @Sendable (EventLog) -> Bool) async throws -> Duration {
    let started = ContinuousClock.now
    let arrived = await log.wait(patience, until: condition)
    if !arrived {
        let inTheIndex = (try? await Mdfind.count(literal: "(** = \"\(scratch.word)*\"cdw)", in: scratch.path)).map { "\($0)" } ?? "?"
        let delivered = "added \(log.added.count), changed \(log.changed.count), removed \(log.removed.count), now holding \(log.currentPaths.count)"
        try #require(arrived, """
            Waited for \(what): not within \(patience). The runner delivered: \(delivered). \
            mdfind finds \(inTheIndex) file(s) with this test's word in its folder now.
            """, sourceLocation: sourceLocation)
    }
    return ContinuousClock.now - started
}

/// System folders on the sealed system volume: their contents do not change between two runs of a query,
/// and nothing in them is personal. (Seven corners of /System/Library are kept on the data volume instead:
/// caches, downloaded assets, speech voices. Spotlight holds ten items in them, all under Speech.)
enum SystemFolders {
    static let applications = "/System/Applications"
    static let coreServices = "/System/Library/CoreServices"
    /// Tens of thousands of items: enough for a query to still be gathering when a test acts on it.
    static let frameworks = "/System/Library/Frameworks"
    /// Some two hundred thousand items.
    static let library = "/System/Library"
}

/// Carries a value that is not `Sendable` between threads, for tests that hand engine objects around on
/// purpose (posting a notification for a query from another thread, holding a weak reference).
final class Unchecked<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

/// A value several threads read and change, for tests (a `Mutex` cannot itself be captured by a closure
/// that outlives the test function's scope).
final class Locked<Value: Sendable>: Sendable {
    private let mutex: Mutex<Value>
    init(_ value: Value) { mutex = Mutex(value) }
    var value: Value { mutex.withLock { $0 } }
    func change(_ body: @Sendable (inout Value) -> Void) { mutex.withLock { body(&$0) } }
}

/// A weak reference to an engine object, to see whether it has been released.
final class WeakReference<Object: AnyObject>: @unchecked Sendable {
    weak var object: Object?
}

/// Collects a runner's events for a test to wait on. The runner calls `record` on its own queue; the test
/// reads from wherever it runs.
final class EventLog: Sendable {
    struct Entry: Sendable {
        let event: SpotlightEvent
        let time: ContinuousClock.Instant
        /// The label of the dispatch queue the handler was called on.
        let queueLabel: String
        let onMainThread: Bool
    }

    private let entries = Mutex<[Entry]>([])

    /// The handler to give a runner.
    var handler: SpotlightQueryRunner.Handler {
        { [self] event in record(event) }
    }

    func record(_ event: SpotlightEvent) {
        let entry = Entry(event: event, time: .now, queueLabel: String(cString: __dispatch_queue_get_label(nil)),
                          onMainThread: Thread.isMainThread)
        entries.withLock { $0.append(entry) }
    }

    var all: [Entry] { entries.withLock { $0 } }
    var events: [SpotlightEvent] { all.map(\.event) }
    var count: Int { entries.withLock { $0.count } }

    var hasFinished: Bool { events.contains(.finishedGathering) }

    /// Every result reported as added, in order of arrival.
    var added: [SpotlightResult] {
        events.flatMap { event -> [SpotlightResult] in
            if case .added(let results) = event { return results }
            return []
        }
    }

    var changed: [SpotlightChange] {
        events.flatMap { event -> [SpotlightChange] in
            if case .changed(let changes) = event { return changes }
            return []
        }
    }

    var removed: [String] {
        events.flatMap { event -> [String] in
            if case .removed(let paths) = event { return paths }
            return []
        }
    }

    /// The paths that are results right now according to the events so far: added, moved by changes, minus
    /// removed.
    var currentPaths: Set<String> {
        var paths = Set<String>()
        for event in events {
            switch event {
            case .added(let results): paths.formUnion(results.map(\.path))
            case .changed(let changes):
                for change in changes {
                    paths.remove(change.previousPath)
                    paths.insert(change.result.path)
                }
            case .removed(let gone): paths.subtract(gone)
            case .finishedGathering, .failed: break
            }
        }
        return paths
    }

    /// The results as they stand right now according to the events so far, by path: each as it was last
    /// reported (added, or changed since).
    var currentResults: [String: SpotlightResult] {
        var results: [String: SpotlightResult] = [:]
        for event in events {
            switch event {
            case .added(let added):
                for result in added { results[result.path] = result }
            case .changed(let changes):
                for change in changes {
                    results[change.previousPath] = nil
                    results[change.result.path] = change.result
                }
            case .removed(let gone):
                for path in gone { results[path] = nil }
            case .finishedGathering, .failed: break
            }
        }
        return results
    }

    /// Waits until `condition` holds for the events so far, looking every 20 ms. False when `timeout`
    /// passes first.
    func wait(_ timeout: Duration, until condition: @Sendable (EventLog) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition(self) {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}

/// Runs a request until the first results are all in, stops it, and returns what was delivered.
func gather(_ request: SpotlightRequest, timeout: Duration = .seconds(60),
            sourceLocation: SourceLocation = #_sourceLocation) async throws -> EventLog {
    let runner = try SpotlightQueryRunner(request)
    let log = EventLog()
    runner.start(log.handler)
    let finished = await log.wait(timeout) { $0.hasFinished }
    runner.stop()
    #expect(finished, "the query did not finish gathering within \(timeout)", sourceLocation: sourceLocation)
    return log
}

/// A raw query in one folder, with nothing added to it.
func rawRequest(_ query: String, in folder: String, attributes: [String] = []) -> SpotlightRequest {
    SpotlightRequest(rawQuery: query, scopes: [folder], appliesFinderFilter: false, attributes: attributes)
}

/// Apple's own command-line search, as the reference to compare counts with.
enum Mdfind {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// `mdfind -literal -count -onlyin <folder> <raw>`: the raw string run as the engine reads it.
    /// (Without `-literal`, mdfind first reads its argument as typed text.)
    static func count(literal raw: String, in folder: String) async throws -> Int {
        try await run(["-literal", "-count", "-onlyin", folder, raw])
    }

    /// `mdfind -interpret -count -onlyin <folder> <text>`: the text read as if typed into Spotlight.
    static func count(interpreting text: String, in folder: String) async throws -> Int {
        try await run(["-interpret", "-count", "-onlyin", folder, text])
    }

    /// `mdfind -interpret -onlyin <folder> <text>`: the paths of what the text finds, read as if typed into
    /// Spotlight. They go to a file of the test's own, read when mdfind has ended (a pipe nobody reads
    /// while mdfind writes would stop it once the pipe is full).
    static func paths(interpreting text: String, in folder: String) async throws -> [String] {
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("explorer-tests-mdfind-\(UUID().uuidString).txt")
        guard FileManager.default.createFile(atPath: file.path, contents: nil), let output = FileHandle(forWritingAtPath: file.path) else {
            throw Failure(description: "no file for mdfind's output")
        }
        defer { try? FileManager.default.removeItem(at: file) }
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
            process.arguments = ["-interpret", "-onlyin", folder, text]
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        try? output.close()
        guard status == 0, let data = FileManager.default.contents(atPath: file.path) else {
            throw Failure(description: "mdfind -interpret -onlyin \(folder) gave status \(status)")
        }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter { $0.hasPrefix("/") }
    }

    /// `mdfind -count -onlyin <folder> <argument>` with neither flag: mdfind decides how to read it.
    static func count(unflagged argument: String, in folder: String) async throws -> Int {
        try await run(["-count", "-onlyin", folder, argument])
    }

    /// Runs mdfind and waits for it without holding a thread: dozens of these run at once, and the tests
    /// share a small pool of threads.
    private static func run(_ arguments: [String]) async throws -> Int {
        let output = Pipe()
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
            process.arguments = arguments
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        // The count is a few bytes, long since written; mdfind has exited, so this does not wait.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard status == 0, let count = Int(text.split(separator: "\n").last ?? "") else {
            throw Failure(description: "mdfind \(arguments.dropLast().joined(separator: " ")) gave status \(status), output \"\(text.prefix(80))\"")
        }
        return count
    }
}

/// Runs `body` for every element, a few at a time, and returns what it returned in the elements' order.
/// (One test function with a loop instead of a test with arguments: scripts/test.sh counts started
/// against finished tests, and a test with arguments logs a "started" line per argument but no matching
/// end line.)
func forEach<Element: Sendable, Outcome: Sendable>(_ elements: [Element], atMost limit: Int = 6,
                                                   _ body: @escaping @Sendable (Element) async throws -> Outcome) async throws -> [Outcome] {
    try await withThrowingTaskGroup(of: (Int, Outcome).self) { group in
        var outcomes = [Outcome?](repeating: nil, count: elements.count)
        var next = 0
        func startOne() {
            guard next < elements.count else { return }
            let index = next, element = elements[index]
            next += 1
            group.addTask { (index, try await body(element)) }
        }
        for _ in 0..<limit { startOne() }
        while let (index, outcome) = try await group.next() {
            outcomes[index] = outcome
            startOne()
        }
        return outcomes.compactMap { $0 }
    }
}

/// Runs `body` on a thread of its own and hands back what it returns. For the parts of a test that must
/// not wait their turn on the few threads the tests share (holding the main thread still for a measured
/// moment, calling something that blocks).
func onAThreadOfItsOwn<Value: Sendable>(_ body: @escaping @Sendable () -> Value) async -> Value {
    await withCheckedContinuation { continuation in
        Thread.detachNewThread { continuation.resume(returning: body()) }
    }
}

/// Holds the main thread still while `body` runs on the calling thread (never the main one), for at most
/// `limit` seconds. Returns what `body` returned and whether the main thread was held the whole time: it
/// was let go by this function after `body`, not by the time limit during it. Nil when the main thread
/// could not be taken within a minute.
func withTheMainThreadHeld<Value>(atMost limit: Double, _ body: () -> Value) -> (value: Value, heldThroughout: Bool)? {
    let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), free = DispatchSemaphore(value: 0)
    let releasedInTime = Flag()
    DispatchQueue.main.async {
        held.signal()
        if release.wait(timeout: .now() + limit) == .success { releasedInTime.set() }
        free.signal()
    }
    guard held.wait(timeout: .now() + 60) == .success else {
        release.signal()
        return nil
    }
    let value = body()
    release.signal()
    _ = free.wait(timeout: .now() + 10)
    return (value, releasedInTime.isSet)
}

/// A switch a handler on one thread flips and a test on another reads.
final class Flag: Sendable {
    private let value = Atomic<Bool>(false)
    var isSet: Bool { value.load(ordering: .acquiring) }
    func set() { value.store(true, ordering: .releasing) }
}

/// A folder Spotlight indexes, for tests that need new files to be found: `/Users/Shared/explorer-tests-<uuid>`
/// (the temporary directory is not indexed). The name is what `scripts/mac-clean.sh` looks for.
///
/// Every test that makes one removes it in a `defer` right after making it, which also keeps the folder
/// in being until the test's last line; letting go of the object removes it as well, should a test forget.
final class ScratchFolder: Sendable {
    let path: String
    /// A word no other file on the Mac has in its name: every file a test creates starts with it.
    let word: String

    init() throws {
        let id = UUID().uuidString.lowercased()
        path = "/Users/Shared/explorer-tests-\(id)"
        word = "xq" + id.replacingOccurrences(of: "-", with: "").prefix(10)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
    }

    deinit {
        remove()
    }

    /// A scratch folder for a live test, handed over once Spotlight is seen to be keeping up with new
    /// files (`SpotlightIndex`).
    static func forALiveTest() async throws -> ScratchFolder {
        try await SpotlightIndex.shared.waitUntilKeepingUp()
        return try ScratchFolder()
    }

    /// Removes the folder and everything in it. Harmless when it is already gone.
    func remove() {
        try? FileManager.default.removeItem(atPath: path)
    }

    func file(_ name: String) -> String {
        (path as NSString).appendingPathComponent(name)
    }

    /// Creates a small text file and returns its path.
    @discardableResult
    func create(_ name: String, contents: String = "explorer test file") throws -> String {
        let target = file(name)
        try Data(contents.utf8).write(to: URL(fileURLWithPath: target))
        return target
    }

    /// Creates a small text file whose creation and modification dates lie `days` days back from now.
    @discardableResult
    func create(_ name: String, daysOld days: Double) throws -> String {
        let target = try create(name)
        let date = Date(timeIntervalSinceNow: -days * 86_400)
        try FileManager.default.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: target)
        return target
    }

    /// Creates an empty folder and returns its path.
    @discardableResult
    func createFolder(_ name: String) throws -> String {
        let target = file(name)
        try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: false)
        return target
    }

    /// Gives a file a "last opened" date without opening it. The system records that date in the
    /// extended attribute `com.apple.lastuseddate#PS` (seconds and nanoseconds since 1970) when a
    /// document is opened, and Spotlight reports it as `kMDItemLastUsedDate`. No public call sets it
    /// short of opening the file in an application, which a test must not do; if a later macOS keeps
    /// the date elsewhere, the tests that use this say so by finding nothing.
    func setLastOpened(_ date: Date, of path: String) throws {
        let stamp = timespec(tv_sec: Int(date.timeIntervalSince1970.rounded(.down)), tv_nsec: 0)
        let status = withUnsafeBytes(of: stamp) { bytes in
            setxattr(path, "com.apple.lastuseddate#PS", bytes.baseAddress, bytes.count, 0, 0)
        }
        if status != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Gives a file one of the seven colour labels (the Finder label from before tags), through the
    /// public resource value. It adds no tag name to the file's own list of tags.
    func setLabel(_ number: Int, of path: String) throws {
        var url = URL(fileURLWithPath: path)
        var values = URLResourceValues()
        values.labelNumber = number
        try url.setResourceValues(values)
    }
}

/// Seconds between two instants, for printing.
func seconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
}
