import CoreServices
import ExplorerCore
import Foundation
import UniformTypeIdentifiers

/// What the preview shows about one item beyond its picture, read from the disk and from Spotlight.
nonisolated struct PreviewDetails: Equatable, Sendable {
    /// Finder's Kind ("PNG image").
    var kind: String?
    /// The size in bytes. Nil for a folder.
    var size: Int64?
    var created: Date?
    var modified: Date?
    /// Date Last Opened, which only Spotlight knows. Nil when the item was never opened, or when its
    /// volume is not indexed.
    var lastOpened: Date?
    var tags: [String]?
    /// The lines under Created and Modified while "Show More" is offered: the short list the system keeps
    /// for the kind of file (a picture's dimensions, a sound's duration and sample rate).
    var brief: [Line] = []
    /// The lines there while "Show Less" is offered: the system's full list for the kind.
    var full: [Line] = []

    /// One line of "Information": a caption and a value.
    struct Line: Equatable, Sendable {
        var caption: String
        var value: Value

        enum Value: Equatable, Sendable {
            case text(String)
            /// A date, written in the longest form the line has room for.
            case date(Date)
        }

        init(caption: String, value: Value) {
            self.caption = caption
            self.value = value
        }

        init(caption: String, text: String) {
            self.init(caption: caption, value: .text(text))
        }

        init(caption: String, date: Date) {
            self.init(caption: caption, value: .date(date))
        }
    }
}

/// Reads those details. Everything here waits on the disk or on Spotlight, so it is `async` and does its
/// work off the main thread. `FilePreviewDetails` is the real one; tests may pass their own.
nonisolated protocol PreviewDetailsReading: Sendable {
    /// The details of one item, as the disk and Spotlight have them now.
    func details(of url: URL) async -> PreviewDetails
    /// The sizes, added up, of those of `urls` that are files; folders (and packages) count for nothing.
    /// Nil when none of them is a file that could be read.
    func totalSize(ofFilesAmong urls: [URL]) async -> Int64?
    /// A bundle's files added up (an application, a framework): remembered for the bundle as it is, and
    /// stopped when the task that asked is cancelled. Nil when it could not be worked out.
    func bundleSize(of item: FileItem) async -> Int64?
}

extension PreviewDetailsReading {
    func bundleSize(of item: FileItem) async -> Int64? { nil }
}

nonisolated struct FilePreviewDetails: PreviewDetailsReading {
    private static let keys: Set<URLResourceKey> = [
        .localizedTypeDescriptionKey, .isDirectoryKey, .totalFileSizeKey, .fileSizeKey, .creationDateKey,
        .contentModificationDateKey, .tagNamesKey, .contentTypeKey,
    ]

    func details(of url: URL) async -> PreviewDetails {
        await BackgroundWork.run { Self.read(url) }
    }

    func bundleSize(of item: FileItem) async -> Int64? {
        if let known = PackageSizes.shared.remembered(for: item) { return known }
        let url = item.url
        let size = await BackgroundWork.run(stoppable: { cancelled in PackageSizes.measure(url, stop: { cancelled.isSet }) })
        if let size { PackageSizes.shared.remember(size, for: item) }
        return size
    }

    func totalSize(ofFilesAmong urls: [URL]) async -> Int64? {
        // A selection can hold thousands of files and change before they are all read: the reading stops
        // as soon as the task that asked is cancelled.
        await BackgroundWork.run(stoppable: { cancelled in
            var total: Int64?
            for url in urls {
                if cancelled.isSet { return nil }
                if let size = Self.fileSize(of: url) {
                    total = (total ?? 0) + size
                }
            }
            return total
        })
    }

    /// Reads the disk and asks Spotlight: call it off the main thread.
    static func read(_ url: URL) -> PreviewDetails {
        var url = url
        // A URL remembers the values it was last asked for; the file may have changed since.
        url.removeAllCachedResourceValues()
        var details = PreviewDetails()
        var type: String?
        if let values = try? url.resourceValues(forKeys: keys) {
            details.kind = values.localizedTypeDescription
            if values.isDirectory != true {
                details.size = (values.totalFileSize ?? values.fileSize).map(Int64.init)
            }
            // (A bundle's size is worked out after the rest, `bundleSize(of:)`: adding up an application's
            // files can take seconds, and nothing else should wait for it.)
            details.created = values.creationDate
            details.modified = values.contentModificationDate
            details.tags = values.tagNames ?? []
            type = values.contentType?.identifier
        }
        // Spotlight's record of the item: when it was last opened (no file attribute holds that), and what
        // it knows of the contents. Nothing is read from the file itself, so nothing is fetched from iCloud.
        if let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) {
            details.lastOpened = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
            let kind = type ?? (MDItemCopyAttribute(item, kMDItemContentType) as? String) ?? UTType.item.identifier
            let lines = PreviewInformation.lines(ofType: kind) { MDItemCopyAttribute(item, $0 as CFString) }
            details.brief = lines.brief
            details.full = lines.full
        }
        // A bundle's version, which Finder shows after the dates for a framework or any other bundle
        // ("Version 1.0", 2026-11-26), though neither the system's list of lines for the kind nor Spotlight
        // has it: read from the bundle's own information file.
        if !details.full.contains(where: { $0.caption == versionCaption }), type.map({ UTType($0)?.conforms(to: .bundle) ?? false }) ?? false,
           // (Read from the file each time: `Bundle` keeps what it read for as long as the app runs, so an
           // application updated in place would keep showing its old version.)
           let info = CFBundleCopyInfoDictionaryForURL(url as CFURL) as? [String: Any],
           let version = info["CFBundleShortVersionString"] as? String, !version.isEmpty {
            let line = PreviewDetails.Line(caption: versionCaption, value: .text(version))
            details.brief.append(line)
            details.full.append(line)
        }
        return details
    }

    /// The caption Finder gives a bundle's version.
    static let versionCaption = "Version"

    private static func fileSize(of url: URL) -> Int64? {
        var url = url
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .totalFileSizeKey, .fileSizeKey]),
              values.isDirectory != true else { return nil }
        return (values.totalFileSize ?? values.fileSize).map(Int64.init)
    }
}

/// Which lines "Information" has for a kind of file, and how each value is written: as Finder's preview
/// does it.
///
/// Read from a Finder window on made-up files of each kind:
///  - The lines come from the table the system keeps for every kind of file. Its full list is what Finder
///    shows while "Show Less" is offered, its short list what it shows while "Show More" is offered, each
///    line only when the file has the value, in the table's order, under the table's own names.
///  - Two values share a line: a picture's or a movie's width and height ("Dimensions"), a page's width and
///    height and a picture's dots per inch ("Resolution").
///  - For pictures both lists are Finder's own (the date the content was made, the camera's settings), in
///    the order its window showed for a photo with every camera value set.
///  - The date last opened comes first, right under the two dates.
nonisolated enum PreviewInformation {
    typealias Line = PreviewDetails.Line

    /// The attributes shown for a kind of file: the short list and the full one.
    ///
    /// For everything but pictures they are the system's own two lists for the kind, with the date last
    /// opened moved to the front (Finder has it right under the two dates, before keywords and "Where
    /// from", which the system's list puts first). For pictures both lists are Finder's own.
    static func attributes(ofType type: String) -> (brief: [String], full: [String]) {
        if UTType(type)?.conforms(to: .image) == true { return (pictureBrief, pictureFull) }
        let info = (MDSchemaCopyAttributesForContentType(type as CFString) as? [String: Any]) ?? [:]
        let full = info[kMDAttributeDisplayValues as String] as? [String] ?? []
        // (The short list's key has no name in the system's headers. Finder reads it by this one.)
        let brief = info["kMDAttributePreviewValues"] as? [String] ?? []
        func lastOpenedFirst(_ names: [String]) -> [String] {
            names.contains(lastUsed) ? [lastUsed] + names.filter { $0 != lastUsed } : names
        }
        return (lastOpenedFirst(brief), lastOpenedFirst(full))
    }

    /// Both lists of lines for a file of that kind, `value` giving the file's value of an attribute.
    static func lines(ofType type: String, value: (String) -> Any?) -> (brief: [Line], full: [Line]) {
        let names = attributes(ofType: type)
        return (lines(for: names.brief, value: value), lines(for: names.full, value: value))
    }

    private static let lastUsed = "kMDItemLastUsedDate"
    private static let pixelWidth = "kMDItemPixelWidth"
    private static let pixelHeight = "kMDItemPixelHeight"
    private static let dotsAcross = "kMDItemResolutionWidthDPI"
    private static let dotsDown = "kMDItemResolutionHeightDPI"

    /// Finder's lines for a picture while "Show More" is offered...
    static let pictureBrief = [lastUsed, pixelWidth, pixelHeight, dotsAcross, dotsDown]
    /// ...and while "Show Less" is, in its order (read with a photo that had every one of them, and
    /// keywords, a title, a caption and a place besides, none of which Finder shows for a picture).
    static let pictureFull = [
        lastUsed, "kMDItemContentCreationDate", pixelWidth, pixelHeight, dotsAcross, dotsDown,
        "kMDItemColorSpace", "kMDItemProfileName", "kMDItemAcquisitionMake", "kMDItemAcquisitionModel", "kMDItemAperture",
        "kMDItemExposureTimeSeconds", "kMDItemFocalLength", "kMDItemISOSpeed", "kMDItemFlashOnOff", "kMDItemFNumber",
        "kMDItemExposureProgram", "kMDItemMeteringMode", "kMDItemWhiteBalance", "kMDItemCreator", "kMDItemXMPCredit", "kMDItemLongitude",
        "kMDItemLatitude",
    ]

    /// Two attributes written on one line, "595 × 842": the line's caption, and the two in the order
    /// they are written.
    private static let pairs: [(caption: String, first: String, second: String)] = [
        ("Dimensions", pixelWidth, pixelHeight),
        ("Resolution", "kMDItemPageWidth", "kMDItemPageHeight"),
        ("Resolution", dotsAcross, dotsDown),
    ]

    /// The lines for `names`, in that order, each only when the file has a value for it.
    static func lines(for names: [String], value: (String) -> Any?, title: (String) -> String? = systemTitle) -> [Line] {
        var lines: [Line] = []
        var done = Set<String>()
        for name in names where !done.contains(name) {
            done.insert(name)
            if let pair = pairs.first(where: { $0.first == name || $0.second == name }) {
                done.insert(pair.first)
                done.insert(pair.second)
                guard let first = number(value(pair.first)), let second = number(value(pair.second)), first > 0, second > 0 else { continue }
                // (Finder sets the sign off with hair spaces.)
                lines.append(Line(caption: pair.caption, text: "\(whole(first))\u{200A}×\u{200A}\(whole(second))"))
                continue
            }
            guard let raw = value(name), let written = written(raw, of: name) else { continue }
            lines.append(Line(caption: title(name) ?? name, value: written))
        }
        return lines
    }

    /// The system's own name for an attribute ("Color profile", "Encoding software").
    static func systemTitle(_ name: String) -> String? {
        guard let title = MDSchemaCopyDisplayNameForAttribute(name as CFString) as String?, !title.isEmpty else { return nil }
        return title
    }

    /// How a value is written, or nil for one that says nothing (an empty text, an empty list).
    static func written(_ raw: Any, of name: String) -> Line.Value? {
        if let date = raw as? Date { return .date(date) }
        if let text = raw as? String { return text.isEmpty ? nil : .text(text) }
        if let list = raw as? [Any] {
            let parts = list.compactMap { part -> String? in
                if let text = part as? String { return text.isEmpty ? nil : text }
                if let number = part as? NSNumber { return decimal(number.doubleValue) }
                return nil
            }
            // Finder writes a list from its last entry to its first (four keywords stored as gamma, alpha,
            // delta, beta read "beta, delta, alpha, gamma" in its window), and the places a file came from
            // each on a line of its own.
            return parts.isEmpty ? nil : .text(parts.reversed().joined(separator: name == "kMDItemWhereFroms" ? "\n" : ", "))
        }
        guard let number = raw as? NSNumber else { return nil }
        let amount = number.doubleValue
        switch name {
        case "kMDItemDurationSeconds":
            return .text(clock(amount))
        case "kMDItemAudioSampleRate":
            return .text("\(decimal(amount / 1000, digits: 1)) kHz")
        case "kMDItemAudioChannelCount":
            return .text(amount == 1 ? "Mono" : amount == 2 ? "Stereo" : whole(amount))
        case "kMDItemFNumber":
            return .text("f/\(decimal(amount))")
        case "kMDItemExposureTimeSeconds":
            guard amount > 0 else { return nil }
            return .text(amount < 1 ? "1/\(whole(1 / amount))" : "\(decimal(amount)) s")
        case "kMDItemFocalLength":
            return .text("\(decimal(amount)) mm")
        case "kMDItemFlashOnOff", "kMDItemRedEyeOnOff":
            return .text(amount != 0 ? "Yes" : "No")
        case "kMDItemExposureProgram":
            return .text(named(amount, exposurePrograms))
        case "kMDItemMeteringMode":
            return .text(named(amount, meteringModes))
        case "kMDItemWhiteBalance":
            return .text(amount == 0 ? "Auto" : "Manual")
        case "kMDItemLatitude":
            return .text(angle(amount, positive: "N", negative: "S"))
        case "kMDItemLongitude":
            return .text(angle(amount, positive: "E", negative: "W"))
        case "kMDItemAltitude":
            return .text("\(decimal(amount)) m")
        default:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .text(number.boolValue ? "Yes" : "No") }
            return .text(decimal(amount))
        }
    }

    // Finder's words for a camera's settings (its own table of them, read from its files).
    private static let exposurePrograms = [1: "Manual", 2: "Normal", 3: "Aperture priority", 4: "Shutter priority", 5: "Creative",
                                           6: "Action", 7: "Portrait", 8: "Landscape"]
    private static let meteringModes = [1: "Average", 2: "Center-weighted average", 3: "Spot", 4: "Multi-spot", 5: "Pattern", 6: "Partial",
                                        255: "Other"]

    private static func named(_ amount: Double, _ names: [Int: String]) -> String {
        names[Int(amount)] ?? "Unknown"
    }

    private static func number(_ raw: Any?) -> Double? {
        (raw as? NSNumber)?.doubleValue
    }

    private static func whole(_ amount: Double) -> String {
        String(Int(amount.rounded()))
    }

    /// A number as Finder's lines write one: no grouping, as few digits after the point as it needs.
    /// (Halves round to the even digit, which is how 22.05 kHz comes out as "22 kHz" in Finder too.)
    static func decimal(_ amount: Double, digits: Int = 2) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = digits
        formatter.roundingMode = .halfEven
        return formatter.string(from: NSNumber(value: amount)) ?? String(amount)
    }

    /// A duration: "00:02", "1:02:03".
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600, minutes = total % 3600 / 60, rest = total % 60
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        return hours > 0 ? "\(hours):\(two(minutes)):\(two(rest))" : "\(two(minutes)):\(two(rest))"
    }

    /// A place on the globe: 38° 43' 20.28" N.
    static func angle(_ degrees: Double, positive: String, negative: String) -> String {
        let size = abs(degrees)
        let whole = size.rounded(.down)
        let minutes = ((size - whole) * 60).rounded(.down)
        let seconds = (size - whole) * 3600 - minutes * 60
        return "\(Int(whole))° \(Int(minutes))' \(decimal(seconds))\" \(degrees < 0 ? negative : positive)"
    }
}
