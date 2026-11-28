import CoreServices
import Foundation

/// Asks Spotlight result objects themselves for their path and their attributes.
///
/// The runner asks every result for its **path** this way. The other attributes a request wants come
/// with the query (see `SpotlightQueryRunner`); asking the objects for them, as below, is what the runner
/// falls back on for a result the query's list does not hold, and what the performance test measures the
/// query's own values against.
///
/// What was measured on macOS 27.0, on fresh result objects of a query over the 201,120 items of
/// /System/Library (the performance test prints the numbers):
///
///  - **The path is asked of each item** (`MDItemCopyAttribute`). It answers in 2 to 4 microseconds with
///    the path Finder shows, and with nothing once the file is gone. The batch call takes about 23
///    microseconds an item for a path, and it names a file on the data volume through
///    `/System/Volumes/Data` (`/Users/Shared/x` comes back as `/System/Volumes/Data/Users/Shared/x`):
///    another spelling of the same file, which would not match the paths the rest of the app uses.
///  - **Other attributes are fetched for the whole batch at once** (`MDItemsCopyAttributes`), at about
///    1.5 microseconds an item. Asking each item on its own for an attribute such as its last-used date
///    costs about 210 microseconds an item, some 140 times as much. An item the batch call does not
///    answer for (and every item, should the call fail altogether) is asked on its own instead.
///  - **What the batch call leaves out for a few items is asked of those items themselves.** For a file
///    Spotlight indexed a moment ago the batch call can come back without an attribute the file does
///    have while the item, asked on its own, has it (and now and then the item does not have it yet
///    either, which is why the runner takes attribute values from the query whenever it can). Only up
///    to `gapLimit` items of a batch are asked this way for an attribute: when more of them lack it, it
///    is an attribute many files simply do not have, and asking each would cost more than the whole batch.
enum MetadataAttributes {
    /// The most items of one batch that are asked on their own for an attribute the batch call left out
    /// for them. At about 210 microseconds a question that bounds the extra time at some 13 milliseconds
    /// an attribute and batch.
    static let gapLimit = 64

    /// The path the item itself reports: the one Finder shows. Nil when the item has none (any more).
    static func path(of item: MDItem) -> String? {
        MDItemCopyAttribute(item, kMDItemPath) as? String
    }

    /// The attributes of a batch of result objects, one dictionary per object and in the same order:
    /// read together, gaps filled, and one by one should the batch call fail.
    static func values(of items: [MDItem], attributes: [String]) -> [[String: PropertyListValue]] {
        guard !items.isEmpty, !attributes.isEmpty else { return items.map { _ in [:] } }
        guard let together = valuesTogether(of: items, attributes: attributes) else {
            return items.map { valuesAlone(of: $0, attributes: attributes) }
        }
        return fillingGaps(in: together, attributes: attributes) { index, name in value(of: items[index], name) }
    }

    /// One attribute of one item, asked of the item itself; nil when it has none.
    static func value(of item: MDItem, _ name: String) -> PropertyListValue? {
        MDItemCopyAttribute(item, name as CFString).flatMap { PropertyListValue($0) }
    }

    /// The attributes of every item from one `MDItemsCopyAttributes` call; nil when the system returns
    /// nothing usable for the batch as a whole.
    static func valuesTogether(of items: [MDItem], attributes: [String]) -> [[String: PropertyListValue]]? {
        guard let answers = MDItemsCopyAttributes(items as CFArray, attributes as CFArray) as? [Any] else { return nil }
        return values(from: answers, count: items.count, attributes: attributes) { index in
            valuesAlone(of: items[index], attributes: attributes)
        }
    }

    /// Turns the answer of `MDItemsCopyAttributes` into one dictionary per item; nil when it does not hold
    /// one entry per item.
    ///
    /// On macOS 27.0 every entry is a dictionary from attribute name to value, with no entry for an
    /// attribute the item lacks. MDItem.h describes something else: a list of values in the order asked,
    /// with a null where the item lacks one, and a null in place of the whole entry for an item that is
    /// not accessible. Both forms are read; for anything else `askAlone` is asked for that item.
    static func values(from answers: [Any], count: Int, attributes: [String],
                       askAlone: (Int) -> [String: PropertyListValue]) -> [[String: PropertyListValue]]? {
        guard answers.count == count else { return nil }
        var result: [[String: PropertyListValue]] = []
        result.reserveCapacity(count)
        for (index, answer) in answers.enumerated() {
            var values: [String: PropertyListValue] = [:]
            if let table = answer as? [String: Any] {
                for name in attributes {
                    if let object = table[name], let value = PropertyListValue(object) { values[name] = value }
                }
            } else if let list = answer as? [Any], list.count == attributes.count {
                for (name, object) in zip(attributes, list) {
                    if let value = PropertyListValue(object) { values[name] = value }
                }
            } else {
                values = askAlone(index)
            }
            result.append(values)
        }
        return result
    }

    /// The batch call's values with its gaps filled: for each attribute that at most `limit` of the items
    /// came back without, those items are asked on their own (`ask` is given the item's index and the
    /// attribute's name). An attribute more items lack is left as the batch call gave it.
    static func fillingGaps(in values: [[String: PropertyListValue]], attributes: [String], limit: Int = gapLimit,
                            ask: (Int, String) -> PropertyListValue?) -> [[String: PropertyListValue]] {
        var values = values
        for name in attributes {
            let lacking = values.indices.filter { values[$0][name] == nil }
            guard !lacking.isEmpty, lacking.count <= limit else { continue }
            for index in lacking {
                if let value = ask(index, name) { values[index][name] = value }
            }
        }
        return values
    }

    /// The attributes of one item, each asked for on its own: the fallback, and what the batch call is
    /// measured against.
    static func valuesAlone(of item: MDItem, attributes: [String]) -> [String: PropertyListValue] {
        var values: [String: PropertyListValue] = [:]
        for name in attributes {
            if let found = value(of: item, name) { values[name] = found }
        }
        return values
    }
}
