import Foundation

/// The rules that turn Finder's lists, the mounted volumes and the tags into the sidebar's rows.
///
/// Pure: no disk access, no system calls. Everything observed about Finder 27.0's sidebar that these rules
/// rest on was read on macOS 27.0 (the lists through `LSSharedFileList`, the row order from
/// Finder's window):
///
/// - **Order.** Recents and Shared without a heading; "Favorites"; "Locations" (iCloud Drive, the home
///   folder, the disks, AirDrop, Trash); "Tags", ending with "All Tags…". The headings and row names are
///   Finder's English strings.
/// - **Favorites** are the entries of the Favorites list, in its order. One that does not resolve (its
///   volume is not mounted, its folder is gone) stays, marked unresolved.
/// - **Locations** come from the Locations list's special entries and from the mounted volumes. A special
///   entry is told by the URL it resolves to: `nwnode://domain-AirDrop`, `x-finder:Trash`,
///   `x-apple-finder:icloud`, and by its identifier for the home folder. Entries that resolve to a
///   `com-apple-sfl://` URL are Finder's placeholders (Computer, Remote Disc, a second iCloud Drive entry)
///   and are never rows.
/// - **Volumes.** A mounted volume shows when the list has an entry for it, or when the list's switch for
///   its kind (hard disks, ejectable volumes, servers) is on or not stored.
/// - **Recents and Shared** are in neither list. Nothing was found that hides Recents, so it always shows;
///   Shared shows unless a list says otherwise (`FinderListNames.showsShared`).
enum SidebarBuilder {
    /// What a list entry stands for, judged by the URL it resolves to.
    enum Place: Equatable {
        case airDrop
        case trash
        case iCloudDrive
        case recents
        case shared
        case computer
        case network
        /// A `com-apple-sfl://` entry: kept by Finder for its own bookkeeping, never shown.
        case placeholder
        /// A file or folder.
        case file(URL)
        /// The entry did not resolve.
        case unresolved
        /// A URL of a kind Explorer does not know.
        case unknown
    }

    /// Finder's canned searches (the paths are in Finder 27.0's binary). A favourite pointing at one of
    /// them stands for the top row of the same name, so it is not shown a second time. No list seen
    /// holds such an entry; older Finders are said to have kept Recents among the favourites this way.
    private static let recentsSearchSuffix = "/Finder.app/Contents/Resources/MyLibraries/myDocuments.cannedSearch"
    private static let sharedSearchSuffix = "/Finder.app/Contents/Resources/MyLibraries/SharedDocuments.cannedSearch"

    static func place(for entry: SidebarListEntry) -> Place {
        guard let url = entry.url else { return .unresolved }
        if url.isFileURL {
            let path = url.standardizedFileURL.path
            if path.hasSuffix(recentsSearchSuffix) { return .recents }
            if path.hasSuffix(sharedSearchSuffix) { return .shared }
            return .file(url)
        }
        switch url.scheme?.lowercased() {
        case "com-apple-sfl":
            return .placeholder
        case "nwnode":
            return url.absoluteString == "nwnode://domain-AirDrop" ? .airDrop : .unknown
        case "x-apple-finder":
            return url.absoluteString == "x-apple-finder:icloud" ? .iCloudDrive : .unknown
        case "x-finder":
            // `x-finder:Trash` is what the Locations list holds. The other forms are the strings Finder
            // 27.0's binary has next to it for its other special places; they were not seen in a list.
            switch url.absoluteString {
            case "x-finder:Trash": return .trash
            case "x-finder:AirDrop": return .airDrop
            case "x-finder:iCloud": return .iCloudDrive
            case "x-finder:AllMyFiles": return .recents
            case "x-finder:Shared": return .shared
            case "x-finder:Computer": return .computer
            case "x-finder:Network": return .network
            default: return .unknown
            }
        default:
            return .unknown
        }
    }

    static func snapshot(favorites: SidebarListContents?, locations: SidebarListContents?, volumes: [Volume],
                         tags: [SidebarTag], home: URL, cloud: [CloudStorageFolder] = []) -> SidebarSnapshot {
        SidebarSnapshot(sections: [
            SidebarSection(kind: .top, title: nil, items: topItems(favorites: favorites, locations: locations)),
            SidebarSection(kind: .favorites, title: "Favorites", items: favoriteItems(favorites, home: home)),
            SidebarSection(kind: .locations, title: "Locations",
                           items: locationItems(locations, volumes: volumes, home: home, cloud: cloud)),
            SidebarSection(kind: .tags, title: "Tags", items: tagItems(tags)),
        ])
    }

    static func topItems(favorites: SidebarListContents?, locations: SidebarListContents?) -> [SidebarItem] {
        var items = [SidebarItem(id: "recents", title: "Recents", kind: .recents)]
        let hidesShared = [favorites, locations].contains { $0?.switches[FinderListNames.showsShared] == false }
        if !hidesShared {
            items.append(SidebarItem(id: "shared", title: "Shared", kind: .shared))
        }
        return items
    }

    static func favoriteItems(_ favorites: SidebarListContents?, home: URL) -> [SidebarItem] {
        var items: [SidebarItem] = []
        for entry in favorites?.entries ?? [] {
            let id = "favorite:\(entry.id)"
            switch place(for: entry) {
            case .unresolved, .unknown:
                // Kept, as Finder keeps it, but marked: Explorer cannot open it as it stands (its volume
                // is not mounted, the folder is gone, or it is a kind of place Explorer does not know,
                // such as a server address). Without a name there is nothing to show.
                if !entry.name.isEmpty {
                    items.append(SidebarItem(id: id, title: entry.name, kind: .unresolved))
                }
            case .file(let url):
                if samePlace(url, home) {
                    items.append(SidebarItem(id: id, title: title(entry, url), kind: .home, url: url))
                } else {
                    // A package (an app in the sidebar) is opened, not browsed into, as any other file.
                    let kind: SidebarItem.Kind = url.hasDirectoryPath && !entry.isPackage ? .folder(url) : .file(url)
                    items.append(SidebarItem(id: id, title: title(entry, url), kind: kind, url: url))
                }
            case .airDrop:
                items.append(SidebarItem(id: id, title: "AirDrop", kind: .airDrop))
            case .trash:
                items.append(SidebarItem(id: id, title: "Trash", kind: .trash))
            case .iCloudDrive:
                items.append(SidebarItem(id: id, title: "iCloud Drive", kind: .iCloudDrive))
            case .computer:
                items.append(SidebarItem(id: id, title: "Computer", kind: .computer))
            case .network:
                items.append(SidebarItem(id: id, title: "Network", kind: .network))
            case .recents, .shared, .placeholder:
                // Recents and Shared have their fixed rows at the top; a placeholder is never a row.
                continue
            }
        }
        return items
    }

    /// The rows of the cloud services' folders (`~/Library/CloudStorage`), which Finder lists under
    /// Locations with the disks.
    static func cloudItems(_ cloud: [CloudStorageFolder]) -> [SidebarItem] {
        cloud.map { SidebarItem(id: "cloud:\($0.url.path)", title: $0.name, kind: .folder($0.url), url: $0.url) }
    }

    static func locationItems(_ locations: SidebarListContents?, volumes: [Volume], home: URL,
                              cloud: [CloudStorageFolder] = []) -> [SidebarItem] {
        guard let locations else {
            // The list cannot be read: show what is known without it, the home folder and every volume.
            return [homeItem(title: home.lastPathComponent, url: home)] + volumeItems(volumes, listed: [], switches: [:])
                + cloudItems(cloud)
        }
        var iCloud: SidebarItem?
        var homeRow: SidebarItem?
        var computer: SidebarItem?
        var network: SidebarItem?
        var airDrop: SidebarItem?
        var trash: SidebarItem?
        var listedVolumes = Set<String>()
        for entry in locations.entries {
            switch place(for: entry) {
            case .iCloudDrive:
                iCloud = iCloud ?? SidebarItem(id: "location:icloud", title: "iCloud Drive", kind: .iCloudDrive)
            case .airDrop:
                airDrop = airDrop ?? SidebarItem(id: "location:airdrop", title: "AirDrop", kind: .airDrop)
            case .trash:
                trash = trash ?? SidebarItem(id: "location:trash", title: "Trash", kind: .trash)
            case .computer:
                computer = computer ?? SidebarItem(id: "location:computer", title: "Computer", kind: .computer)
            case .network:
                network = network ?? SidebarItem(id: "location:network", title: "Network", kind: .network)
            case .file(let url):
                if entry.specialIdentifier == FinderListNames.homeItem || samePlace(url, home) {
                    homeRow = homeRow ?? homeItem(title: title(entry, url), url: url)
                } else {
                    listedVolumes.insert(Volume.normalized(url).path)
                }
            case .recents, .shared, .placeholder, .unresolved, .unknown:
                continue
            }
        }
        // Network is not an entry of the list: Finder shows the row unless its switch is off.
        if network == nil, locations.switches[FinderListNames.showsNetwork] ?? true {
            network = SidebarItem(id: "location:network", title: "Network", kind: .network)
        }
        var items: [SidebarItem] = []
        items.append(contentsOf: [iCloud, homeRow, computer].compactMap { $0 })
        items.append(contentsOf: volumeItems(volumes, listed: listedVolumes, switches: locations.switches))
        items.append(contentsOf: cloudItems(cloud))
        items.append(contentsOf: [airDrop, network, trash].compactMap { $0 })
        return items
    }

    static func volumeItems(_ volumes: [Volume], listed: Set<String>, switches: [String: Bool]) -> [SidebarItem] {
        let shown = volumes.filter { volume in
            if listed.contains(volume.url.path) { return true }
            switch volume.kind {
            case .hardDisk: return switches[FinderListNames.showsHardDisks] ?? true
            case .ejectable: return switches[FinderListNames.showsEjectableVolumes] ?? true
            case .network: return switches[FinderListNames.showsNetworkVolumes] ?? true
            }
        }
        // The startup disk first, then the others in the order the system lists them.
        let ordered = shown.filter(\.isRootFileSystem) + shown.filter { !$0.isRootFileSystem }
        return ordered.map { volume in
            SidebarItem(id: "volume:\(volume.url.path)", title: volume.name,
                        kind: .volume(volume.url, ejectable: volume.canBeEjected), url: volume.url)
        }
    }

    static func tagItems(_ tags: [SidebarTag]) -> [SidebarItem] {
        var items = tags.filter(\.isVisible).map { tag in
            SidebarItem(id: "tag:\(tag.name)", title: tag.name, kind: .tag(name: tag.name, colorIndex: tag.colorIndex))
        }
        items.append(SidebarItem(id: "all-tags", title: "All Tags…", kind: .allTags))
        return items
    }

    private static func homeItem(title: String, url: URL) -> SidebarItem {
        SidebarItem(id: "location:home", title: title, kind: .home, url: url)
    }

    /// The list's name for an entry; some entries have none, and then the file name stands in.
    private static func title(_ entry: SidebarListEntry, _ url: URL) -> String {
        entry.name.isEmpty ? url.lastPathComponent : entry.name
    }

    private static func samePlace(_ first: URL, _ second: URL) -> Bool {
        first.standardizedFileURL.path == second.standardizedFileURL.path
    }
}
