import ExplorerCore
import Foundation

/// What asking the filing assistant has cost, run by run, and the most Explorer may spend in a month on
/// suggestions it starts by itself. One line a run in "Filing Spend.jsonl" beside the record of changes, appended
/// and never rewritten; kept in memory only for tests.
///
/// Why there is a limit: one request costs 3 to 10 cents with the larger model, more in a larger home (it carries
/// the outline of the home), and Explorer asks by itself when new files land in Downloads.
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
        /// True for a run Explorer started by itself.
        public var automatic: Bool
    }

    /// Dollars a month for the runs Explorer starts by itself, until the user chooses otherwise.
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

    /// Dollars a month for the runs Explorer starts by itself; 0 for no limit.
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

    /// Writes down what a run cost. A run whose model has no known price is counted at what a request usually
    /// costs, so that the limit still holds.
    public func record(_ run: FilingRun, automatic: Bool, at time: Date = Date()) {
        let requests = run.calls.filter { $0.reply != nil }.count
        guard requests > 0 else { return }
        let entry = Entry(time: time, model: run.model, cost: run.cost ?? Double(requests) * Self.usual(for: run.model),
                          estimated: run.cost == nil ? true : nil, requests: requests, items: run.looseFiles, automatic: automatic)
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

    /// What was spent in the month `date` is in: on every run, or only on those Explorer started by itself.
    public func spent(inMonthOf date: Date = Date(), automaticOnly: Bool = false) -> Double {
        let month = Calendar.current.dateComponents([.year, .month], from: date)
        lock.lock(); defer { lock.unlock() }
        return entries.filter { (!automaticOnly || $0.automatic) && Calendar.current.dateComponents([.year, .month], from: $0.time) == month }
            .reduce(0) { $0 + $1.cost }
    }

    /// What a request to `model` costs, from its last runs here; before there are any, what the lab measured.
    public func perRequest(model: String) -> Double {
        lock.lock()
        let recent = entries.filter { $0.model == model && $0.requests > 0 && $0.estimated != true }.suffix(20)
        lock.unlock()
        let requests = recent.reduce(0) { $0 + $1.requests }
        return requests > 0 ? recent.reduce(0) { $0 + $1.cost } / Double(requests) : Self.usual(for: model)
    }

    /// What a request costs before any has been made here: the lab's figure for its middle homes, at the listed
    /// price with nothing read back from the model's cache (a run's requests are never read back). With
    /// gpt-6.2-sol a request of 40 loose files was about 3 cents in homes of 130 to 200 folders, 7 in homes of 700
    /// to 2,000 and 10 in homes of 2,000 to 10,000; with gpt-6-luna a twentieth of that. A model nothing is known
    /// of is taken for the dearer.
    static func usual(for model: String) -> Double {
        model.lowercased().contains("luna") ? 0.005 : 0.07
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
