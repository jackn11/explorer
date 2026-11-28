import Foundation
import UniformTypeIdentifiers

/// Turns a file URL into a `FileItem`: which attributes a listing asks the system for, and how they map.
public enum FileItemReader {
    /// What a listing shows about an item, except its cloud state: the keys a folder enumerator is given so
    /// that it fetches them while it walks the folder, and the keys one request reads back.
    ///
    /// Two things that are not in this list, and why (both seen on macOS 27.0, also with a fresh URL):
    ///  - `directoryEntryCountKey`: asked of anything that is not a folder, it makes *every* value in the
    ///    answer come back nil.
    ///  - the cloud keys (`cloudKeys`): asked in the same request as `tagNamesKey`, they make the tags come
    ///    back nil. So the cloud state is a second request.
    ///
    /// Cost on this Mac, per item, over 10,000 empty files (2026-11-24; the test `costOfEachGroupOfKeys`
    /// measures it again): names, flags, sizes, dates and identity together 7 µs; `contentType` 1 µs;
    /// `tagNames` 11 µs; `localizedName` 18 µs; `localizedTypeDescription` 19 µs; the cloud keys, in their
    /// own request, 23 µs. About 78 µs in all, of which 70 are the last four.
    public static let keys: [URLResourceKey] = [
        // Names.
        .nameKey, .localizedNameKey,
        // The flags in `FileItem`.
        .isDirectoryKey, .isPackageKey, .isApplicationKey, .isSymbolicLinkKey, .isAliasFileKey, .isHiddenKey,
        .isUserImmutableKey, .isVolumeKey,
        // Sizes.
        .fileSizeKey, .fileAllocatedSizeKey, .totalFileSizeKey, .totalFileAllocatedSizeKey,
        // Dates.
        .creationDateKey, .contentModificationDateKey, .addedToDirectoryDateKey,
        // Kind.
        .contentTypeKey, .localizedTypeDescriptionKey,
        // Tags and the colour label.
        .tagNamesKey, .labelNumberKey,
        // Identity: the file's number on its volume, and the volume.
        .fileIdentifierKey, .volumeUUIDStringKey, .volumeURLKey,
    ]

    /// What `CloudState` is made of. Always asked in a request of its own (see `keys`).
    public static let cloudKeys: [URLResourceKey] = [
        .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey,
        .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey, .ubiquitousItemHasUnresolvedConflictsKey,
        .ubiquitousItemIsSharedKey,
    ]

    /// Who shares an item: asked only for an item `cloudKeys` said is shared, in a request of its own.
    public static let sharerKeys: [URLResourceKey] = [.ubiquitousSharedItemCurrentUserRoleKey, .ubiquitousSharedItemOwnerNameComponentsKey]

    /// `keys` and `cloudKeys` as the sets `URL.resourceValues(forKeys:)` takes.
    static let keySet = Set(keys)
    static let cloudKeySet = Set(cloudKeys)
    static let sharerKeySet = Set(sharerKeys)

    /// Who shares an item, from the values of `sharerKeys`: the user when the item is theirs, else its
    /// owner by name (no name where the system gives none).
    static func sharer(role: URLUbiquitousSharedItemRole?, owner: PersonNameComponents?) -> CloudState.Sharer {
        if role == .owner { return .me }
        let name = owner.map { PersonNameComponentsFormatter.localizedString(from: $0, style: .default) } ?? ""
        return .other(name.isEmpty ? nil : name)
    }

    /// Maps values already read for `url` to a `FileItem`. Touches no disk. `values` holds what `keys` asks
    /// for; `cloud`, when given, what `cloudKeys` asks for (without it the item has no cloud state).
    ///
    /// - Sizes follow Finder's Size column: a file has its logical size (data plus any resource fork), a
    ///   folder has none. A package (an app, a bundle) is a folder to the file system: all four size keys
    ///   return nil for it (checked on macOS 27.0), so its size is nil here too. Finder shows a package's
    ///   total, which it gets by adding up everything inside; that walk does not belong in a listing (an app
    ///   can hold hundreds of thousands of files) and is left to whatever calculates folder sizes.
    /// - A symbolic link or an alias stays itself: the values are the link's own (its size is the length of
    ///   the path it holds), and `isDirectory` is false even when it points at a folder.
    /// - `lastOpened` is not set: it comes from Spotlight and is loaded when a view asks.
    public static func item(_ url: URL, values: URLResourceValues, cloud: URLResourceValues? = nil) -> FileItem {
        let name = values.name ?? url.lastPathComponent
        // Finder shows ":" in a name as "/"; the localized name already has that, the fallback does it here.
        var item = FileItem(url: url, name: name,
                            displayName: values.localizedName ?? name.replacingOccurrences(of: ":", with: "/"))
        let isDirectory = values.isDirectory ?? false
        item.isDirectory = isDirectory
        item.isPackage = values.isPackage ?? false
        item.isApplication = values.isApplication ?? false
        item.isSymbolicLink = values.isSymbolicLink ?? false
        item.isAliasFile = values.isAliasFile ?? false
        item.isHidden = values.isHidden ?? false
        item.isLocked = values.isUserImmutable ?? false
        item.isVolume = values.isVolume ?? false
        if !isDirectory {
            item.size = (values.totalFileSize ?? values.fileSize).map(Int64.init)
            item.allocatedSize = (values.totalFileAllocatedSize ?? values.fileAllocatedSize).map(Int64.init)
        }
        item.created = values.creationDate
        item.modified = values.contentModificationDate
        item.added = values.addedToDirectoryDate
        item.contentType = values.contentType
        item.kind = values.localizedTypeDescription
        item.tags = values.tagNames ?? []
        item.labelNumber = values.labelNumber ?? 0
        if let cloud {
            item.cloud = cloudState(isUbiquitous: cloud.isUbiquitousItem, status: cloud.ubiquitousItemDownloadingStatus,
                                    isDownloading: cloud.ubiquitousItemIsDownloading, isUploading: cloud.ubiquitousItemIsUploading,
                                    isUploaded: cloud.ubiquitousItemIsUploaded,
                                    hasUnresolvedConflicts: cloud.ubiquitousItemHasUnresolvedConflicts,
                                    isShared: cloud.ubiquitousItemIsShared)
        }
        if let file = values.fileIdentifier {
            // A volume without a UUID is known by where it is mounted.
            item.identity = FileIdentity(volume: values.volumeUUIDString ?? values.volume?.path ?? "", file: file)
        }
        return item
    }

    /// Whether a symbolic link ends at a folder that is not a package (`FileItem.linksToFolder`). Follows
    /// the link, which can wait on a network share or an automounted place: call it off the main thread,
    /// and never in the middle of a listing (`LinkTargetSource` asks it afterwards, one link at a time).
    public static func leadsToFolder(_ url: URL) -> Bool {
        let end = url.resolvingSymlinksInPath()
        guard let values = try? end.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) else { return false }
        return values.isDirectory == true && values.isPackage != true
    }

    /// Reads the item at `url` from disk now. The values are fresh: whatever the URL had cached from an
    /// earlier read is thrown away first, and the item's own URL carries no cached values either.
    ///
    /// The item's URL has `url`'s path, byte for byte, and ends in "/" exactly when the item is a directory,
    /// the way the system lists directories. An item read on its own equals the same item read as part of
    /// a listing, URL included.
    ///
    /// Reads the disk: call it off the main thread. It never makes iCloud download anything (see
    /// `DatalessFiles`). Throws Foundation's error when there is nothing at `url` or it cannot be read.
    public static func read(_ url: URL) throws -> FileItem {
        try DatalessFiles.withoutFetching {
            var fresh = url
            fresh.removeAllCachedResourceValues()
            return try item(reading: fresh)
        }
    }

    /// Asks `url` for its values, taking what the URL has cached (a listing's enumerator has fetched them
    /// already), and maps them. The caller has made sure nothing can be downloaded.
    static func item(reading url: URL) throws -> FileItem {
        let values = try url.resourceValues(forKeys: keySet)
        // A request of its own, or the tags are lost. An item whose cloud state cannot be read has none.
        let cloud = try? url.resourceValues(forKeys: cloudKeySet)
        // Who shares it is asked only of an item that is shared: one more request for those few.
        var sharer: CloudState.Sharer?
        if cloud?.ubiquitousItemIsShared == true {
            let shared = try? url.resourceValues(forKeys: sharerKeySet)
            sharer = Self.sharer(role: shared?.ubiquitousSharedItemCurrentUserRole, owner: shared?.ubiquitousSharedItemOwnerNameComponents)
        }
        let isDirectory = values.isDirectory ?? false
        // The item gets a URL made here from the path's bytes, whoever made `url`: the ways of making a
        // file URL do not all spell one file the same (see `FilePaths.url`), and an item must have one URL
        // however it was read. A new URL also carries none of the values just read: cached on the item's
        // URL they would be handed, stale, to whoever asks that URL later, and they would cost memory for
        // every row.
        var itemURL: URL
        if let path = FilePaths.path(of: url) {
            itemURL = FilePaths.url(path, isDirectory: isDirectory)
        } else {
            itemURL = url
            itemURL.removeAllCachedResourceValues()
        }
        var made = item(itemURL, values: values, cloud: cloud)
        made.cloud?.sharer = sharer
        return made
    }

    /// The cloud state for the values of `cloudKeys`: present only for items a cloud provider syncs (iCloud
    /// Drive and the like). For anything else the system gives no value at all for `isUbiquitous`.
    static func cloudState(isUbiquitous: Bool?, status: URLUbiquitousItemDownloadingStatus?, isDownloading: Bool?,
                           isUploading: Bool?, isUploaded: Bool?, hasUnresolvedConflicts: Bool?, isShared: Bool?) -> CloudState? {
        guard isUbiquitous == true else { return nil }
        let download: CloudState.Download
        if status == .notDownloaded {
            download = .notDownloaded
        } else if status == .downloaded {
            download = .downloaded
        } else {
            // "Current", or no status given: the item is here.
            download = .current
        }
        return CloudState(download: download, isDownloading: isDownloading ?? false, isUploading: isUploading ?? false,
                          isUploaded: isUploaded ?? true, hasUnresolvedConflicts: hasUnresolvedConflicts ?? false,
                          isShared: isShared ?? false)
    }
}
