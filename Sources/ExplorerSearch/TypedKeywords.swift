import Foundation

/// Typed text with Spotlight's keywords and operators, as Finder's search field reads it: `kind:pdf`,
/// `date:today`, `name:report`, `author:kim`, `tag:Red`, and AND, OR, NOT (in capitals; a minus before a
/// word means NOT too).
///
/// Explorer's own reader: Finder reads typed text with a function no header declares. It follows Apple's
/// reader (`mdfind -interpret`), compared with it on macOS 27.0 in the sealed system folders; a test keeps
/// the comparison. Text with no keyword and no operator gives exactly `SpotlightQueries.typedText`,
/// Finder's own strings. Beyond that:
///
///  - `kind:<words>`: Apple's own words for kinds (its table `MDPredicateKeywords.plist`: "app", "apps",
///    "application", "pdf document", "system preferences", "song", …) are Spotlight's kind groups,
///    `(_kMDItemGroupId = N)`; `kind:text` is Apple's own list of text types (its `MDPredicate.plist`);
///    any other word is matched against the item's kind as Finder shows it (`kind:jpeg`, `kind:html`),
///    `(kMDItemKind = "jpeg*"cdw)`. All three **as Apple's reader does** (equal counts). The words for
///    mail, events and reminders are **our reading** (nothing in the system folders to count).
///  - `date:today`, `yesterday`, `tomorrow`, `this week`, `this month`, `this year`, `next week`, `next
///    month`, `next year`: **Apple's own** strings from `MDPredicate.plist` (last used, or due, in that
///    time).
///  - A day written out, month first (`11/25/26`, `11/25/2026`; also `2026-11-25`), after `date:`,
///    `created:` or `modified:`: that day; with `>` after it, `>=` from it on, `<` before it, `<=` up to
///    and including it; `1/1/26-3/31/26` from the first day to the last. `created:` looks at the date the
///    content was created and the date the file was; `modified:` at both dates of change; `date:` at the
///    date the content was created, both dates of change and the date last opened, but not at the date
///    the file was created. **As Apple's reader does** for before and after a day (equal counts in a
///    sealed system folder, and an item whose record holds no date but the one its file was created at
///    is found by Apple's `created:` and not by its `date:`); the rest is **our reading**. `created:` and
///    `modified:` take the words too (`created:this week`), which Apple's reader does not.
///  - `name:<text>` matches the name only; `author:<text>` the authors; `tag:<text>` the tags: each as
///    `(attribute = "text*"cdw)`, the form Apple's reader gives `author:` (equal counts).
///  - Words next to each other must all match; `OR` between two means either; `NOT` (or `-`) before one
///    means it must not match. NOT binds tightest, then the words next to each other, then OR.
///  - Any other `word:` is searched as a plain word; `unknownKeywords` lists them so the window can say so.
public enum TypedKeywords {
    /// The query for typed text; nil when it holds nothing to search for. Days written out are taken in
    /// `calendar` (the user's own, with their time zone), from midnight to midnight.
    public static func query(_ text: String, calendar: Calendar = .current) -> String? {
        let tokens = tokenize(text, calendar: calendar)
        // Nothing, or a keyword with nothing after it yet ("kind:"): nothing to search for.
        guard !tokens.isEmpty else { return nil }
        // Plain words and phrases only: Finder's own strings, unchanged.
        if tokens.allSatisfy({ if case .term = $0 { return true } else { return false } }) {
            return SpotlightQueries.typedText(text)
        }
        var parser = Parser(tokens: tokens)
        return parser.alternatives()
    }

    /// The `word:` prefixes in the text that this reader does not read (searched as plain words).
    public static func unknownKeywords(in text: String) -> [String] {
        tokenize(text).compactMap {
            guard case .term(let term) = $0, !term.isExact, let key = keyword(of: term.text) else { return nil }
            return key + ":"
        }
    }

    /// The letters before a colon in a word, when they could be a keyword: letters only, and not an
    /// address ("12:30" and "http://…" are no keywords).
    private static func keyword(of word: String) -> String? {
        guard let colon = word.firstIndex(of: ":"), colon != word.startIndex else { return nil }
        let key = word[..<colon]
        guard key.allSatisfy(\.isLetter), !word[word.index(after: colon)...].hasPrefix("/") else { return nil }
        return key.lowercased()
    }

    private static let known: Set<String> = ["kind", "date", "created", "modified", "name", "author", "tag"]
    private static let dateKeys: Set<String> = ["date", "created", "modified"]

    // MARK: Apple's tables

    /// Apple's words for kinds (en.lproj/MDPredicateKeywords.plist in Metadata.framework, macOS 27.0), by the
    /// kind group each stands for.
    static let kindWords: [String: SpotlightQueries.KindGroup] = {
        let table: [(SpotlightQueries.KindGroup, [String])] = [
            (.applications, ["application", "applications", "app", "apps"]),
            (.folders, ["folder", "folders"]),
            (.documents, ["document", "documents"]),
            (.mailAndMessages, ["message", "messages", "email", "emails", "mail", "mail message", "mail messages"]),
            (.eventsAndReminders, ["events & reminders", "reminders & events", "events and reminders", "reminders and events",
                                   "event or reminder", "reminder or event", "event", "events", "reminder", "reminders"]),
            (.fonts, ["font", "fonts"]),
            (.images, ["image", "images"]),
            (.movies, ["movie", "movies"]),
            (.music, ["music", "song", "songs", "audio"]),
            (.pdf, ["pdf", "pdfs", "pdf document", "pdf documents"]),
            (.presentations, ["presentation", "presentations"]),
            (.developer, ["developer", "source"]),
            (.spreadsheets, ["spreadsheet", "spreadsheets"]),
            (.systemSettings, ["system pref", "system prefs", "system preferences", "pref", "prefs", "preference", "preferences",
                               "system settings", "system setting", "settings", "setting"]),
        ]
        var words: [String: SpotlightQueries.KindGroup] = [:]
        for (group, names) in table {
            for name in names { words[name] = group }
        }
        return words
    }()

    /// `kind:text`: Apple's own list of text types (KINDS.TEXT in MDPredicate.plist), which its reader uses
    /// for this word (equal counts in /System/Library).
    static let textKind = "(kMDItemContentTypeTree = com.apple.iwork.pages.pages || kMDItemContentTypeTree = com.apple.iwork.pages.sffpages"
        + " || kMDItemContentTypeTree = com.apple.iwork.pages.template || kMDItemContentTypeTree = com.apple.iwork.pages.sfftemplate"
        + " || kMDItemContentTypeTree = public.rtf || kMDItemContentTypeTree = com.apple.rtfd"
        + " || kMDItemContentTypeTree = com.microsoft.word.doc || kMDItemContentTypeTree = public.plain-text)"

    /// Apple's words after `date:` (MDPredicateKeywords.plist), with the bounds of each (MDPredicate.plist).
    static let dateWords: [String: (from: String, to: String)] = [
        "today": ("$time.today", "$time.today(+1)"),
        "tomorrow": ("$time.today(+1)", "$time.today(+2)"),
        "yesterday": ("$time.today(-1)", "$time.today"),
        "this week": ("$time.this_week", "$time.this_week(+1)"),
        "this month": ("$time.this_month", "$time.this_month(+1)"),
        "this year": ("$time.this_year", "$time.this_year(+1)"),
        "next week": ("$time.this_week(+1)", "$time.this_week(+2)"),
        "next month": ("$time.this_month(+1)", "$time.this_month(+2)"),
        "next year": ("$time.this_year(+1)", "$time.this_year(+2)"),
    ]

    /// The clause for words after `kind:` that Apple's table knows; nil for any other words.
    static func kindClause(_ words: String) -> String? {
        if words == "text" { return textKind }
        return kindWords[words].map { SpotlightQueries.kind($0) }
    }

    /// The clause for words after `date:`: last used, or due, in that time. **Apple's own** string.
    static func dateClause(_ words: String) -> String? {
        guard let bounds = dateWords[words] else { return nil }
        return "(InRange(kMDItemLastUsedDate,\(bounds.from),\(bounds.to)) || (InRange(kMDItemDueDate,\(bounds.from),\(bounds.to))))"
    }

    /// The dates a typed day is compared with, for each keyword. (`date:` leaves out the date the file was
    /// created, which `created:` asks about: Apple's reader does the same.)
    static func dateAttributes(for key: String) -> [String] {
        switch key {
        case "created": return ["kMDItemContentCreationDate", "kMDItemFSCreationDate"]
        case "modified": return ["kMDItemContentModificationDate", "kMDItemFSContentChangeDate"]
        default: return ["kMDItemContentCreationDate", "kMDItemContentModificationDate", "kMDItemFSContentChangeDate",
                         "kMDItemLastUsedDate"]
        }
    }

    /// The clause for Apple's date words after `created:` or `modified:` ("created:this week").
    static func wordsClause(_ key: String, _ words: String) -> String? {
        if key == "date" { return dateClause(words) }
        guard let bounds = dateWords[words] else { return nil }
        return either(dateAttributes(for: key).map { "InRange(\($0),\(bounds.from),\(bounds.to))" })
    }

    /// The clause for a day written out after a date keyword, with `>`, `>=`, `<`, `<=` before it or as a
    /// range of two days; nil when the text is no such thing.
    static func typedDateClause(_ key: String, _ text: String, calendar: Calendar) -> String? {
        var rest = Substring(text)
        var comparison = ""
        for sign in [">=", "<=", ">", "<", "="] where rest.hasPrefix(sign) {
            comparison = sign
            rest = rest.dropFirst(sign.count)
            break
        }
        var first = String(rest)
        var last = first
        // A range: two days written with slashes, a hyphen between them.
        if comparison.isEmpty, rest.contains("/"), let hyphen = rest.firstIndex(of: "-") {
            first = String(rest[..<hyphen])
            last = String(rest[rest.index(after: hyphen)...])
        }
        guard let from = day(first, calendar: calendar), let lastDay = day(last, calendar: calendar),
              let to = calendar.date(byAdding: .day, value: 1, to: lastDay), from < to else { return nil }
        let start = SearchCriterion.iso(from)
        let end = SearchCriterion.iso(to)
        return either(dateAttributes(for: key).map { attribute in
            switch comparison {
            case ">": return "\(attribute) >= \(end)"
            case ">=": return "\(attribute) >= \(start)"
            case "<": return "\(attribute) < \(start)"
            case "<=": return "\(attribute) < \(end)"
            default: return "InRange(\(attribute),\(start),\(end))"
            }
        })
    }

    /// A day written as 11/25/26, 11/25/2026 (month first) or 2026-11-25, at midnight; nil for anything
    /// else, and for a day that does not exist.
    static func day(_ text: String, calendar: Calendar) -> Date? {
        var parts = DateComponents()
        let slashed = text.split(separator: "/", omittingEmptySubsequences: false)
        let dashed = text.split(separator: "-", omittingEmptySubsequences: false)
        if slashed.count == 3, let month = Int(slashed[0]), let day = Int(slashed[1]), let year = Int(slashed[2]) {
            parts = DateComponents(year: year < 100 ? 2000 + year : year, month: month, day: day)
        } else if dashed.count == 3, dashed[0].count == 4, let year = Int(dashed[0]), let month = Int(dashed[1]), let day = Int(dashed[2]) {
            parts = DateComponents(year: year, month: month, day: day)
        } else {
            return nil
        }
        guard let date = calendar.date(from: parts) else { return nil }
        // A day that does not exist (2/30) is moved on by the calendar: that is no day that was typed.
        let made = calendar.dateComponents([.year, .month, .day], from: date)
        return made.year == parts.year && made.month == parts.month && made.day == parts.day ? date : nil
    }

    /// Any one of the clauses, in one pair of parentheses joined with `||`.
    private static func either(_ clauses: [String]) -> String {
        "(" + clauses.joined(separator: " || ") + ")"
    }

    // MARK: Tokens

    enum Token: Equatable {
        /// A plain word or phrase.
        case term(SpotlightQueries.Term)
        /// A keyword and its value, as the clause they stand for.
        case clause(String)
        case and
        case or
        case not
    }

    /// Splits the text as `SpotlightQueries.terms` does, then picks out the operators (capitals only) and
    /// the keywords this reader knows, each with its value: the word after the colon, a phrase, or for
    /// `kind:` and `date:` the longest run of words Apple's tables know ("kind:pdf document report" is PDF
    /// documents and the word "report").
    static func tokenize(_ text: String, calendar: Calendar = .current) -> [Token] {
        // A phrase right after a keyword (name:"final draft") starts a term of its own.
        let separated = text.replacingOccurrences(of: #"(?i)(^|\s|-)(kind|date|created|modified|name|author|tag):(?=["“])"#, with: "$1$2: ",
                                                  options: .regularExpression)
        let terms = SpotlightQueries.terms(in: separated)
        var tokens: [Token] = []
        var index = 0
        while index < terms.count {
            let term = terms[index]
            index += 1
            guard !term.isExact else {
                tokens.append(.term(term))
                continue
            }
            switch term.text {
            case "AND": tokens.append(.and); continue
            case "OR": tokens.append(.or); continue
            case "NOT": tokens.append(.not); continue
            default: break
            }
            var word = term.text
            var negated = false
            if word.count > 1, word.hasPrefix("-") {
                negated = true
                word.removeFirst()
            }
            guard let key = keyword(of: word), known.contains(key), let colon = word.firstIndex(of: ":") else {
                if negated { tokens.append(.not) }
                tokens.append(.term(SpotlightQueries.Term(text: word, isExact: false)))
                continue
            }
            // The value: what follows the colon, or the next term ("kind: pdf", or a phrase).
            var value = SpotlightQueries.Term(text: String(word[word.index(after: colon)...]), isExact: false)
            if value.text.isEmpty {
                // A keyword with nothing after it yet asks for nothing.
                guard index < terms.count else { break }
                value = terms[index]
                index += 1
            }
            var clause: String?
            if key == "kind" || dateKeys.contains(key) {
                func lookUp(_ words: String) -> String? {
                    key == "kind" ? kindClause(words) : wordsClause(key, words)
                }
                if value.isExact {
                    clause = lookUp(value.text.lowercased())
                } else {
                    // The longest run of words the table knows, starting with the value.
                    var words = [value.text.lowercased()]
                    var ahead = index
                    while words.count < 3, ahead < terms.count, isPlainWord(terms[ahead]) {
                        words.append(terms[ahead].text.lowercased())
                        ahead += 1
                    }
                    for count in stride(from: words.count, through: 1, by: -1) {
                        if let found = lookUp(words.prefix(count).joined(separator: " ")) {
                            clause = found
                            index += count - 1
                            break
                        }
                    }
                }
            }
            if clause == nil {
                switch key {
                case "kind":
                    // Any other word: the kind as Finder shows it ("JPEG image", "HTML text").
                    clause = SpotlightQueries.clause(for: value, attribute: "kMDItemKind")
                case "name":
                    clause = SpotlightQueries.clause(for: value, attribute: SpotlightQueries.Attribute.displayName)
                case "author":
                    clause = SpotlightQueries.clause(for: value, attribute: "kMDItemAuthors")
                case "tag":
                    clause = SpotlightQueries.clause(for: value, attribute: SpotlightQueries.Attribute.userTags)
                default:
                    // A day written out, or something this reader does not read: then a plain word, which
                    // the window says.
                    if let typed = typedDateClause(key, value.text, calendar: calendar) {
                        clause = typed
                    } else {
                        if negated { tokens.append(.not) }
                        tokens.append(.term(SpotlightQueries.Term(text: "\(key):\(value.text)", isExact: false)))
                        continue
                    }
                }
            }
            if negated { tokens.append(.not) }
            if let clause { tokens.append(.clause(clause)) }
        }
        return tokens
    }

    /// A word that can be part of a kind's or a date's name: no phrase, no operator, no keyword, no minus.
    private static func isPlainWord(_ term: SpotlightQueries.Term) -> Bool {
        guard !term.isExact else { return false }
        if ["AND", "OR", "NOT"].contains(term.text) || term.text.hasPrefix("-") { return false }
        return keyword(of: term.text) == nil
    }

    // MARK: Parsing

    private struct Parser {
        let tokens: [Token]
        var index = 0

        init(tokens: [Token]) {
            self.tokens = tokens
        }

        /// a OR b OR c
        mutating func alternatives() -> String? {
            var parts: [String] = []
            if let first = sequence() { parts.append(first) }
            while index < tokens.count, tokens[index] == .or {
                index += 1
                if let next = sequence() { parts.append(next) }
            }
            if parts.count == 1 { return parts[0] }
            return SpotlightQueries.any(parts)
        }

        /// a b AND c (until an OR)
        mutating func sequence() -> String? {
            var parts: [String] = []
            while index < tokens.count, tokens[index] != .or {
                if tokens[index] == .and {
                    index += 1
                    continue
                }
                if let part = negation() { parts.append(part) }
            }
            if parts.count == 1 { return parts[0] }
            return SpotlightQueries.all(parts)
        }

        /// NOT a, or a
        mutating func negation() -> String? {
            if tokens[index] == .not {
                index += 1
                guard index < tokens.count, tokens[index] != .or, tokens[index] != .and else { return nil }
                return negation().map { SpotlightQueries.not($0) }
            }
            let token = tokens[index]
            index += 1
            switch token {
            case .term(let term): return SpotlightQueries.clause(for: term)
            case .clause(let clause): return clause
            case .and, .or, .not: return nil
            }
        }
    }
}
