import CoreImage
import Vision
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Changes to what is in a picture file, and files made from pictures: a quarter turn, a PDF. No UI, no
/// sound; nothing is touched but the files named. Call these off the main thread.
public enum PictureEdits {
    /// Turns the picture in the file a quarter (to the left unless `clockwise`).
    ///
    /// A JPEG or a TIFF keeps its picture data untouched: only the mark that says which way up it is shown
    /// changes, so nothing is lost however often it is turned. Other pictures (PNG, HEIC, …) are written
    /// again with their pixels turned, in the format they had. The new file is built beside the old one
    /// and takes its place in one step, keeping its tags and dates; the picture is never half written.
    public static func rotate(_ url: URL, clockwise: Bool) throws(FileChangeError) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let type = CGImageSourceGetType(source) else {
            throw FileChanges.exists(url) ? .other("it is not a picture that can be read") : .notFound(url)
        }
        guard CGImageSourceGetCount(source) == 1 else { throw .other("it holds more than one picture") }
        let properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let current = (properties[kCGImagePropertyOrientation] as? NSNumber).flatMap { CGImagePropertyOrientation(rawValue: $0.uint32Value) } ?? .up
        let turned = Self.turned(current, clockwise: clockwise)

        let temporary = url.deletingLastPathComponent().appendingPathComponent(".explorer-\(UUID().uuidString.prefix(8)).partial")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, type, 1, nil) else {
            throw .other("pictures of this kind can’t be written")
        }
        let kind = UTType(type as String)
        if kind?.conforms(to: .jpeg) == true || kind?.conforms(to: .tiff) == true {
            // The picture data as it is, with another mark for the way up.
            let options: [CFString: Any] = [kCGImageDestinationOrientation: turned.rawValue]
            var error: Unmanaged<CFError>?
            guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &error) else {
                let reason = error?.takeRetainedValue()
                throw .other(reason.map { CFErrorCopyDescription($0) as String } ?? "the picture could not be written")
            }
        } else {
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil), let upright = Self.drawn(image, as: turned) else {
                throw .other("the picture could not be read")
            }
            var kept = properties
            // The pixels are the right way up now; sizes are the new picture's own.
            kept[kCGImagePropertyOrientation] = 1
            kept[kCGImagePropertyPixelWidth] = nil
            kept[kCGImagePropertyPixelHeight] = nil
            if var tiff = kept[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = nil
                kept[kCGImagePropertyTIFFDictionary] = tiff
            }
            if turned.swapsSides(comparedWith: .up), let across = kept[kCGImagePropertyDPIWidth], let down = kept[kCGImagePropertyDPIHeight] {
                kept[kCGImagePropertyDPIWidth] = down
                kept[kCGImagePropertyDPIHeight] = across
            }
            kept[kCGImageDestinationLossyCompressionQuality] = 0.92
            CGImageDestinationAddImage(destination, upright, kept as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw .other("the picture could not be written") }
        }
        try replace(url, with: temporary)
    }

    /// Makes one PDF of the pictures, a page for each in their order, each page as large as its picture,
    /// in the folder of the first and named after it ("Photo.pdf", or "Photo 2.pdf" when that is taken).
    /// Returns the PDF. Nothing is replaced.
    public static func makePDF(of pictures: [URL]) throws(FileChangeError) -> URL {
        guard let first = pictures.first else { throw .other("there is nothing to make a PDF of") }
        let folder = first.deletingLastPathComponent()
        let temporary = folder.appendingPathComponent(".explorer-\(UUID().uuidString.prefix(8)).partial")
        var keepsTemporary = false
        defer { if !keepsTemporary { try? FileManager.default.removeItem(at: temporary) } }
        guard let context = CGContext(temporary as CFURL, mediaBox: nil, nil) else { throw .notPermitted(folder) }
        var pages = 0
        for url in pictures {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                continue
            }
            let properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
            let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber).flatMap { CGImagePropertyOrientation(rawValue: $0.uint32Value) } ?? .up
            guard let upright = orientation == .up ? image : Self.drawn(image, as: orientation) else { continue }
            // A picture's size on paper: its pixels at the dots per inch it names (72 when it names none).
            let across = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
            let down = (properties[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue ?? 72
            let sideways = orientation.swapsSides(comparedWith: .up)
            let width = Double(upright.width) * 72 / max(sideways ? down : across, 1)
            let height = Double(upright.height) * 72 / max(sideways ? across : down, 1)
            var box = CGRect(x: 0, y: 0, width: width, height: height)
            context.beginPage(mediaBox: &box)
            context.draw(upright, in: box)
            context.endPage()
            pages += 1
        }
        context.closePDF()
        guard pages > 0 else { throw .other("none of them is a picture that can be read") }
        let base = first.deletingPathExtension().lastPathComponent
        let name = FileNames.firstFree(base + ".pdf", hasExtension: true) { FileChanges.exists(folder.appendingPathComponent($0)) }
        let made = folder.appendingPathComponent(name)
        keepsTemporary = true
        try CopyEngine.publish(temporary, as: made)
        return made
    }

    // MARK: Convert Image

    /// The kinds of picture Finder's Convert Image writes.
    public enum Format: String, Sendable, CaseIterable {
        case jpeg
        case png
        case heif

        /// Finder's name for it in the sheet.
        public var title: String {
            switch self {
            case .jpeg: return "JPEG"
            case .png: return "PNG"
            case .heif: return "HEIF"
            }
        }

        /// The extension the converted picture gets.
        public var fileExtension: String {
            switch self {
            case .jpeg: return "jpeg"
            case .png: return "png"
            case .heif: return "heic"
            }
        }

        var typeIdentifier: String {
            switch self {
            case .jpeg: return "public.jpeg"
            case .png: return "public.png"
            case .heif: return "public.heic"
            }
        }
    }

    /// Finder's sizes for a converted picture: its longest side in pixels, or as large as it is.
    public enum Size: String, Sendable, CaseIterable {
        case small
        case medium
        case large
        case actual

        public var title: String {
            switch self {
            case .small: return "Small"
            case .medium: return "Medium"
            case .large: return "Large"
            case .actual: return "Actual Size"
            }
        }

        /// The longest side in pixels; nil for the picture's own size. A picture is never made larger.
        public var longestSide: Int? {
            switch self {
            case .small: return 320
            case .medium: return 640
            case .large: return 1280
            case .actual: return nil
            }
        }
    }

    /// Writes a copy of the picture in another format, beside it and named after it ("Photo.jpeg", or
    /// "Photo 2.jpeg" when that is taken), the right way up, no larger than `size` says. `keepsDetails`
    /// carries over what the picture says about itself (camera, place, dates); without it only the
    /// picture goes. Returns the copy. Nothing is replaced.
    public static func convert(_ url: URL, to format: Format, size: Size = .actual, keepsDetails: Bool = true) throws(FileChangeError) -> URL {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else {
            throw .other("“\(url.lastPathComponent)” is not a picture that can be read")
        }
        let properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let width = (properties[kCGImagePropertyPixelWidth] as? Int) ?? 0, height = (properties[kCGImagePropertyPixelHeight] as? Int) ?? 0
        // Drawn upright at the size wanted (never larger than it is).
        let longest = max(width, height, 1)
        let side = min(size.longestSide ?? longest, longest)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: side]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw .other("“\(url.lastPathComponent)” is not a picture that can be read")
        }
        let folder = url.deletingLastPathComponent()
        let temporary = folder.appendingPathComponent(".explorer-\(UUID().uuidString.prefix(8)).partial")
        var keepsTemporary = false
        defer { if !keepsTemporary { try? FileManager.default.removeItem(at: temporary) } }
        guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, format.typeIdentifier as CFString, 1, nil) else {
            throw .notPermitted(folder)
        }
        var kept: [CFString: Any] = [:]
        if keepsDetails {
            kept = properties
            // The copy is upright and has its own size: what the original said about those no longer holds.
            for key in [kCGImagePropertyOrientation, kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight] { kept[key] = nil }
            if var tiff = kept[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = nil
                kept[kCGImagePropertyTIFFDictionary] = tiff
            }
        }
        CGImageDestinationAddImage(destination, image, kept as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw .other("the picture could not be written") }
        let base = url.deletingPathExtension().lastPathComponent
        let name = FileNames.firstFree(base + "." + format.fileExtension, hasExtension: true) { FileChanges.exists(folder.appendingPathComponent($0)) }
        let made = folder.appendingPathComponent(name)
        keepsTemporary = true
        try CopyEngine.publish(temporary, as: made)
        return made
    }

    // MARK: Remove Background

    /// Finder's Remove Background: a PNG copy of the picture with everything but its subjects made clear,
    /// beside it and named "<name> Background Removed.png" (the next free name when that is taken). The
    /// subjects are found by the system (Vision's foreground mask, on this Mac; nothing leaves it). Throws
    /// when the picture cannot be read or no subject is found in it. Returns the copy; nothing is replaced.
    public static func removeBackground(of url: URL) throws(FileChangeError) -> URL {
        let name = url.lastPathComponent
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else {
            throw .other("“\(name)” is not a picture that can be read")
        }
        // The picture upright, at its own size.
        let properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let side = max((properties[kCGImagePropertyPixelWidth] as? Int) ?? 0, (properties[kCGImagePropertyPixelHeight] as? Int) ?? 0, 1)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: side]
        guard let upright = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw .other("“\(name)” is not a picture that can be read")
        }
        let handler = VNImageRequestHandler(cgImage: upright, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        do {
            try handler.perform([request])
        } catch {
            throw .other("the subject of “\(name)” could not be looked for")
        }
        guard let found = request.results?.first, !found.allInstances.isEmpty else {
            throw .other("no subject was found in “\(name)”")
        }
        let cut: CVPixelBuffer
        do {
            cut = try found.generateMaskedImage(ofInstances: found.allInstances, from: handler, croppedToInstancesExtent: false)
        } catch {
            throw .other("the background of “\(name)” could not be removed")
        }
        let folder = url.deletingLastPathComponent()
        let temporary = folder.appendingPathComponent(".explorer-\(UUID().uuidString.prefix(8)).partial")
        var keepsTemporary = false
        defer { if !keepsTemporary { try? FileManager.default.removeItem(at: temporary) } }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        do {
            try CIContext().writePNGRepresentation(of: CIImage(cvPixelBuffer: cut), to: temporary, format: .RGBA8, colorSpace: space)
        } catch {
            throw .notPermitted(folder)
        }
        let base = url.deletingPathExtension().lastPathComponent + " Background Removed"
        let free = FileNames.firstFree(base + ".png", hasExtension: true) { FileChanges.exists(folder.appendingPathComponent($0)) }
        let made = folder.appendingPathComponent(free)
        keepsTemporary = true
        try CopyEngine.publish(temporary, as: made)
        return made
    }

    // MARK: The way up

    /// The mark for a picture shown a quarter turn further than `orientation` shows it.
    static func turned(_ orientation: CGImagePropertyOrientation, clockwise: Bool) -> CGImagePropertyOrientation {
        // To the left: up, left, down, right; and for mirrored pictures the same round among their four.
        let plain: [CGImagePropertyOrientation] = [.up, .left, .down, .right]
        let mirrored: [CGImagePropertyOrientation] = [.upMirrored, .leftMirrored, .downMirrored, .rightMirrored]
        for round in [plain, mirrored] {
            if let index = round.firstIndex(of: orientation) {
                return round[(index + (clockwise ? 3 : 1)) % 4]
            }
        }
        return orientation
    }

    /// The picture as it is shown when `orientation` is its mark: the pixels themselves turned (and
    /// mirrored), in the picture's own colours where a drawing can be made in them.
    static func drawn(_ image: CGImage, as orientation: CGImagePropertyOrientation) -> CGImage? {
        let width = image.width, height = image.height
        let sideways = orientation.swapsSides(comparedWith: .up)
        let newWidth = sideways ? height : width, newHeight = sideways ? width : height
        guard let context = context(like: image, width: newWidth, height: newHeight) else { return nil }
        let w = CGFloat(width), h = CGFloat(height)
        // (Drawings have their origin at the lower left; a positive angle turns to the left.)
        switch orientation {
        case .up, .upMirrored:
            break
        case .down, .downMirrored:
            context.translateBy(x: w, y: h)
            context.rotate(by: .pi)
        case .left, .leftMirrored:
            context.translateBy(x: h, y: 0)
            context.rotate(by: .pi / 2)
        case .right, .rightMirrored:
            context.translateBy(x: 0, y: w)
            context.rotate(by: -.pi / 2)
        @unknown default:
            break
        }
        switch orientation {
        case .upMirrored, .downMirrored, .leftMirrored, .rightMirrored:
            // Mirrored before it is turned.
            context.translateBy(x: w, y: 0)
            context.scaleBy(x: -1, y: 1)
        default:
            break
        }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()
    }

    /// A drawing as like the picture as drawings can be: its colour space when that is one a drawing can
    /// have, 16 bits a colour for pictures that have more than 8, see-through when the picture is.
    private static func context(like image: CGImage, width: Int, height: Int) -> CGContext? {
        let hasAlpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let deep = image.bitsPerComponent > 8
        let space = image.colorSpace
        var attempts: [(CGColorSpace, UInt32, Int)] = []
        if let space, space.model == .monochrome, !hasAlpha {
            attempts.append((space, CGImageAlphaInfo.none.rawValue, deep ? 16 : 8))
        }
        let alpha = (hasAlpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue
        if let space, space.model == .rgb {
            if deep { attempts.append((space, CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue, 16)) }
            attempts.append((space, alpha, 8))
        }
        if let plain = CGColorSpace(name: CGColorSpace.sRGB) { attempts.append((plain, alpha, 8)) }
        for (space, info, bits) in attempts {
            if let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: bits, bytesPerRow: 0, space: space, bitmapInfo: info) {
                return context
            }
        }
        return nil
    }

    /// The file built aside takes the place of the one it was made from, which keeps its tags, its dates
    /// and its place in the folder.
    static func replace(_ url: URL, with temporary: URL) throws(FileChangeError) {
        var failure: FileChangeError?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &coordinationError) { target in
            do {
                _ = try FileManager.default.replaceItemAt(target, withItemAt: temporary)
            } catch {
                failure = .notPermitted(target)
            }
        }
        if let failure { throw failure }
        if let coordinationError { throw .other(coordinationError.localizedDescription) }
    }
}

extension CGImagePropertyOrientation {
    /// Whether a picture shown this way has its sides swapped compared with one shown the other way.
    func swapsSides(comparedWith other: CGImagePropertyOrientation) -> Bool {
        func isSideways(_ orientation: CGImagePropertyOrientation) -> Bool {
            [.left, .leftMirrored, .right, .rightMirrored].contains(orientation)
        }
        return isSideways(self) != isSideways(other)
    }
}
