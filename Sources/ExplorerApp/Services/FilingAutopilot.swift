import ExplorerCore
import ExplorerSystem
import Foundation

/// Suggest Places without pressing it: once the user has given a key or bought credit and left "Suggest automatically for new
/// files" ticked, Explorer looks at the top of Downloads and the Desktop once a minute and asks about files and
/// folders it has not asked about before, once they have not changed for two minutes (a download still arriving is left alone).
/// Their suggestions wait in To Review, and nothing moves until the user files them. Without a key or credit, or
/// with the box unticked, nothing is ever sent.
///
/// Each run is kept in Filing Runs like any other. A run that fails (a refused key, no credit left, no network) pauses the
/// asking for half an hour, so a fault never turns into a request a minute.
@MainActor public final class FilingAutopilot {
    public nonisolated static let checkEvery: Duration = .seconds(60)
    /// How long a file must be left unchanged before it is asked about.
    public nonisolated static let settled: TimeInterval = 120
    /// At most this many files a run; the rest wait for the next look.
    public nonisolated static let mostPerRun = 200
    public nonisolated static let pauseAfterFailure: TimeInterval = 30 * 60
    /// Posted when suggestions were added, so a Filing page shows them. Its object is the `ProposalStore` they
    /// were added to.
    public nonisolated static let proposalsChanged = Notification.Name("ExplorerFilingProposalsChanged")

    /// Endings of files that are still being downloaded or written.
    nonisolated static let unfinished: Set<String> = ["crdownload", "download", "part", "partial", "tmp", "opdownload"]

    let filing: FilingRecords
    let asking: FilingAsking
    private var loop: Task<Void, Never>?
    private(set) var running: Task<FilingRun?, Never>?
    /// Files asked about since launch (their path and when they last changed), answered or not: never asked again.
    private var asked: Set<String> = []
    private(set) var pausedUntil: Date?
    /// What went wrong with the last run, for the Filing page.
    public private(set) var lastFailure: String?

    public init(filing: FilingRecords, asking: FilingAsking) {
        self.filing = filing
        self.asking = asking
    }

    /// Starts looking, first a minute from now (not while the app is starting).
    public func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.checkEvery)
                guard let self else { return }
                await self.check()
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        running?.cancel()
    }

    /// One look: asks about the loose files that are new and settled. Nil when nothing was asked.
    @discardableResult
    public func check(now: Date = Date()) async -> FilingRun? {
        guard running == nil, asking.setup.automatic(), let service = asking.setup.service() else { return nil }
        if let pausedUntil, now < pausedUntil { return nil }
        guard asking.gate.take() else { return nil }
        defer { asking.gate.release() }
        let home = asking.home, reading = asking.reading
        let known = await filing.proposals.all()
        let seen = asked.union(known.map { Self.mark(HomeSurvey.path(of: $0.proposal.itemURL, home: home), $0.proposal.modified) })
        let model = asking.model(service)
        let work = Task.detached { () -> FilingRun? in
            let fresh = Self.newLooseFiles(home: home, seen: seen, now: now)
            guard !fresh.isEmpty else { return nil }
            let survey = HomeSurvey.make(home: home, reading: reading)
            return await FilingAssistant.run(survey: survey, model: model, only: Set(fresh.prefix(Self.mostPerRun)))
        }
        running = work
        let run = await work.value
        running = nil
        guard let run else { return nil }
        // Every file a request answered is asked about only once, whatever became of the answer.
        for call in run.calls where call.reply != nil {
            for path in call.files {
                asked.insert(Self.mark(path, Self.modified(HomeSurvey.url(of: path, home: home))))
            }
        }
        if run.failedCalls > 0 {
            pausedUntil = now.addingTimeInterval(Self.pauseAfterFailure)
            lastFailure = run.calls.compactMap(\.error).first
        } else {
            lastFailure = nil
        }
        _ = await filing.proposals.add(run.proposals)
        await asking.runs.keep(run)
        NotificationCenter.default.post(name: Self.proposalsChanged, object: filing.proposals)
        return run
    }

    /// The loose files (paths from the home) not seen before that have not changed for `settled` seconds, in
    /// order of name. Only the top of each loose folder is listed: this is cheap enough for once a minute.
    nonisolated static func newLooseFiles(home: URL, seen: Set<String>, now: Date) -> [String] {
        var found: [String] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .contentModificationDateKey]
        for folder in HomeSurvey.looseFolders {
            let urls = (try? FileManager.default.contentsOfDirectory(at: home.appendingPathComponent(folder, isDirectory: true),
                                                                     includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
            for url in urls {
                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      values.isRegularFile == true || (values.isDirectory == true && values.isPackage != true),
                      !unfinished.contains(url.pathExtension.lowercased()), !url.lastPathComponent.hasPrefix("~$"),
                      let changed = values.contentModificationDate, now.timeIntervalSince(changed) >= settled,
                      !seen.contains(mark(folder + "/" + url.lastPathComponent, changed)) else { continue }
                found.append(folder + "/" + url.lastPathComponent)
            }
        }
        return found.sorted { $0.lowercased() < $1.lowercased() }
    }

    /// A file as it was when asked about: its path from the home and the second it last changed (a file changed
    /// since is new). The path from the home, because a folder can be named two ways (/var and /private/var).
    nonisolated static func mark(_ path: String, _ modified: Date?) -> String {
        path + "|" + String(Int((modified?.timeIntervalSince1970 ?? 0).rounded(.down)))
    }

    nonisolated static func modified(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}
