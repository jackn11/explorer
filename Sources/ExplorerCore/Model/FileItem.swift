import Foundation
import UniformTypeIdentifiers

/// One item in a file view: a snapshot of its attributes as last read from disk.
///
/// A value type so it can cross threads freely: listings are read off the main thread and delivered to the
/// views on the main actor. Optional attributes are nil when the file system has no value for them or when
/// they have not been loaded yet (`lastOpened` comes from Spotlight and is loaded only when a view asks).
public struct FileItem: Sendable, Equatable, Identifiable {
    public var id: URL { url }

    /// The item's URL as listed (not resolved: an alias or symbolic link stays itself).
    public let url: URL
    /// The name on disk (a name Finder shows with "/" has ":" here).
    public var name: String
    /// The name as Finder shows it: localized, and without the extension when that is hidden.
    public var displayName: String

    public var isDirectory: Bool
    /// A directory presented as a single file (an app, a bundle).
    public var isPackage: Bool
    public var isApplication: Bool
    public var isSymbolicLink: Bool
    /// A Finder alias file or a symbolic link (what `URLResourceKey.isAliasFileKey` reports).
    public var isAliasFile: Bool
    public var isHidden: Bool
    /// Finder's "Locked" (the user-immutable flag).
    public var isLocked: Bool
    public var isVolume: Bool

    /// Logical size in bytes. Nil for folders (until a folder size has been calculated).
    public var size: Int64?
    /// Size on disk in bytes.
    public var allocatedSize: Int64?
    public var created: Date?
    public var modified: Date?
    /// When the item was added to its folder (not supported by every volume).
    public var added: Date?
    /// Date Last Opened, from Spotlight. Loaded on request.
    public var lastOpened: Date?

    public var contentType: UTType?
    /// Finder's Kind ("Folder", "PDF document").
    public var kind: String?
    public var tags: [String]
    /// The legacy colour label, 0 (none) to 7.
    public var labelNumber: Int
    /// Present only for items in iCloud Drive or another cloud-synced folder.
    public var cloud: CloudState?
    /// Stays the same when the item is renamed or moved within its volume.
    public var identity: FileIdentity?

    /// True when the item is browsed into like a folder (a directory that is not a package).
    public var isFolder: Bool { isDirectory && !isPackage }
    /// A symbolic link whose end is a folder (a directory that is not a package). Finder's column view
    /// browses into it like a folder, with the folder's arrow (seen in /System/Library/Frameworks,
    /// 2026-11-26); everything else treats the link as itself. Not set by the reader, which never follows a
    /// link: a folder's listing sets it afterwards (`LinkTargetSource` in the app).
    public var linksToFolder = false
    /// Its place among the results of a search that ranks them, 0 the best (a search by meaning lists the
    /// files that come closest to what was asked first); nil everywhere else. Sorting by relevance goes by
    /// it.
    public var rank: Int?

    public init(url: URL, name: String, displayName: String, isDirectory: Bool = false, isPackage: Bool = false,
                isApplication: Bool = false, isSymbolicLink: Bool = false, isAliasFile: Bool = false, isHidden: Bool = false,
                isLocked: Bool = false, isVolume: Bool = false, size: Int64? = nil, allocatedSize: Int64? = nil,
                created: Date? = nil, modified: Date? = nil, added: Date? = nil, lastOpened: Date? = nil,
                contentType: UTType? = nil, kind: String? = nil, tags: [String] = [], labelNumber: Int = 0,
                cloud: CloudState? = nil, identity: FileIdentity? = nil, rank: Int? = nil) {
        self.url = url
        self.name = name
        self.displayName = displayName
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isApplication = isApplication
        self.isSymbolicLink = isSymbolicLink
        self.isAliasFile = isAliasFile
        self.isHidden = isHidden
        self.isLocked = isLocked
        self.isVolume = isVolume
        self.size = size
        self.allocatedSize = allocatedSize
        self.created = created
        self.modified = modified
        self.added = added
        self.lastOpened = lastOpened
        self.contentType = contentType
        self.kind = kind
        self.tags = tags
        self.labelNumber = labelNumber
        self.cloud = cloud
        self.identity = identity
        self.rank = rank
    }
}

/// Where a cloud-synced item stands.
public struct CloudState: Sendable, Equatable {
    public enum Download: Sendable, Equatable {
        /// Only in the cloud.
        case notDownloaded
        /// On this Mac, but a newer version exists in the cloud.
        case downloaded
        /// On this Mac and up to date.
        case current
    }

    public var download: Download
    public var isDownloading: Bool
    public var isUploading: Bool
    public var isUploaded: Bool
    public var hasUnresolvedConflicts: Bool
    public var isShared: Bool
    /// Who shares the item, for one that is shared: nil for an item that is not shared, and for one read
    /// by something that did not ask.
    public var sharer: Sharer?

    /// Who shares an item that is shared through iCloud.
    public enum Sharer: Sendable, Equatable {
        /// The user shares it with others.
        case me
        /// Someone else shares it with the user: their name, where the system gives one.
        case other(String?)
    }

    public init(download: Download, isDownloading: Bool = false, isUploading: Bool = false, isUploaded: Bool = true,
                hasUnresolvedConflicts: Bool = false, isShared: Bool = false, sharer: Sharer? = nil) {
        self.download = download
        self.isDownloading = isDownloading
        self.isUploading = isUploading
        self.isUploaded = isUploaded
        self.hasUnresolvedConflicts = hasUnresolvedConflicts
        self.isShared = isShared
        self.sharer = sharer
    }
}

/// Identifies an item independently of its name and place on a volume.
public struct FileIdentity: Sendable, Hashable {
    /// The volume's UUID string (or its mount path when the volume has none).
    public let volume: String
    /// The file system's identifier for the item on that volume.
    public let file: UInt64

    public init(volume: String, file: UInt64) {
        self.volume = volume
        self.file = file
    }
}
