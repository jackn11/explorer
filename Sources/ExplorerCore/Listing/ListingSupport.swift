import Foundation

// Small pieces shared by the reader, the lister, the watcher and the source.

extension ListingFailure {
    /// The failure for an error number the system returned while opening or reading `url`.
    init(errno code: Int32, url: URL) {
        switch code {
        case ENOENT: self = .notFound(url)
        case ENOTDIR: self = .notAFolder(url)
        case EPERM, EACCES: self = .noPermission(url)
        default: self = .other(String(cString: strerror(code)))
        }
    }

    /// The failure for an error Foundation reported while reading `url`. Foundation wraps the system's
    /// error number; when it is there it decides, otherwise Foundation's own code does.
    init(error: any Error, url: URL) {
        if let code = SystemError.number(in: error) {
            self.init(errno: code, url: url)
            return
        }
        let cocoa = error as NSError
        if cocoa.domain == NSCocoaErrorDomain {
            switch cocoa.code {
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError: self = .notFound(url); return
            case NSFileReadNoPermissionError: self = .noPermission(url); return
            default: break
            }
        }
        self = .other(cocoa.localizedDescription)
    }
}

enum SystemError {
    /// The system's error number inside a Foundation error, if it carries one.
    static func number(in error: any Error) -> Int32? {
        var next: NSError? = error as NSError
        // An error can wrap another a few levels deep; a short walk is enough and cannot loop forever.
        for _ in 0..<4 {
            guard let current = next else { return nil }
            if current.domain == NSPOSIXErrorDomain { return Int32(truncatingIfNeeded: current.code) }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return nil
    }

    /// True when the error says there is nothing at the path (rather than that it could not be read).
    static func meansMissing(_ error: any Error) -> Bool {
        if let code = number(in: error) { return code == ENOENT || code == ENOTDIR }
        let cocoa = error as NSError
        return cocoa.domain == NSCocoaErrorDomain
            && (cocoa.code == NSFileNoSuchFileError || cocoa.code == NSFileReadNoSuchFileError)
    }
}

/// Keeps threads that only look at files from downloading them.
///
/// A file kept in iCloud Drive (or by another cloud provider) can be "dataless": its name and attributes are
/// on this Mac, its contents are not, and the system fetches them when something reads the file. Apple's
/// technote TN3150 says which reads do that: reading contents, listing a dataless folder, and looking up
/// anything inside one (`stat` and `getattrlist` fetch "any intermediate folders in the file's path"). Plain
/// attributes of the item itself are served without a download. Of the keys a listing asks for, the ones
/// that can look inside an item are the Launch Services ones (`localizedName`, `localizedTypeDescription`,
/// `contentType`, `isPackage`, `isApplication`): for a folder that looks like a bundle they read its
/// `Info.plist`. A thread that has switched fetching off gets an error (`EDEADLK`) for such a read instead,
/// and Launch Services falls back to what the name alone says.
///
/// An app fetches on access unless it says otherwise (TN3150), which is why inspecting threads switch it
/// off. A test process may have it off for the whole process already (see `getiopolicy_np`), and the
/// tests may not touch a cloud folder: none of this is exercised by them.
enum DatalessFiles {
    /// Runs `body` with fetching switched off for the calling thread, then puts the thread's setting back.
    static func withoutFetching<T>(_ body: () throws -> T) rethrows -> T {
        let previous = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer {
            if previous >= 0 {
                _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, previous)
            }
        }
        return try body()
    }
}

enum FilePaths {
    /// A file URL for a path, spelled exactly as the system spells the URLs it lists.
    ///
    /// The ways of making a file URL do not agree (all seen on this Mac, macOS 27.0):
    ///  - `URL(fileURLWithPath:)` rewrites accented letters into their decomposed form: a name stored as
    ///    "caf" + U+00E9 is listed by the system as `caf%C3%A9` and comes out of it as `cafe%CC%81`.
    ///  - Swift's `URL(fileURLWithFileSystemRepresentation:)` keeps the bytes but leaves ";" as it is, where
    ///    the system writes `%3B`.
    ///  - `NSURL`'s method of the same name (Core Foundation underneath, as the folder enumerator is) gave
    ///    the system's spelling for every name tried.
    /// So this is the one place item URLs are made, and two URLs for one item are always equal.
    static func url(_ path: String, isDirectory: Bool) -> URL {
        path.withCString { NSURL.fileURL(withFileSystemRepresentation: $0, isDirectory: isDirectory, relativeTo: nil) }
    }

    /// The path of a file URL as the bytes the file system gets, or nil when the URL is not a file URL.
    static func path(of url: URL) -> String? {
        guard url.isFileURL else { return nil }
        return url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } }
    }

    /// Where an open file is now (`F_GETPATH`): its real path, with symbolic links resolved and the
    /// spelling the volume stores. Nil when the system cannot say.
    static func path(ofOpenFile descriptor: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) + 1)
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return nil }
        let path = buffer.withUnsafeBufferPointer { $0.baseAddress.map { String(cString: $0) } ?? "" }
        return path.isEmpty ? nil : path
    }

    /// The key two spellings of one item's URL share: its path without a trailing slash. Compared as Swift
    /// strings, so composed and decomposed accents count as the same name (as they do on APFS and HFS+).
    static func key(_ url: URL) -> String {
        var path = url.path
        if path.isEmpty { return url.absoluteString }
        // `path` drops a directory URL's trailing slash, with exceptions (the system's own "/.nofollow"
        // at the top of the disk keeps it), so make sure.
        while path.utf8.count > 1, path.utf8.last == UInt8(ascii: "/") { path.removeLast() }
        return path
    }
}

extension FileItem {
    /// The same attributes under another URL. (An item's URL is fixed once made; a source that has delivered
    /// an item under one spelling of its URL keeps that spelling when it reads the item again.)
    func with(url: URL) -> FileItem {
        var copy = FileItem(url: url, name: name, displayName: displayName, isDirectory: isDirectory, isPackage: isPackage,
                            isApplication: isApplication, isSymbolicLink: isSymbolicLink, isAliasFile: isAliasFile, isHidden: isHidden,
                            isLocked: isLocked, isVolume: isVolume, size: size, allocatedSize: allocatedSize, created: created,
                            modified: modified, added: added, lastOpened: lastOpened, contentType: contentType, kind: kind,
                            tags: tags, labelNumber: labelNumber, cloud: cloud, identity: identity, rank: rank)
        copy.linksToFolder = linksToFolder
        return copy
    }
}
