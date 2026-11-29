import ExplorerCore
import Foundation

/// What asking the filing assistant has cost, run by run, and the most suggestions may cost in a month, the ones
/// Explorer starts by itself and the ones the user asks for alike. One line a run in "Filing Spend.jsonl" beside
/// the record of changes, appended and never rewritten; kept in memory only for tests.
///
/// Why there is a limit: asking about a file costs about a tenth of a cent with the larger model, more in a larger
/// home (a request shows the folders that may matter for its files), and Explorer asks by itself when new files
/// land in Downloads.
public nonisolated final class FilingMoney: @unchecked Sendable {
    public struct Entry: Codable, Sendable, Equatable {
        public var time: Date
        public var model: String
        /// Dollars; where the model's price is not known, a guess from the number of requests (`estimated`).
        public var cost: Double
        public var estimated: Bool?
        public var requests: Int
        /// The loose files and folders asked about.
        public var items: Int
        /// Everything asked about: those, and what is inside the folders. Nil in lines written before this was
        /// noted.
        public var asked: Int?
        /// True for a run Explorer started by itself.
        public var automatic: Bool
    }

    /// Dollars a month for every run, until the user chooses otherwise.
    public static let defaultLimit = 10.0
    /// The limits offered; 0 is none.
    public static let limits: [Double] = [2, 5, 10, 20, 50, 0]
    /// A run Explorer would start by itself is left for the user when it would cost more than this.
    public static let mostForOneRun = 1.0
    /// A run the user starts is confirmed first when it would cost more than this.
    public static let confirmAbove = 1.0

    private let file: URL?
    private var entries: [Entry] = []
    private var pageNote: String?
    private let lock = NSLock()
    private let readLimit: @Sendable () -> Double
    private let writeLimit: @Sendable (Double) -> Void

    public init(file: URL?, limit: @escaping @Sendable () -> Double, saveLimit: @escaping @Sendable (Double) -> Void) {
        self.file = file
        readLimit = limit
        writeLimit = saveLimit
        guard let file, let data = try? Data(contentsOf: file) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        entries = data.split(separator: 0x0A, omittingEmptySubsequences: true).compactMap { try? decoder.decode(Entry.self, from: Data($0)) }
    }

    static let limitDefault = "FilingMonthlyLimit"

    /// The spend in `file`, the limit in Explorer's settings.
    public static func live(file: URL) -> FilingMoney {
        FilingMoney(file: file, limit: { UserDefaults.standard.object(forKey: limitDefault) as? Double ?? defaultLimit },
                    saveLimit: { UserDefaults.standard.set($0, forKey: limitDefault) })
    }

    /// Kept in memory only (tests); no limit unless one is given.
    public static func inMemory(limit: Double = 0) -> FilingMoney {
        let box = LimitBox(limit)
        return FilingMoney(file: nil, limit: { box.value }, saveLimit: { box.value = $0 })
    }

    /// Dollars a month for every run, whoever started it; 0 for no limit.
    public var limit: Double {
        get { max(0, readLimit()) }
        set { writeLimit(max(0, newValue)) }
    }

    /// Something for the Filing page to say about the suggestions Explorer makes by itself (paused at the limit,
    /// a large folder waiting for the user); nil when there is nothing to say.
    public var note: String? {
        get { lock.lock(); defer { lock.unlock() }; return pageNote }
        set { lock.lock(); pageNote = newValue; lock.unlock() }
    }

    /// Writes down what a run cost. A run whose model has no known price is counted at what asking about that
    /// many items usually costs, so that the limit still holds.
    public func record(_ run: FilingRun, automatic: Bool, at time: Date = Date()) {
        // The requests that were paid for: the answered ones, and those that ended with no reply after part of
        // their answer had come (stopped, the connection lost). A run of only such requests was not written
        // down at all, and the month's limit never saw it.
        let paid = run.calls.filter { $0.reply != nil || $0.partial != nil || $0.used != nil }
        let requests = paid.count
        guard requests > 0 else { return }
        // What was asked about is what those requests asked about. A run that was stopped, or whose later
        // requests failed, set out to ask about more (its own totals count every loose item): counted whole, a
        // model with no listed price was charged for all of it, and a priced one seemed far cheaper an item
        // than it is.
        let asked = Set(paid.flatMap(\.files)).count
        // A cost told in part from lengths is an estimate: it counts toward the limit and teaches no price.
        let estimated = run.cost == nil || run.estimatedPart != nil
        let entry = Entry(time: time, model: run.model, cost: run.cost ?? Double(asked) * Self.usual(for: run.model),
                          estimated: estimated ? true : nil, requests: requests, items: run.looseFiles, asked: asked, automatic: automatic)
        lock.lock()
        entries.append(entry)
        lock.unlock()
        guard let file else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var data = try? encoder.encode(entry) else { return }
        data.append(0x0A)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: file)
        }
    }

    /// Whether this month's runs, whoever started them, have cost the limit (never, with no limit).
    public func isReached(inMonthOf date: Date = Date()) -> Bool {
        let limit = self.limit
        return limit > 0 && spent(inMonthOf: date) >= limit
    }

    /// The words for a limit that is reached, as the Filing page says them: "this month’s limit of $10 is
    /// reached".
    public static func reached(_ limit: Double) -> String {
        "this month’s limit of \(said(limit)) is reached"
    }

    /// What was spent in the month `date` is in: on every run, or only on those Explorer started by itself.
    public func spent(inMonthOf date: Date = Date(), automaticOnly: Bool = false) -> Double {
        let month = Calendar.current.dateComponents([.year, .month], from: date)
        lock.lock(); defer { lock.unlock() }
        return entries.filter { (!automaticOnly || $0.automatic) && Calendar.current.dateComponents([.year, .month], from: $0.time) == month }
            .reduce(0) { $0 + $1.cost }
    }

    /// A run teaches what an item costs only when it asked about at least this many: asking about one file
    /// costs ten times as much a file as asking about a hundred (every request carries the rules and the top of
    /// the home), and what an estimate is for is the large runs.
    static let learntFrom = 20

    /// What asking `model` about one item costs, from its last larger runs here; before there are any, what the
    /// lab measured.
    public func perItem(model: String) -> Double {
        lock.lock()
        let recent = entries.filter { $0.model == model && ($0.asked ?? 0) >= Self.learntFrom && $0.estimated != true }.suffix(20)
        lock.unlock()
        let asked = recent.reduce(0) { $0 + ($1.asked ?? 0) }
        return asked > 0 ? recent.reduce(0) { $0 + $1.cost } / Double(asked) : Self.usual(for: model)
    }

    /// About what asking `model` about `items` items would cost.
    public func estimate(items: Int, model: String) -> Double {
        Double(max(0, items)) * perItem(model: model)
    }

    /// What an item costs before any larger run was made here: the lab's figures at the listed prices, from the
    /// dearer end of what it measured (homes of 2,000 to 10,000 folders). With gpt-6.2-sol, asked 200 items a
    /// request, a file cost 0.06 to 0.14 cents; a model asked 40 items a request sends more for each file, 0.12 to
    /// 0.2 cents at gpt-6.2-sol's prices, and a model nothing is known of is taken for that; gpt-6-luna costs a
    /// twentieth of it.
    static func usual(for model: String) -> Double {
        if model.lowercased().contains("luna") { return 0.0001 }
        return FilingAssistant.takesLargeRequests(model) ? 0.0012 : 0.002
    }

    /// Dollars as the page says them: "$1.24", "$10" for whole dollars, "under 1¢".
    public static func said(_ dollars: Double) -> String {
        if dollars > 0 && dollars < 0.01 { return "under 1¢" }
        let whole = dollars == dollars.rounded()
        return dollars.formatted(.currency(code: "USD").precision(.fractionLength(whole ? 0 : 2)))
    }
}

private nonisolated final class LimitBox: @unchecked Sendable {
    private var kept: Double
    private let lock = NSLock()
    init(_ value: Double) { kept = value }
    var value: Double {
        get { lock.lock(); defer { lock.unlock() }; return kept }
        set { lock.lock(); kept = newValue; lock.unlock() }
    }
}
