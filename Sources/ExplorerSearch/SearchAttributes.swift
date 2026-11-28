import CoreServices
import Foundation

/// One Spotlight attribute a criteria row can be about: what Finder lists under "Other…" in the attribute
/// pop-up. The names and descriptions are the system's own (the Metadata framework's schema, the same list
/// Finder shows).
public struct SearchAttribute: Sendable, Hashable, Codable {
    /// What kind of value the attribute holds, which decides the row: text compared, a number compared, a
    /// date, or yes and no.
    public enum Value: String, Sendable, Codable {
        case text
        case number
        case date
        case flag
    }

    /// The name in query text: `kMDItemAuthors`.
    public var name: String
    /// The name the system shows: "Authors".
    public var title: String
    /// The system's one-line description: "Authors of this item".
    public var summary: String
    public var value: Value

    public init(name: String, title: String, summary: String, value: Value) {
        self.name = name
        self.title = title
        self.summary = summary
        self.value = value
    }

    /// True for attributes that hold a size in bytes: their rows take KB, MB and GB, as Finder's do.
    public var isSize: Bool {
        ["kMDItemFSSize", "kMDItemPhysicalSize", "kMDItemLogicalSize"].contains(name)
    }
}

public enum SearchAttributeCatalog {
    /// Every attribute the system has a display name for, by that name in Finder's order (letters without
    /// regard to case). Reads the system's schema (some hundred small lookups): call it off the main thread.
    public static func load() -> [SearchAttribute] {
        let names = (MDSchemaCopyAllAttributes() as? [String]) ?? []
        var found: [SearchAttribute] = []
        for name in names {
            guard let title = MDSchemaCopyDisplayNameForAttribute(name as CFString) as String?, !title.isEmpty,
                  let meta = MDSchemaCopyMetaAttributesForAttribute(name as CFString) as? [String: Any],
                  let type = (meta[kMDAttributeType as String] as? NSNumber)?.uintValue,
                  let value = value(forType: CFTypeID(type)) else { continue }
            let summary = (MDSchemaCopyDisplayDescriptionForAttribute(name as CFString) as String?) ?? ""
            found.append(SearchAttribute(name: name, title: title, summary: summary, value: value))
        }
        return found.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// The row an attribute gets, from the type the schema gives for its values (one value or several).
    static func value(forType type: CFTypeID) -> SearchAttribute.Value? {
        switch type {
        case CFStringGetTypeID(): return .text
        case CFNumberGetTypeID(): return .number
        case CFDateGetTypeID(): return .date
        case CFBooleanGetTypeID(): return .flag
        default: return nil
        }
    }
}
