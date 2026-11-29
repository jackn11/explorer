import Foundation

/// A suggestion of where one item belongs, from whoever made it (a model, an agent, Explorer itself), for
/// the user to look at before anything moves. Nothing is ever moved because it was proposed: the user
/// ticks what is filed (`FileOperations.file`).
public struct Proposal: Codable, Sendable, Equatable, Identifiable {
    public enum Action: String, Codable, Sendable {
        /// Into the folder `to` (made when it does not exist yet).
        case move
        /// To the Trash (an exact copy of a file that is kept, an installer that was used).
        case trash
        /// Where it is: nothing to do.
        case leave
    }

    public var id: String
    public var made: Date
    /// Who proposed it: a model's or an agent's name, or "explorer".
    public var by: String
    /// Proposals asked for together (one request to a model) share a batch.
    public var batch: String?
    /// The item, as it was when proposed: its path, what identifies it, and when it was last changed. A
    /// proposal for an item that has moved or changed since is out of date and never filed.
    public var item: String
    public var volume: String?
    public var file: UInt64?
    public var modified: Date?
    public var action: Action
    /// The folder it goes into, for a move.
    public var to: String?
    /// A new name, only when one was proposed (names are otherwise kept).
    public var name: String?
    public var reason: String
    /// For a folder: what is in it joins the folder `to`, which is already there (subfolders of the same name
    /// joining too); the folder itself, emptied, goes to the Trash in the same step.
    public var contents: Bool?
    /// Something to look at before this is filed, said in To Review ("Not a copy of anything you keep"). A
    /// flagged proposal starts unticked and is never ticked with its group.
    public var flag: String?
    /// For an item inside a loose folder: that folder's path. Such an item is filed before its folder is.
    public var inside: String?
    /// For a suggestion made again after the user turned it down (left it unticked): what was suggested. Such a
    /// proposal is a `leave` one, so the item is shown with what stays where it is, not offered again.
    public var declined: Declined?

    /// What a suggestion the user had turned down said: its action and, for a move, its folder and any new name.
    public struct Declined: Codable, Sendable, Equatable {
        public var action: Action
        public var to: String?
        public var name: String?

        public init(action: Action, to: String?, name: String? = nil) {
            self.action = action
            self.to = to
            self.name = name
        }

        public var toURL: URL? { to.map { URL(fileURLWithPath: $0, isDirectory: true) } }
    }

    public init(id: String = UUID().uuidString.lowercased(), made: Date = Date(), by: String, batch: String? = nil,
                item: URL, action: Action, to: URL? = nil, name: String? = nil, reason: String) {
        self.id = id
        self.made = made
        self.by = by
        self.batch = batch
        self.item = item.standardized.path
        self.action = action
        self.to = to?.standardized.path
        self.name = name
        self.reason = reason
        if let read = ChangedItem.read(item) {
            volume = read.identity?.volume
            file = read.identity?.file
        }
        modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    public var itemURL: URL { URL(fileURLWithPath: item) }
    public var toURL: URL? { to.map { URL(fileURLWithPath: $0, isDirectory: true) } }

    public var identity: FileIdentity? {
        guard let volume, let file else { return nil }
        return FileIdentity(volume: volume, file: file)
    }

    /// Where the item would be after the move: the folder, and its own name or the proposed one. For a folder
    /// whose contents join another, that folder.
    public var destination: URL? {
        guard action == .move, let folder = toURL else { return nil }
        if contents == true { return folder }
        return folder.appendingPathComponent(name ?? itemURL.lastPathComponent, isDirectory: itemURL.hasDirectoryPath)
    }

    /// True when the item is still at its place and is the one that was proposed about, unchanged.
    public var isCurrent: Bool {
        guard let now = ChangedItem.read(itemURL) else { return false }
        if let identity, now.identity != identity { return false }
        // A folder's date changes whenever something is put into it or taken out; it is still that folder.
        let isFolder = (try? itemURL.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])).map { $0.isDirectory == true && $0.isPackage != true } ?? false
        if let modified, !isFolder {
            let current = (try? itemURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let current, abs(current.timeIntervalSince(modified)) > 1 { return false }
        }
        return true
    }
}

/// What became of a proposal.
public enum ProposalDecision: String, Codable, Sendable {
    /// Filed as proposed (or as the user changed it).
    case filed
    /// The user left it unticked: made again for that item and that place, it is a `leave` proposal.
    case declined
    /// The item moved or changed before it was decided.
    case outOfDate
}

/// The proposals waiting for the user and what became of the earlier ones: one file of JSON lines
/// (`Proposals.jsonl`) beside the record of changes, appended and never rewritten, so what was proposed,
/// by whom, and what the user decided stays readable. Kept in memory only for tests.
public actor ProposalStore {
    /// One line of the file: a proposal, a decision about one, or the user ticking or unticking one.
    struct Line: Codable {
        var proposal: Proposal?
        var decision: Decided?
        var tick: Tick?
        var choice: Chosen?
    }

    /// The user ticked or unticked a waiting proposal. Only the last mark for a proposal counts.
    public struct Tick: Codable, Sendable, Equatable {
        public var id: String
        public var ticked: Bool
        public var time: Date
    }

    /// The user gave a waiting proposal's item a place of their own instead of the suggested one: a folder (`to`),
    /// or the Trash. Only the last for a proposal counts.
    public struct Chosen: Codable, Sendable, Equatable {
        public var id: String
        public var to: String?
        public var trash: Bool?
        public var time: Date

        public var toURL: URL? { to.map { URL(fileURLWithPath: $0, isDirectory: true) } }
    }

    public struct Decided: Codable, Sendable, Equatable {
        public var id: String
        public var decision: ProposalDecision
        public var time: Date
        /// For a filing that changed the place or the name before filing: what was filed.
        public var to: String?
        public var name: String?
        /// For a filing the user sent to the Trash instead of where it was suggested to go.
        public var trash: Bool?
    }

    public let file: URL?
    private var proposals: [Proposal] = []
    private var known: Set<String> = []
    private var decisions: [String: Decided] = [:]
    /// The proposals whose last mark is unticked.
    private var unticked: Set<String> = []
    /// The place the user chose for each proposal, by its id.
    private var chosen: [String: Chosen] = [:]
    private var readUpTo: UInt64 = 0

    public init(file: URL?) {
        self.file = file
    }

    public init() {
        file = nil
    }

    /// Adds proposals. A proposal for an item and a place the user turned down before (`wasTurnedDown`) is added
    /// as a `leave` one that says what was suggested (`declined`), or, for something inside a loose folder, not
    /// added (it goes with its folder, as what stays in a loose folder does); one for an item that already has a
    /// proposal waiting replaces it (the older is marked out of date). `insideAsked`: the
    /// loose folders these proposals come from asking about anew; what was waiting for things inside them is out
    /// of date too (the new answer for the folder says where they go, or new proposals do).
    @discardableResult
    public func add(_ new: [Proposal], insideAsked: Set<String> = []) -> [Proposal] {
        refresh()
        var added: [Proposal] = []
        var replaced: [String] = []
        for waiting in pendingNow() where waiting.inside.map(insideAsked.contains) == true { replaced.append(waiting.id) }
        // A place the user chose for the item (`chosen`) is the user's word about the item, not about one
        // suggestion: it goes over to the proposal that replaces the one it was made for.
        var carried: [(from: String, to: Proposal, choice: Chosen)] = []
        var looked: Set<String> = []
        for var proposal in new {
            if proposal.action != .leave, wasTurnedDown(proposal) {
                if proposal.inside != nil { continue }
                proposal = Self.left(proposal)
            }
            for waiting in pendingNow() where waiting.item == proposal.item {
                if !replaced.contains(waiting.id) { replaced.append(waiting.id) }
                if looked.insert(waiting.id).inserted, let choice = chosen[waiting.id], Self.isSameItem(waiting, proposal) {
                    carried.append((waiting.id, proposal, choice))
                }
            }
            added.append(proposal)
        }
        write(added.map { Line(proposal: $0) })
        keep(added)
        carry(carried)
        if !replaced.isEmpty { decide(replaced, .outOfDate) }
        return added
    }

    /// Writes each choice again for the proposal that replaced the one it was made for, with its tick as it was;
    /// where the new proposal itself says what was chosen, no choice is needed and the suggestion stands.
    private func carry(_ carried: [(from: String, to: Proposal, choice: Chosen)]) {
        let time = Date()
        var lines: [Line] = []
        for (from, proposal, choice) in carried where !Self.says(proposal, choice) {
            let again = Chosen(id: proposal.id, to: choice.to, trash: choice.trash, time: time)
            let tick = Tick(id: proposal.id, ticked: !unticked.contains(from), time: time)
            lines += [Line(choice: again), Line(tick: tick)]
            chosen[proposal.id] = again
            apply(tick)
        }
        write(lines)
    }

    /// True when the new proposal is for the very item the old one was, unchanged since: the same file, and for a
    /// file the same date of its last change (a folder's date changes with what is put in it or taken out).
    static func isSameItem(_ old: Proposal, _ new: Proposal) -> Bool {
        guard let identity = old.identity, identity == new.identity else { return false }
        let isFolder = (try? new.itemURL.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])).map { $0.isDirectory == true && $0.isPackage != true } ?? false
        if !isFolder, let before = old.modified, let now = new.modified, abs(now.timeIntervalSince(before)) > 1 { return false }
        return true
    }

    /// True when a proposal suggests what the user chose: the Trash, or a move into the folder chosen.
    static func says(_ proposal: Proposal, _ choice: Chosen) -> Bool {
        if choice.trash == true { return proposal.action == .trash }
        guard proposal.action == .move, proposal.contents != true, let to = proposal.to, let chosen = choice.to else { return false }
        return to.lowercased() == chosen.lowercased()
    }

    /// Takes what a run gives while it is under way (`FilingAssistant.run`'s `deliver`): its new proposals, each
    /// in place of what was waiting for the same item, and out of date what the run took back. Returns what was
    /// added.
    @discardableResult
    public func take(_ delivery: FilingDelivery) -> [Proposal] {
        let added = add(delivery.proposals, insideAsked: Set(delivery.askedFolders))
        let waiting = Set(pendingNow().map(\.id))
        let gone = delivery.withdrawn.filter(waiting.contains)
        if !gone.isEmpty { decide(gone, .outOfDate) }
        return added
    }

    /// Notes that the user ticked or unticked proposals (written as it happens, so that it holds when the page
    /// is shown again and for what a model suggests later).
    public func mark(_ ids: [String], ticked: Bool, at time: Date = Date()) {
        refresh()
        let made = ids.map { Tick(id: $0, ticked: ticked, time: time) }
        write(made.map { Line(tick: $0) })
        for tick in made { apply(tick) }
    }

    /// Notes that the user chose a folder for these proposals' items instead of the suggested one (written as it
    /// happens, so that it holds when the page is shown again).
    public func choose(_ ids: [String], folder: URL, at time: Date = Date()) {
        keepChoices(ids.map { Chosen(id: $0, to: folder.standardized.path, trash: nil, time: time) })
    }

    /// Notes that the user chose the Trash for these proposals' items instead of what was suggested.
    public func chooseTrash(_ ids: [String], at time: Date = Date()) {
        keepChoices(ids.map { Chosen(id: $0, to: nil, trash: true, time: time) })
    }

    /// The places the user chose for waiting proposals, by proposal id.
    public func choicesPending() -> [String: Chosen] {
        refresh()
        let waiting = Set(pendingNow().map(\.id))
        return chosen.filter { waiting.contains($0.key) }
    }

    private func keepChoices(_ made: [Chosen]) {
        refresh()
        write(made.map { Line(choice: $0) })
        for choice in made { chosen[choice.id] = choice }
    }

    /// The waiting proposals the user unticked.
    public func untickedPending() -> Set<String> {
        refresh()
        return Set(pendingNow().map(\.id)).intersection(unticked)
    }

    /// Which of these items (loose files and loose folders, by whole path) had a proposal before, for that same item:
    /// a file put at the same place since (a new download with an old name) has not.
    public func suggestedBefore(_ items: [URL]) -> Set<String> {
        refresh()
        var byItem: [String: [Proposal]] = [:]
        for proposal in proposals { byItem[proposal.item, default: []].append(proposal) }
        var found: Set<String> = []
        for url in items {
            let path = url.standardized.path
            guard let earlier = byItem[path] else { continue }
            let identity = ChangedItem.read(url)?.identity
            if earlier.contains(where: { $0.identity == nil || identity == nil || $0.identity == identity }) { found.insert(path) }
        }
        return found
    }

    /// Notes what became of proposals.
    public func decide(_ ids: [String], _ decision: ProposalDecision, at time: Date = Date()) {
        refresh()
        let made = ids.map { Decided(id: $0, decision: decision, time: time) }
        write(made.map { Line(decision: $0) })
        for decided in made { decisions[decided.id] = decided }
    }

    /// Notes that a proposal was filed somewhere else or under another name than proposed.
    public func filed(_ id: String, to folder: URL, name: String?, at time: Date = Date()) {
        refresh()
        let decided = Decided(id: id, decision: .filed, time: time, to: folder.standardized.path, name: name)
        write([Line(decision: decided)])
        decisions[id] = decided
    }

    /// Notes that a proposal's item was put in the Trash because the user chose that instead of the proposal.
    public func filedToTrash(_ id: String, at time: Date = Date()) {
        refresh()
        let decided = Decided(id: id, decision: .filed, time: time, trash: true)
        write([Line(decision: decided)])
        decisions[id] = decided
    }

    /// The proposals not decided yet, oldest first (`leave` ones included: they say what was looked at).
    public func pending() -> [Proposal] {
        refresh()
        return pendingNow()
    }

    /// Every proposal with what became of it, oldest first.
    public func all() -> [(proposal: Proposal, decided: Decided?)] {
        refresh()
        return proposals.map { ($0, decisions[$0.id]) }
    }

    private func keep(_ new: [Proposal]) {
        for proposal in new where known.insert(proposal.id).inserted {
            proposals.append(proposal)
        }
    }

    private func pendingNow() -> [Proposal] {
        proposals.filter { decisions[$0.id] == nil }
    }

    /// True when the user turned down this item going to this place before (and it is still that item): declined
    /// it when filing, or left it unticked (the last mark) and it was never filed. A place is the same whatever the
    /// case it is written in.
    private func wasTurnedDown(_ proposal: Proposal) -> Bool {
        proposals.contains { old in
            let decision = decisions[old.id]?.decision
            let turnedDown = decision == .declined || (unticked.contains(old.id) && decision != .filed)
            return turnedDown && old.id != proposal.id && old.item == proposal.item && old.action == proposal.action
                && old.to?.lowercased() == proposal.to?.lowercased() && old.name?.lowercased() == proposal.name?.lowercased()
                && old.contents == proposal.contents && (old.identity == nil || old.identity == proposal.identity)
        }
    }

    /// A proposal made again after it was turned down: left where it is, saying what was suggested.
    static func left(_ proposal: Proposal) -> Proposal {
        var left = proposal
        left.declined = Proposal.Declined(action: proposal.action, to: proposal.to, name: proposal.name)
        left.action = .leave
        left.to = nil
        left.name = nil
        left.contents = nil
        left.flag = nil
        return left
    }

    private func apply(_ tick: Tick) {
        if tick.ticked { unticked.remove(tick.id) } else { unticked.insert(tick.id) }
    }

    // MARK: The file

    private func write(_ lines: [Line]) {
        guard let file, !lines.isEmpty else { return }
        let encoder = ChangeLog.encoder
        var data = Data()
        for line in lines {
            guard let encoded = try? encoder.encode(line) else { continue }
            data.append(encoded)
            data.append(0x0A)
        }
        // Read back with the rest on the next refresh, and skipped by id.
        _ = ChangeLog.appendLocked(data, to: file)
    }

    /// Takes up lines another program appended (an agent proposing through a tool).
    public func refresh() {
        guard let file, let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        guard end > readUpTo else { return }
        try? handle.seek(toOffset: readUpTo)
        guard let data = try? handle.readToEnd(), let lastNewline = data.lastIndex(of: 0x0A) else { return }
        let whole = data[data.startIndex...lastNewline]
        let decoder = ChangeLog.decoder
        for raw in whole.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let line = try? decoder.decode(Line.self, from: Data(raw)) else { continue }
            if let proposal = line.proposal { keep([proposal]) }
            if let decided = line.decision { decisions[decided.id] = decided }
            if let tick = line.tick { apply(tick) }
            if let choice = line.choice { chosen[choice.id] = choice }
        }
        readUpTo += UInt64(whole.count)
    }
}
