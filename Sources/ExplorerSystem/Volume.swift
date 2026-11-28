import Foundation

/// One mounted volume, with what Finder needs to know to list it, name it and offer Eject.
///
/// A value, read once from the volume's resource values; `VolumeMonitor` replaces it when anything changes.
public struct Volume: Sendable, Equatable, Identifiable {
    /// The three kinds of volume Finder's sidebar settings tell apart (Settings > Sidebar > Locations).
    public enum Kind: Sendable, Equatable {
        /// A disk built into the Mac: "Hard disks".
        case hardDisk
        /// A disk that can be unplugged or ejected (external disks, disk images, discs): "External disks".
        case ejectable
        /// A volume on another computer: "Connected servers".
        case network
    }

    /// The mount point identifies the volume while it is mounted.
    public var id: URL { url }

    /// Where the volume is mounted (a directory URL: `/` for the startup disk, `/Volumes/…` for most
    /// others).
    public let url: URL
    /// The name Finder shows (`volumeLocalizedName`).
    public var name: String
    /// The media can be ejected by software (`volumeIsEjectable`).
    public var isEjectable: Bool
    /// The media can be taken out of its drive (`volumeIsRemovable`).
    public var isRemovable: Bool
    /// Built into the Mac (`volumeIsInternal`). Nil when the system cannot say, as for disk images.
    public var isInternal: Bool?
    /// On a disk of this Mac rather than on a server (`volumeIsLocal`).
    public var isLocal: Bool
    /// The startup disk (`volumeIsRootFileSystem`).
    public var isRootFileSystem: Bool
    /// Meant to be seen by the user (`volumeIsBrowsable`). False for the system's own helper volumes and
    /// for disk images attached out of sight.
    public var isBrowsable: Bool
    /// Cannot be written to (`volumeIsReadOnly`).
    public var isReadOnly: Bool
    /// Size in bytes, when the volume reports one.
    public var totalCapacity: Int64?
    /// Free space in bytes as the file system counts it.
    public var availableCapacity: Int64?
    /// Free space in bytes including what macOS can clear on demand
    /// (`volumeAvailableCapacityForImportantUsage`). Nil or zero on volumes that do not support it.
    public var availableCapacityForImportantUsage: Int64?

    /// Which of the sidebar's volume switches governs this volume.
    public var kind: Kind {
        if !isLocal { return .network }
        if isInternal == true && !isEjectable && !isRemovable { return .hardDisk }
        return .ejectable
    }

    /// Whether Finder offers Eject for it: every volume except the startup disk.
    public var canBeEjected: Bool { !isRootFileSystem }

    /// A volume with the given properties.
    public init(url: URL, name: String, isEjectable: Bool = false, isRemovable: Bool = false, isInternal: Bool? = nil,
                isLocal: Bool = true, isRootFileSystem: Bool = false, isBrowsable: Bool = true, isReadOnly: Bool = false,
                totalCapacity: Int64? = nil, availableCapacity: Int64? = nil, availableCapacityForImportantUsage: Int64? = nil) {
        self.url = Volume.normalized(url)
        self.name = name
        self.isEjectable = isEjectable
        self.isRemovable = isRemovable
        self.isInternal = isInternal
        self.isLocal = isLocal
        self.isRootFileSystem = isRootFileSystem
        self.isBrowsable = isBrowsable
        self.isReadOnly = isReadOnly
        self.totalCapacity = totalCapacity
        self.availableCapacity = availableCapacity
        self.availableCapacityForImportantUsage = availableCapacityForImportantUsage
    }

    /// The resource values read for every volume.
    static let resourceKeys: [URLResourceKey] = [
        .volumeLocalizedNameKey, .volumeNameKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey,
        .volumeIsLocalKey, .volumeIsRootFileSystemKey, .volumeIsBrowsableKey, .volumeIsReadOnlyKey,
        .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
    ]

    /// One spelling for every mount point, so volumes compare equal however their URL was written:
    /// a directory URL of the standardized path (`/private/var/…` and `/var/…` are the same place).
    static func normalized(_ url: URL) -> URL {
        URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: true)
    }

    /// Reads the volume mounted at `url`, or returns nil when there is none there or it cannot be read.
    ///
    /// Reads the disk: call it off the main thread.
    public init?(mountedAt url: URL) {
        // A URL remembers the resource values it was last asked for. Ask afresh: the volume that was at
        // this place a moment ago may have been ejected since.
        var url = url
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: Set(Volume.resourceKeys)) else { return nil }
        // Any folder answers these keys with its volume's values; only the volume's own root counts.
        guard let root = try? url.resourceValues(forKeys: [.volumeURLKey]).volume,
              Volume.normalized(root).path == Volume.normalized(url).path else { return nil }
        self.init(url: url, values: values)
    }

    private init(url: URL, values: URLResourceValues) {
        self.init(
            url: url,
            name: values.volumeLocalizedName ?? values.volumeName ?? url.lastPathComponent,
            isEjectable: values.volumeIsEjectable ?? false,
            isRemovable: values.volumeIsRemovable ?? false,
            isInternal: values.volumeIsInternal,
            isLocal: values.volumeIsLocal ?? true,
            isRootFileSystem: values.volumeIsRootFileSystem ?? false,
            isBrowsable: values.volumeIsBrowsable ?? false,
            isReadOnly: values.volumeIsReadOnly ?? false,
            totalCapacity: values.volumeTotalCapacity.map(Int64.init),
            availableCapacity: values.volumeAvailableCapacity.map(Int64.init),
            availableCapacityForImportantUsage: values.volumeAvailableCapacityForImportantUsage)
    }

    /// The mounted volumes, in the system's order.
    ///
    /// By default only the ones Finder shows: the listing skips hidden volumes and leaves out any that is
    /// not browsable, so the system's helper volumes and disk images attached out of sight never appear.
    /// With `includingHidden` every mounted volume is returned.
    ///
    /// `FileManager.mountedVolumeURLs` may block while it reads the volumes: call this off the main thread.
    public static func mounted(includingHidden: Bool = false) -> [Volume] {
        let options: FileManager.VolumeEnumerationOptions = includingHidden ? [] : [.skipHiddenVolumes]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: resourceKeys, options: options) ?? []
        var result: [Volume] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(resourceKeys)) else { continue }
            let volume = Volume(url: url, values: values)
            if includingHidden || volume.isBrowsable {
                result.append(volume)
            }
        }
        return result
    }
}

/// Why a volume could not be ejected.
public struct EjectFailure: Error, Sendable, Equatable {
    /// The volume that stayed mounted.
    public let volumeURL: URL
    /// Its name, for the message.
    public let volumeName: String
    /// True when the volume is in use (the system's "unmount busy" error); false for any other reason.
    public let isBusy: Bool
    /// The process that is using the disk, when macOS names one
    /// (`NSFileManagerUnmountDissentingProcessIdentifierErrorKey`).
    public let dissentingProcessID: Int32?
    /// That process's name as the user knows it: an app's display name, else the process name. This is
    /// what Finder's "… because “App” is using it" message needs.
    public let dissentingProcessName: String?
    /// The system error's domain, for logs.
    public let domain: String
    /// The system error's code, for logs.
    public let code: Int
    /// The system's own description of the failure.
    public let systemDescription: String

    /// A failure with the given details.
    public init(volumeURL: URL, volumeName: String, isBusy: Bool, dissentingProcessID: Int32?, dissentingProcessName: String?,
                domain: String, code: Int, systemDescription: String) {
        self.volumeURL = volumeURL
        self.volumeName = volumeName
        self.isBusy = isBusy
        self.dissentingProcessID = dissentingProcessID
        self.dissentingProcessName = dissentingProcessName
        self.domain = domain
        self.code = code
        self.systemDescription = systemDescription
    }

    /// Turns the error `FileManager.unmountVolume` reports into a failure, looking up the name of the
    /// process it blames with `nameOfProcess`.
    init(volume: Volume, error: any Error, nameOfProcess: (Int32) -> String?) {
        let error = error as NSError
        let processID = (error.userInfo[NSFileManagerUnmountDissentingProcessIdentifierErrorKey] as? NSNumber)?.int32Value
        self.init(
            volumeURL: volume.url,
            volumeName: volume.name,
            isBusy: error.domain == NSCocoaErrorDomain && error.code == CocoaError.Code.fileManagerUnmountBusy.rawValue,
            dissentingProcessID: processID,
            dissentingProcessName: processID.flatMap(nameOfProcess),
            domain: error.domain,
            code: error.code,
            systemDescription: error.localizedDescription)
    }
}
