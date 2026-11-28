import CoreFoundation
import Foundation

/// A property-list value in a form that can cross threads.
///
/// Two things in this module are property lists handed over by the system as untyped objects: the contents
/// of a `.savedSearch` file, and the attribute values Spotlight returns for a result (strings, dates,
/// numbers, arrays of strings). Both are converted to this type where they are read, so everything above
/// is `Sendable` and can be compared.
public enum PropertyListValue: Sendable, Hashable {
    /// Text.
    case string(String)
    /// A whole number that fits in 64 signed bits (every integer Finder writes does).
    case integer(Int64)
    /// A whole number above `Int64.max`. Kept apart so that writing a file back never changes it.
    case unsignedInteger(UInt64)
    /// A number with a fraction.
    case real(Double)
    /// True or false. Kept apart from the numbers 1 and 0, as property lists keep them apart.
    case bool(Bool)
    /// A point in time.
    case date(Date)
    /// Raw bytes.
    case data(Data)
    /// A list of values.
    case array([PropertyListValue])
    /// Values by name.
    case dictionary([String: PropertyListValue])

    /// Converts what `PropertyListSerialization` or a Spotlight attribute read returned. Nil for an object
    /// that is not a property-list value (`NSNull`, a URL), and for a container holding one.
    public init?(_ object: Any) {
        // A Boolean first: an `NSNumber` made from a Boolean would otherwise read as the integer 0 or 1.
        let reference = object as CFTypeRef
        let type = CFGetTypeID(reference)
        if type == CFBooleanGetTypeID(), let flag = object as? Bool {
            self = .bool(flag)
        } else if type == CFNumberGetTypeID(), let number = object as? NSNumber {
            if CFNumberIsFloatType(number) {
                self = .real(number.doubleValue)
            } else if number.compare(NSNumber(value: Int64.max)) == .orderedDescending {
                self = .unsignedInteger(number.uint64Value)
            } else {
                self = .integer(number.int64Value)
            }
        } else if let text = object as? String {
            self = .string(text)
        } else if let date = object as? Date {
            self = .date(date)
        } else if let data = object as? Data {
            self = .data(data)
        } else if let list = object as? [Any] {
            var values: [PropertyListValue] = []
            values.reserveCapacity(list.count)
            for element in list {
                guard let value = PropertyListValue(element) else { return nil }
                values.append(value)
            }
            self = .array(values)
        } else if let table = object as? [String: Any] {
            var values: [String: PropertyListValue] = [:]
            values.reserveCapacity(table.count)
            for (key, element) in table {
                guard let value = PropertyListValue(element) else { return nil }
                values[key] = value
            }
            self = .dictionary(values)
        } else {
            return nil
        }
    }

    /// The same value as Foundation objects, ready for `PropertyListSerialization`.
    public var foundationObject: Any {
        switch self {
        case .string(let text): return text as NSString
        case .integer(let number): return NSNumber(value: number)
        case .unsignedInteger(let number): return NSNumber(value: number)
        case .real(let number): return NSNumber(value: number)
        case .bool(let flag): return NSNumber(value: flag)
        case .date(let date): return date as NSDate
        case .data(let data): return data as NSData
        case .array(let values): return values.map(\.foundationObject) as NSArray
        case .dictionary(let values): return values.mapValues(\.foundationObject) as NSDictionary
        }
    }

    /// The text of a string value; nil for every other kind.
    public var stringValue: String? {
        if case .string(let text) = self { return text }
        return nil
    }

    /// A whole number as `Int`; nil for every other kind, and for a number that does not fit.
    public var intValue: Int? {
        switch self {
        case .integer(let number): return Int(exactly: number)
        case .unsignedInteger(let number): return Int(exactly: number)
        default: return nil
        }
    }

    /// A number of either kind as `Double`; nil for every other kind.
    public var doubleValue: Double? {
        switch self {
        case .real(let number): return number
        case .integer(let number): return Double(number)
        case .unsignedInteger(let number): return Double(number)
        default: return nil
        }
    }

    /// A Boolean value; nil for every other kind (a number is not read as a Boolean).
    public var boolValue: Bool? {
        if case .bool(let flag) = self { return flag }
        return nil
    }

    /// A date value; nil for every other kind.
    public var dateValue: Date? {
        if case .date(let date) = self { return date }
        return nil
    }

    /// The elements of an array value; nil for every other kind.
    public var arrayValue: [PropertyListValue]? {
        if case .array(let values) = self { return values }
        return nil
    }

    /// The entries of a dictionary value; nil for every other kind.
    public var dictionaryValue: [String: PropertyListValue]? {
        if case .dictionary(let values) = self { return values }
        return nil
    }

    /// The entry of a dictionary value under `key`; nil when this is not a dictionary or has no such key.
    public subscript(key: String) -> PropertyListValue? {
        dictionaryValue?[key]
    }

    /// Every string in an array, however deeply arrays are nested inside it, in order. Elements of other
    /// kinds are left out. (A saved search may store its scopes as arrays inside an array.)
    public var flattenedStrings: [String] {
        switch self {
        case .string(let text): return [text]
        case .array(let values): return values.flatMap(\.flattenedStrings)
        default: return []
        }
    }
}
