import CoreServices
import CoreText
import ExplorerCore
import ImageIO
import Foundation
import UniformTypeIdentifiers

/// What Get Info shows about one item. Read from the disk and from Spotlight, off the main thread
/// (`InfoReader`); nothing here comes from Finder.
nonisolated struct InfoDetails: Equatable, Sendable {
    /// What someone may do with the item, in Finder's words.
    enum Access: String, Equatable, Sendable {
        case readWrite = "Read & Write"
        case readOnly = "Read only"
        case writeOnly = "Write only (Drop Box)"
        case none = "No Access"

        init(reads: Bool, writes: Bool) {
            switch (reads, writes) {
            case (true, true): self = .readWrite
            case (true, false): self = .readOnly
            case (false, true): self = .writeOnly
            case (false, false): self = .none
            }
        }
    }

    /// One line of Sharing & Permissions: the owner, the group or everyone.
    struct Party: Equatable, Sendable {
        var name: String
        var access: Access
    }

    /// The item's name on disk, with its extension.
    var name = ""
    /// Its name as lists show it (an application's without ".app" while extensions are hidden).
    var displayName = ""
    var kind: String?
    var isDirectory = false
    var isPackage = false
    /// A disk: it has a format and a capacity where a file has a size.
    var isVolume = false
    /// A plain file (not a folder, a package or a disk): what "Stationery pad" and "Open with" are for.
    var isPlainFile: Bool { !isDirectory && !isVolume }
    /// A file's size in bytes, and what it takes on disk. A folder has none until its files are added up
    /// (`InfoReader.measure`).
    var size: Int64?
    var sizeOnDisk: Int64?
    /// How many items a folder holds, all levels counted (after measuring).
    var itemCount: Int?
    /// "Where": the folder the item is in, as Finder writes a path ("Macintosh HD ▸ Users ▸ name").
    var place = ""
    var created: Date?
    var modified: Date?
    var isLocked = false
    /// Finder's "Stationery pad": opening the file opens a copy of it.
    var isStationery = false
    /// Whether the user owns the item (only its owner may lock it or change who may use it).
    var ownedByUser = false
    var hidesExtension = false
    var hasExtension = false
    var tags: [String] = []
    /// The Spotlight comment.
    var comment = ""
    /// The item's version, when it has one (an application's, a font's; macOS's for the startup disk).
    var version: String?
    /// The lines under the dates that only some kinds of item have (a font's full name, a copyright
    /// notice; a disk's format, capacity and what is free and used).
    var extra: [PreviewDetails.Line] = []
    /// A disk's lines: its format, its capacity, what is available and what is used.
    var volume: [PreviewDetails.Line] = []
    /// "More Info": the system's lines for the kind of file, as far as Spotlight has values for them.
    var more: [PreviewDetails.Line] = []
    /// Owner, group, everyone.
    var parties: [Party] = []
    /// Whether the user may change the item.
    var canWrite = false
    /// The application that opens the item (files only).
    var opensWith: URL?
}

/// Reads an item's details and makes the few changes Get Info offers. Everything here waits on the disk or
/// on Spotlight: call it off the main thread.
nonisolated enum InfoReader {
    private static let keys: Set<URLResourceKey> = [
        .nameKey, .localizedNameKey, .localizedTypeDescriptionKey, .isDirectoryKey, .isPackageKey, .isVolumeKey,
        .totalFileSizeKey, .fileSizeKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .creationDateKey,
        .contentModificationDateKey, .isUserImmutableKey, .hasHiddenExtensionKey, .tagNamesKey, .contentTypeKey,
        .isWritableKey, .isApplicationKey,
    ]

    private static let volumeKeys: Set<URLResourceKey> = [
        .volumeLocalizedFormatDescriptionKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
        .volumeAvailableCapacityForImportantUsageKey,
    ]

    /// "1,437,632 bytes".
    static func bytes(_ count: Int64) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: count), number: .decimal) + (count == 1 ? " byte" : " bytes")
    }

    /// "1.4 MB", as Finder writes sizes. (A formatter is made for each: one kept for all would be shared
    /// between threads, which it is not made for.)
    static func size(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    /// The extended attribute Spotlight reads an item's comment from.
    static let commentAttribute = "com.apple.metadata:kMDItemFinderComment"

    static func read(_ url: URL) -> InfoDetails {
        var url = url
        // A URL remembers the values it was last asked for; the item may have changed since.
        url.removeAllCachedResourceValues()
        var details = InfoDetails()
        details.name = url.lastPathComponent
        details.displayName = url.lastPathComponent
        var type: String?
        var isApplication = false
        if let values = try? url.resourceValues(forKeys: keys) {
            details.name = values.name ?? url.lastPathComponent
            details.displayName = values.localizedName ?? details.name
            details.kind = values.localizedTypeDescription
            details.isDirectory = values.isDirectory ?? false
            details.isPackage = values.isPackage ?? false
            details.isVolume = values.isVolume ?? false
            isApplication = values.isApplication ?? false
            if !details.isDirectory {
                details.size = (values.totalFileSize ?? values.fileSize).map(Int64.init)
                details.sizeOnDisk = (values.totalFileAllocatedSize ?? values.fileAllocatedSize).map(Int64.init)
            }
            details.created = values.creationDate
            details.modified = values.contentModificationDate
            details.isLocked = values.isUserImmutable ?? false
            details.hidesExtension = values.hasHiddenExtension ?? false
            details.tags = values.tagNames ?? []
            details.canWrite = values.isWritable ?? false
            type = values.contentType?.identifier
        }
        details.hasExtension = !url.pathExtension.isEmpty
        details.place = place(of: url)
        details.comment = comment(of: url)
        details.isStationery = isStationery(url)
        if isApplication, let built = architecture(ofApplication: url), let kind = details.kind {
            details.kind = kind + " (" + built + ")"
        }
        if let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) {
            let kind = type ?? (MDItemCopyAttribute(item, kMDItemContentType) as? String) ?? UTType.item.identifier
            details.more = PreviewInformation.lines(ofType: kind) { MDItemCopyAttribute(item, $0 as CFString) }.full
            if let version = MDItemCopyAttribute(item, kMDItemVersion) as? String, !version.isEmpty { details.version = version }
            if let name = MDItemCopyAttribute(item, "com_apple_ats_name_full" as CFString) as? String, !name.isEmpty {
                details.extra.append(.init(caption: "Full name", text: name))
            }
            if let notice = MDItemCopyAttribute(item, kMDItemCopyright) as? String, !notice.isEmpty {
                details.extra.append(.init(caption: "Copyright", text: notice))
            }
        }
        if details.version == nil, let type, UTType(type)?.conforms(to: .bundle) == true,
           let info = CFBundleCopyInfoDictionaryForURL(url as CFURL) as? [String: Any],
           let version = info["CFBundleShortVersionString"] as? String, !version.isEmpty {
            details.version = version
        }
        if let type, UTType(type)?.conforms(to: .font) == true { readFont(url, into: &details) }
        if details.isVolume { readVolume(url, into: &details) }
        var status = stat()
        if lstat(url.path, &status) == 0 { details.ownedByUser = status.st_uid == getuid() }
        details.parties = parties(of: url)
        return details
    }

    /// An item's version, as the list's Version column shows it: Spotlight's, else a bundle's own (its
    /// short version string). Nil where there is none.
    static func version(of url: URL) -> String? {
        if let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL),
           let version = MDItemCopyAttribute(item, kMDItemVersion) as? String, !version.isEmpty {
            return version
        }
        if let info = CFBundleCopyInfoDictionaryForURL(url as CFURL) as? [String: Any],
           let version = info["CFBundleShortVersionString"] as? String, !version.isEmpty {
            return version
        }
        return nil
    }

    /// Who shares an item kept in iCloud, as the list's Shared By column shows it: "Me" for an item the
    /// user shares, its owner's name for one shared with the user, nothing for an item that is not shared.
    static func sharedBy(of url: URL) -> String {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        guard let values = try? fresh.resourceValues(forKeys: [.ubiquitousItemIsSharedKey, .ubiquitousSharedItemCurrentUserRoleKey,
                                                               .ubiquitousSharedItemOwnerNameComponentsKey]),
              values.ubiquitousItemIsShared == true else { return "" }
        if values.ubiquitousSharedItemCurrentUserRole == .owner { return "Me" }
        return values.ubiquitousSharedItemOwnerNameComponents.map { PersonNameComponentsFormatter.localizedString(from: $0, style: .default) } ?? ""
    }

    /// Who last changed a shared item kept in iCloud; nothing where the system does not say.
    static func lastModifiedBy(of url: URL) -> String {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        guard let values = try? fresh.resourceValues(forKeys: [.ubiquitousSharedItemMostRecentEditorNameComponentsKey]),
              let editor = values.ubiquitousSharedItemMostRecentEditorNameComponents else { return "" }
        return PersonNameComponentsFormatter.localizedString(from: editor, style: .default)
    }

    /// A font's own lines, read from the font itself where Spotlight has nothing about it: its version, its
    /// full name and its copyright notice (Finder's Info window for Helvetica.ttc has all three).
    private static func readFont(_ url: URL, into details: inout InfoDetails) {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first else { return }
        let font = CTFontCreateWithFontDescriptor(first, 12, nil)
        func name(_ key: CFString) -> String? {
            guard let text = CTFontCopyName(font, key) as String?, !text.isEmpty else { return nil }
            return text
        }
        if details.version == nil { details.version = name(kCTFontVersionNameKey) }
        if !details.extra.contains(where: { $0.caption == "Full name" }), let full = name(kCTFontFullNameKey) {
            details.extra.insert(.init(caption: "Full name", text: full), at: 0)
        }
        if !details.extra.contains(where: { $0.caption == "Copyright" }), let notice = name(kCTFontCopyrightNameKey) {
            details.extra.append(.init(caption: "Copyright", text: notice))
        }
    }

    /// A disk's own lines: its format, its capacity, what is available (what can be freed counted in, as
    /// Finder counts it) and what is used. The startup disk also says which macOS it holds.
    private static func readVolume(_ url: URL, into details: inout InfoDetails) {
        details.size = nil
        details.sizeOnDisk = nil
        guard let values = try? url.resourceValues(forKeys: volumeKeys) else { return }
        if let format = values.volumeLocalizedFormatDescription { details.volume.append(.init(caption: "Format", text: format)) }
        guard let total = values.volumeTotalCapacity.map(Int64.init) else { return }
        details.volume.append(.init(caption: "Capacity", text: size(total)))
        // (What is free now, as Finder's line says it, not the larger figure that counts in what could be
        // freed.)
        let free = values.volumeAvailableCapacity.map(Int64.init)
        if let free {
            details.volume.append(.init(caption: "Available", text: size(free)))
        }
        // (A disk that does not say what it uses itself has its room to itself: what is not free is used.)
        if let used = usedBytes(onVolume: url) ?? free.map({ max(total - $0, 0) }) {
            details.volume.append(.init(caption: "Used", text: bytes(used) + " (" + size(used) + " on disk)"))
        }
        if url.path == "/", details.version == nil,
           let system = NSDictionary(contentsOfFile: "/System/Library/CoreServices/SystemVersion.plist"),
           let version = system["ProductUserVisibleVersion"] as? String ?? system["ProductVersion"] as? String {
            details.version = version
        }
    }

    /// What a disk's own files take. The disks of one container share its room; what one of them uses
    /// itself is the volume attribute "space used" (what `df` prints; the container's capacity less what
    /// is free counts every disk in it). The startup disk is two disks shown as one, the system's and the
    /// data's, and Finder's "Used" for it is the two added.
    static func usedBytes(onVolume url: URL) -> Int64? {
        func used(_ path: String) -> Int64? {
            var wanted = attrlist()
            wanted.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
            // ATTR_VOL_INFO | ATTR_VOL_SPACEUSED.
            wanted.volattr = 0x8000_0000 | 0x0080_0000
            // The answer: its length (four bytes), then the number of bytes used (eight).
            let room = 16
            var answer = [UInt8](repeating: 0, count: room)
            guard getattrlist(path, &wanted, &answer, room, 0) == 0 else { return nil }
            let bytes = answer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
            return bytes >= 0 ? bytes : nil
        }
        guard var total = used(url.path) else { return nil }
        if url.path == "/", let data = used("/System/Volumes/Data") { total += data }
        return total
    }

    /// What an application is built for, in Finder's words: "Apple silicon", "Intel" or "Universal". Nil
    /// when its program cannot be read.
    static func architecture(ofApplication url: URL) -> String? {
        guard let built = Bundle(url: url)?.executableArchitectures?.map(\.intValue), !built.isEmpty else { return nil }
        let arm = built.contains(NSBundleExecutableArchitectureARM64)
        let intel = built.contains(NSBundleExecutableArchitectureX86_64) || built.contains(NSBundleExecutableArchitectureI386)
        switch (arm, intel) {
        case (true, true): return "Universal"
        case (true, false): return "Apple silicon"
        case (false, true): return "Intel"
        case (false, false): return nil
        }
    }

    /// Finder's own notes about a file, kept with it (32 bytes; the flags are the two at offset 8).
    static let finderInfoAttribute = "com.apple.FinderInfo"
    /// The flag for "Stationery pad" among those (`kIsStationery`).
    static let stationeryFlag: UInt16 = 0x0800

    private static func finderInfo(of url: URL) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: 32)
        let read = getxattr(url.path, finderInfoAttribute, &bytes, 32, 0, XATTR_NOFOLLOW)
        return read == 32 ? bytes : nil
    }

    static func isStationery(_ url: URL) -> Bool {
        guard let info = finderInfo(of: url) else { return false }
        return (UInt16(info[8]) << 8 | UInt16(info[9])) & stationeryFlag != 0
    }

    /// Makes the file a stationery pad, or an ordinary file again. False when it cannot be changed.
    @discardableResult
    static func setStationery(_ on: Bool, _ url: URL) -> Bool {
        var info = finderInfo(of: url) ?? [UInt8](repeating: 0, count: 32)
        var flags = UInt16(info[8]) << 8 | UInt16(info[9])
        if on { flags |= stationeryFlag } else { flags &= ~stationeryFlag }
        info[8] = UInt8(flags >> 8)
        info[9] = UInt8(flags & 0xFF)
        // Nothing left to note: the notes go, as Finder takes them away.
        if info.allSatisfy({ $0 == 0 }) {
            let removed = removexattr(url.path, finderInfoAttribute, XATTR_NOFOLLOW)
            return removed == 0 || errno == ENOATTR
        }
        return setxattr(url.path, finderInfoAttribute, info, 32, 0, XATTR_NOFOLLOW) == 0
    }

    /// Changes what the owner (0), the group (1) or everyone else (2) may do with the item. A folder that
    /// may be read may also be opened, as Finder sets it. False when the item is not the user's to change.
    @discardableResult
    static func setAccess(_ access: InfoDetails.Access, forParty party: Int, of url: URL) -> Bool {
        var info = stat()
        guard (0...2).contains(party), lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) != S_IFLNK else { return false }
        let shift = mode_t(6 - 3 * party)
        let isFolder = (info.st_mode & S_IFMT) == S_IFDIR
        let reads = access == .readWrite || access == .readOnly
        let writes = access == .readWrite || access == .writeOnly
        var bits = (info.st_mode >> shift) & 0o1
        if reads { bits |= 0o4 }
        if writes { bits |= 0o2 }
        if isFolder { bits = reads || writes ? bits | 0o1 : bits & ~0o1 }
        let mode = (info.st_mode & 0o7777 & ~(0o7 << shift)) | (bits << shift)
        return chmod(url.path, mode) == 0
    }

    /// The folder an item is in, as Finder's "Where" writes it: the names shown for each folder on the way
    /// from the disk, with "▸" between them.
    static func place(of url: URL) -> String {
        let parent = url.deletingLastPathComponent().path
        let names = FileManager.default.componentsToDisplay(forPath: parent) ?? []
        return names.isEmpty ? parent : names.joined(separator: " ▸ ")
    }

    /// The item's Spotlight comment: kept with the item itself, as a property list in an extended attribute.
    static func comment(of url: URL) -> String {
        let length = getxattr(url.path, commentAttribute, nil, 0, 0, 0)
        guard length > 0 else { return "" }
        var data = Data(count: length)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, commentAttribute, $0.baseAddress, length, 0, 0) }
        guard read > 0, let text = try? PropertyListSerialization.propertyList(from: data.prefix(read), format: nil) as? String else { return "" }
        return text
    }

    /// Writes the comment (an empty one takes it away). False when the item cannot be changed.
    @discardableResult
    static func setComment(_ text: String, of url: URL) -> Bool {
        if text.isEmpty {
            let removed = removexattr(url.path, commentAttribute, 0)
            return removed == 0 || errno == ENOATTR
        }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: text, format: .binary, options: 0) else { return false }
        return data.withUnsafeBytes { setxattr(url.path, commentAttribute, $0.baseAddress, data.count, 0, 0) } == 0
    }

    /// Locks or unlocks the item (Finder's "Locked"). False when it cannot be changed.
    @discardableResult
    static func setLocked(_ locked: Bool, _ url: URL) -> Bool {
        var url = url
        var values = URLResourceValues()
        values.isUserImmutable = locked
        return (try? url.setResourceValues(values)) != nil
    }

    /// Shows or hides the item's extension in its name (Finder's "Hide extension").
    @discardableResult
    static func setHidesExtension(_ hides: Bool, _ url: URL) -> Bool {
        var url = url
        var values = URLResourceValues()
        values.hasHiddenExtension = hides
        return (try? url.setResourceValues(values)) != nil
    }

    /// Who owns the item and what the owner, the group and everyone else may do with it.
    static func parties(of url: URL) -> [InfoDetails.Party] {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return [] }
        let mode = info.st_mode
        func access(_ read: mode_t, _ write: mode_t) -> InfoDetails.Access {
            InfoDetails.Access(reads: mode & read != 0, writes: mode & write != 0)
        }
        var owner = getpwuid(info.st_uid).map { String(cString: $0.pointee.pw_name) } ?? String(info.st_uid)
        if info.st_uid == getuid() { owner += " (Me)" }
        let group = getgrgid(info.st_gid).map { String(cString: $0.pointee.gr_name) } ?? String(info.st_gid)
        return [
            InfoDetails.Party(name: owner, access: access(S_IRUSR, S_IWUSR)),
            InfoDetails.Party(name: group, access: access(S_IRGRP, S_IWGRP)),
            InfoDetails.Party(name: "everyone", access: access(S_IROTH, S_IWOTH)),
        ]
    }

    /// A folder's files added up: their sizes, what they take on disk, and how many items there are, every
    /// level counted. A file that is in the folder under several names (hard links) is added up once, as
    /// Finder adds it (Calculator has one 53-byte file twice: Finder's Info says 4,954,613 bytes where every
    /// name counted gives 4,954,666). `stop` is asked between items; nil when it says to stop or the folder
    /// cannot be read.
    static func measure(_ url: URL, stop: () -> Bool) -> (size: Int64, onDisk: Int64, count: Int)? {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileSizeKey, .fileSizeKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
                                      .linkCountKey, .fileIdentifierKey]
        guard let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else {
            return nil
        }
        var size: Int64 = 0, onDisk: Int64 = 0, count = 0
        var linked = Set<UInt64>()
        for case let item as URL in items {
            if stop() { return nil }
            count += 1
            guard let values = try? item.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            if (values.linkCount ?? 1) > 1, let file = values.fileIdentifier, !linked.insert(file).inserted { continue }
            size += Int64(values.totalFileSize ?? values.fileSize ?? 0)
            onDisk += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return (size, onDisk, count)
    }

    /// A font shown as Finder's Info window shows one: the capitals, the small letters and the digits, each
    /// on a line of its own in the middle of a white strip, as large as lets the capitals fill the width
    /// (measured on Finder's strip for Helvetica: 233 points wide and 50 high, the lines 16.2 points apart,
    /// the first 13.6 under the top). Nil when the file holds no font.
    static func fontSpecimen(of url: URL, width: CGFloat, scale: CGFloat) -> CGImage? {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first, width > 0, scale > 0 else { return nil }
        let texts = ["ABCDEFGHIJKLMNOPQRSTUVWXYZ", "abcdefghijklmnopqrstuvwxyz", "1234567890"]
        let black = CGColor(gray: 0, alpha: 1)
        func line(_ text: String, _ font: CTFont) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): black,
            ]))
        }
        let unit = CTFontCreateWithFontDescriptor(first, 100, nil)
        let widest = texts.map { CGFloat(CTLineGetTypographicBounds(line($0, unit), nil, nil, nil)) }.max() ?? 0
        guard widest > 0 else { return nil }
        let size = min(width / widest * 100, 40)
        let font = CTFontCreateWithFontDescriptor(first, size, nil)
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        let pitch = size * 1.225
        let height = (3.4 + ascent + 2 * pitch + descent + 1).rounded()
        guard let context = CGContext(data: nil, width: Int((width * scale).rounded()), height: Int((height * scale).rounded()),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // (The context's y grows upwards: the first line's foot is its ascent under the top margin.)
        var foot = height - 3.4 - ascent
        for text in texts {
            let words = line(text, font)
            let wide = CGFloat(CTLineGetTypographicBounds(words, nil, nil, nil))
            context.textPosition = CGPoint(x: (width - wide) / 2, y: foot)
            CTLineDraw(words, context)
            foot -= pitch
        }
        return context.makeImage()
    }

    /// A picture file's own image, no longer than `longestSide` pixels, turned the way it is meant to be
    /// seen. Nil when the file is no picture the system reads.
    static func picture(of url: URL, longestSide: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
