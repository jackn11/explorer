import AppKit
import Foundation
import QuickLookThumbnailing
import Testing
@testable import ExplorerSystem

/// An experiment: do the icons macOS hands out carry what Finder shows on them? Measured on files made in
/// a scratch folder (an alias, a symbolic link, a locked file, a tagged folder), each compared pixel by
/// pixel with the plain icon. The numbers are printed for the record; what was found on macOS 27.0 is
/// asserted, so a system that behaves differently is noticed.
@Suite struct IconBadgeExperimentTests {
    private func pixels(_ image: CGImage?) -> Data? {
        image?.dataProvider?.data as Data?
    }

    /// How many pixels differ between two bitmaps of the same size; -1 when they cannot be compared.
    private func differing(_ first: CGImage?, _ second: CGImage?) -> Int {
        guard let a = pixels(first), let b = pixels(second), a.count == b.count else { return -1 }
        var count = 0
        var index = 0
        while index + 3 < a.count {
            if a[index] != b[index] || a[index + 1] != b[index + 1] || a[index + 2] != b[index + 2] || a[index + 3] != b[index + 3] {
                count += 1
            }
            index += 4
        }
        return count
    }

    private func icon(_ url: URL) -> CGImage? {
        IconLoader.render(iconOfFileAt: url.path, pixelSize: 128, dark: false)
    }

    /// The icon the system's thumbnail generator gives for the file (its "icon" representation), which is
    /// where Finder's own icons come from.
    private func generatedIcon(_ url: URL) async -> CGImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 128, height: 128), scale: 1, representationTypes: .icon)
        request.iconMode = true
        return await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation?.cgImage)
            }
        }
    }

    @Test func whatTheSystemsIconsCarry() async throws {
        let folder = try TestFolder()
        let locked = folder.url.appendingPathComponent("locked.txt")
        defer {
            // A locked file cannot be removed until it is unlocked.
            try? (locked as NSURL).setResourceValue(false, forKey: .isUserImmutableKey)
            folder.remove()
        }
        let plain = folder.url.appendingPathComponent("plain.txt")
        try Data("hello".utf8).write(to: plain)
        try Data("hello".utf8).write(to: locked)
        try (locked as NSURL).setResourceValue(true, forKey: .isUserImmutableKey)
        let link = folder.url.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: plain)
        let alias = folder.url.appendingPathComponent("plain alias")
        try URL.writeBookmarkData(try plain.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil), to: alias)
        let plainFolder = folder.url.appendingPathComponent("Folder", isDirectory: true)
        let taggedFolder = folder.url.appendingPathComponent("Tagged", isDirectory: true)
        try FileManager.default.createDirectory(at: plainFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: taggedFolder, withIntermediateDirectories: true)
        try (taggedFolder as NSURL).setResourceValue(["Red"], forKey: .tagNamesKey)
        let folderLink = folder.url.appendingPathComponent("FolderLink")
        try FileManager.default.createSymbolicLink(at: folderLink, withDestinationURL: plainFolder)
        #expect(try taggedFolder.resourceValues(forKeys: [.tagNamesKey]).tagNames == ["Red"])

        let total = 128 * 128
        let plainIcon = try #require(icon(plain))
        let folderIcon = try #require(icon(plainFolder))
        // Control: the same file twice gives the same pixels, so any difference below means something.
        #expect(differing(plainIcon, icon(plain)) == 0)
        #expect(differing(folderIcon, icon(plainFolder)) == 0)

        let linkDifference = differing(plainIcon, icon(link))
        let aliasDifference = differing(plainIcon, icon(alias))
        let lockDifference = differing(plainIcon, icon(locked))
        let folderLinkDifference = differing(folderIcon, icon(folderLink))
        let tagDifference = differing(folderIcon, icon(taggedFolder))
        // The same question asked of the two other public sources of a file's icon.
        let effective = { (url: URL) -> CGImage? in
            guard let image = (try? url.resourceValues(forKeys: [.effectiveIconKey]))?.effectiveIcon as? NSImage else { return nil }
            return IconLoader.draw(image, pixelSize: 128, dark: false)
        }
        let effectiveTagDifference = differing(effective(plainFolder), effective(taggedFolder))
        let generatedTagDifference = differing(await generatedIcon(plainFolder), await generatedIcon(taggedFolder))
        let generatedLockDifference = differing(await generatedIcon(plain), await generatedIcon(locked))

        print("""
            badges (pixels that differ from the plain icon, of \(total)): \
            symbolic link \(linkDifference), alias file \(aliasDifference), locked file \(lockDifference), \
            link to a folder \(folderLinkDifference), red-tagged folder \(tagDifference); \
            red-tagged folder through the effective-icon resource value \(effectiveTagDifference), \
            through the thumbnail generator's icon \(generatedTagDifference); \
            locked file through the thumbnail generator's icon \(generatedLockDifference)
            """)

        // Found on macOS 27.0: arrows and locks are in the workspace's icons, as small badges.
        #expect(linkDifference > 0 && linkDifference < total / 4)
        #expect(lockDifference > 0 && lockDifference < total / 4)
        #expect(folderLinkDifference > 0 && folderLinkDifference < total / 4)
        #expect(aliasDifference > 0)
        // And a tag does not tint the folder's icon, whichever public source is asked.
        #expect(tagDifference == 0)
        #expect(effectiveTagDifference == 0)
    }
}
