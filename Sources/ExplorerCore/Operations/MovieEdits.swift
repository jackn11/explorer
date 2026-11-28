import AVFoundation
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// Changes to a movie or a sound file, and files made from them: a quarter turn, a part cut out. No UI, no
/// sound; nothing is touched but the files named. The picture and sound data are never encoded again: a
/// turn changes only the mark that says which way up the movie is shown, and a cut copies the part's data
/// as it is.
public enum MovieEdits {
    /// True for a file that is a movie by its name's extension (.mov, .mp4, .m4v and the like).
    public static func isMovie(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .video)
    }

    /// The kinds of file a cut can be written as: the ones AVFoundation writes without encoding again.
    /// Nil for anything else (an MP3, a WAV), which cannot be trimmed here.
    public static func writableType(of url: URL) -> AVFileType? {
        switch url.pathExtension.lowercased() {
        case "mov", "qt": return .mov
        case "mp4": return .mp4
        case "m4v": return .m4v
        case "m4a": return .m4a
        default: return nil
        }
    }

    /// Turns the movie a quarter (to the left unless `clockwise`). The new file is built beside the old one
    /// and takes its place in one step, keeping its tags and dates; the movie is never half written.
    @concurrent public static func rotate(_ url: URL, clockwise: Bool) async throws(FileChangeError) {
        let name = url.lastPathComponent
        guard let type = writableType(of: url), type != .m4a else { throw .other("“\(name)” is not a movie that can be turned") }
        let asset = AVURLAsset(url: url)
        let composition = AVMutableComposition()
        var turned = false
        do {
            for track in try await asset.load(.tracks) {
                guard let copy = composition.addMutableTrack(withMediaType: track.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                let range = try await track.load(.timeRange)
                try copy.insertTimeRange(range, of: track, at: range.start)
                if track.mediaType == .video {
                    let (transform, size) = try await track.load(.preferredTransform, .naturalSize)
                    copy.preferredTransform = Self.turned(transform, size: size, clockwise: clockwise)
                    turned = true
                }
            }
        } catch {
            throw .other("“\(name)” is not a movie that can be read")
        }
        guard turned else { throw .other("“\(name)” has no picture to turn") }
        let metadata = (try? await asset.load(.metadata)) ?? []
        try await write(composition, as: type, range: nil, metadata: metadata, inPlaceOf: url)
    }

    /// Cuts the part from `start` to `end` (in seconds) out of a movie or a sound file and writes it
    /// beside the file as "<name> Trimmed.<extension>" (the next free name when that is taken). The file
    /// itself stays as it is. Returns the part's file.
    @concurrent public static func trim(_ url: URL, from start: Double, to end: Double) async throws(FileChangeError) -> URL {
        let name = url.lastPathComponent
        guard let type = writableType(of: url) else { throw .other("“\(name)” is not a kind of file that can be trimmed") }
        guard start.isFinite, end.isFinite, start >= 0, end - start >= 0.01 else { throw .other("there is nothing left of “\(name)” between those two points") }
        let asset = AVURLAsset(url: url)
        let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), end: CMTime(seconds: end, preferredTimescale: 600))
        let metadata = (try? await asset.load(.metadata)) ?? []
        let folder = url.deletingLastPathComponent()
        let temporary = Self.temporary(in: folder, like: url)
        var keepsTemporary = false
        defer { if !keepsTemporary { try? FileManager.default.removeItem(at: temporary) } }
        try await export(asset, as: type, range: range, metadata: metadata, to: temporary)
        let base = url.deletingPathExtension().lastPathComponent + " Trimmed"
        let free = FileNames.firstFree(base + "." + url.pathExtension, hasExtension: true) { FileChanges.exists(folder.appendingPathComponent($0)) }
        let made = folder.appendingPathComponent(free)
        keepsTemporary = true
        try CopyEngine.publish(temporary, as: made)
        return made
    }

    /// How long a movie or a sound file plays, in seconds. Nil when it cannot be read.
    @concurrent public static func duration(of url: URL) async -> Double? {
        guard let time = try? await AVURLAsset(url: url).load(.duration), time.isNumeric else { return nil }
        return time.seconds
    }

    /// The size a movie is shown at (its picture after the mark for the way up): nil for a file without a
    /// picture.
    @concurrent public static func shownSize(of url: URL) async -> CGSize? {
        guard let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
              let (transform, size) = try? await track.load(.preferredTransform, .naturalSize) else { return nil }
        let shown = CGRect(origin: .zero, size: size).applying(transform)
        return CGSize(width: abs(shown.width).rounded(), height: abs(shown.height).rounded())
    }

    // MARK: The way up

    /// The mark for a movie shown a quarter turn further than `transform` shows it. (A movie's picture has
    /// its y growing downwards; the turned picture is moved back into the corner it is drawn from.)
    static func turned(_ transform: CGAffineTransform, size: CGSize, clockwise: Bool) -> CGAffineTransform {
        let shown = CGRect(origin: .zero, size: size).applying(transform)
        let atCorner = transform.concatenating(CGAffineTransform(translationX: -shown.minX, y: -shown.minY))
        let turn = clockwise
            ? CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: shown.height, ty: 0)
            : CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: shown.width)
        return atCorner.concatenating(turn)
    }

    // MARK: Writing

    /// A hidden name beside `url` with its extension (AVFoundation wants the extension of what it writes).
    private static func temporary(in folder: URL, like url: URL) -> URL {
        folder.appendingPathComponent(".explorer-\(UUID().uuidString.prefix(8)).partial." + url.pathExtension)
    }

    /// Writes the asset (or `range` of it) beside `url` and puts it in the file's place in one step.
    private static func write(_ asset: AVAsset, as type: AVFileType, range: CMTimeRange?, metadata: [AVMetadataItem],
                              inPlaceOf url: URL) async throws(FileChangeError) {
        let temporary = Self.temporary(in: url.deletingLastPathComponent(), like: url)
        // (Once it has taken the file's place nothing is left under this name; when it could not, it goes.)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try await export(asset, as: type, range: range, metadata: metadata, to: temporary)
        try PictureEdits.replace(url, with: temporary)
    }

    private static func export(_ asset: AVAsset, as type: AVFileType, range: CMTimeRange?, metadata: [AVMetadataItem],
                               to file: URL) async throws(FileChangeError) {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw .other("the movie cannot be written without encoding it again")
        }
        if let range { session.timeRange = range }
        session.metadata = metadata
        do {
            try await session.export(to: file, as: type)
        } catch {
            throw .other("the movie could not be written (\(error.localizedDescription))")
        }
    }
}
