import Foundation
import Testing
@testable import ExplorerApp

/// The lines of "Information" against what a Finder window showed for made-up files of each kind
/// (2026-11-25, Finder 27.0): which lines, in which order, under which names, written how.
@Suite struct PreviewInformationTests {
    private func lines(_ type: String, _ values: [String: Any]) -> (brief: [String], full: [String]) {
        let both = PreviewInformation.lines(ofType: type) { values[$0] }
        func written(_ line: PreviewDetails.Line) -> String {
            if case .text(let text) = line.value { return "\(line.caption): \(text)" }
            return "\(line.caption): (a date)"
        }
        return (both.brief.map(written), both.full.map(written))
    }

    private let by = "\u{200A}×\u{200A}"

    @Test func aPDFHasTheSystemsLinesInTheSystemsOrder() {
        var values: [String: Any] = [
            "kMDItemKeywords": ["alpha", "beta"], "kMDItemTitle": "Reference Report", "kMDItemAuthors": ["Explorer Reference"],
            "kMDItemDescription": "Layout", "kMDItemVersion": "1.3", "kMDItemNumberOfPages": 3, "kMDItemPageWidth": 595, "kMDItemPageHeight": 842,
            "kMDItemSecurityMethod": "None", "kMDItemCreator": "Explorer Reference",
            "kMDItemEncodingApplications": ["Reference Writer Version 1.0 (Build 1A100) PDF Context"],
            // What Finder does not show for a PDF, though the file has it:
            "kMDItemContentCreationDate": Date(), "kMDItemTotalBitRate": 14,
        ]
        var both = lines("com.adobe.pdf", values)
        // While "Show More" is offered a PDF has nothing beyond its two dates.
        #expect(both.brief == [])
        // (Finder writes a list from its last entry to its first.)
        #expect(both.full == ["Keywords: beta, alpha", "Title: Reference Report", "Authors: Explorer Reference", "Description: Layout", "Version: 1.3",
                              "Pages: 3", "Resolution: 595\(by)842", "Security: None", "Content Creator: Explorer Reference",
                              "Encoding software: Reference Writer Version 1.0 (Build 1A100) PDF Context"])
        // Once it has been opened, the date is a line of both lists, right under the two dates; the places
        // it came from are each on a line of their own, the last first (as Finder showed them for a PDF
        // with four keywords and two places).
        values["kMDItemLastUsedDate"] = Date()
        values["kMDItemWhereFroms"] = ["https://example.com/files/Keywords.pdf", "https://example.com/"]
        values["kMDItemKeywords"] = ["gamma", "alpha", "delta", "beta"]
        both = lines("com.adobe.pdf", values)
        #expect(both.brief == ["Last opened: (a date)"])
        #expect(Array(both.full.prefix(4)) == ["Last opened: (a date)", "Keywords: beta, delta, alpha, gamma",
                                               "Where from: https://example.com/\nhttps://example.com/files/Keywords.pdf", "Title: Reference Report"])
    }

    @Test func aPhotoHasFindersOwnLinesForPictures() {
        let values: [String: Any] = [
            "kMDItemContentCreationDate": Date(), "kMDItemPixelWidth": 1600, "kMDItemPixelHeight": 1200, "kMDItemResolutionWidthDPI": 144,
            "kMDItemResolutionHeightDPI": 144, "kMDItemColorSpace": "RGB", "kMDItemProfileName": "Display P3",
            "kMDItemAcquisitionMake": "Reference Cameras", "kMDItemAcquisitionModel": "RC-1", "kMDItemAperture": 2.97,
            "kMDItemExposureTimeSeconds": 0.008333333333333333, "kMDItemFocalLength": 24, "kMDItemISOSpeed": 200, "kMDItemFlashOnOff": 0,
            "kMDItemFNumber": 2.8, "kMDItemExposureProgram": 2, "kMDItemMeteringMode": 5, "kMDItemWhiteBalance": 0,
            "kMDItemCreator": "Explorer Reference", "kMDItemLongitude": -9.1393, "kMDItemLatitude": 38.7223,
            "kMDItemXMPCredit": "Reference Credit", "kMDItemLastUsedDate": Date(),
            // In the file, not in Finder's lines for a picture:
            "kMDItemAltitude": 16, "kMDItemHasAlphaChannel": false, "kMDItemOrientation": 0, "kMDItemPixelCount": 1_920_000,
            "kMDItemKeywords": ["zeta", "alpha", "middle"], "kMDItemTitle": "A title", "kMDItemDescription": "A caption for the photo",
            "kMDItemHeadline": "A headline", "kMDItemCity": "Lisbon", "kMDItemWhereFroms": ["https://example.com/"],
        ]
        let both = lines("public.jpeg", values)
        #expect(both.brief == ["Last opened: (a date)", "Dimensions: 1600\(by)1200", "Resolution: 144\(by)144"])
        #expect(both.full == [
            "Last opened: (a date)", "Content created: (a date)", "Dimensions: 1600\(by)1200", "Resolution: 144\(by)144", "Color space: RGB",
            "Color profile: Display P3", "Device make: Reference Cameras", "Device model: RC-1", "Aperture value: 2.97", "Exposure time: 1/120",
            "Focal length: 24 mm", "ISO speed: 200", "Flash: No", "F number: f/2.8", "Exposure program: Normal", "Metering mode: Pattern",
            "White balance: Auto", "Content Creator: Explorer Reference", "Credit: Reference Credit", "Longitude: 9° 8' 21.48\" W",
            "Latitude: 38° 43' 20.28\" N",
        ])
        // A plain picture: what Finder showed for a PNG made here.
        let plain = lines("public.png", ["kMDItemContentCreationDate": Date(), "kMDItemPixelWidth": 640, "kMDItemPixelHeight": 400,
                                         "kMDItemColorSpace": "RGB", "kMDItemProfileName": "sRGB IEC61966-2.1", "kMDItemHasAlphaChannel": true])
        #expect(plain.brief == ["Dimensions: 640\(by)400"])
        #expect(plain.full == ["Content created: (a date)", "Dimensions: 640\(by)400", "Color space: RGB", "Color profile: sRGB IEC61966-2.1"])
    }

    @Test func soundsAndMoviesAreWrittenAsFinderWritesThem() {
        let sound = lines("public.aiff-audio", ["kMDItemDurationSeconds": 0.8778231292517007, "kMDItemAudioChannelCount": 1,
                                                "kMDItemAudioSampleRate": 22050, "kMDItemBitsPerSample": 16, "kMDItemAudioBitRate": 352_800])
        #expect(sound.brief == ["Duration: 00:01", "Sample rate: 22 kHz", "Bits per sample: 16"])
        #expect(sound.full == ["Duration: 00:01", "Audio channels: Mono", "Sample rate: 22 kHz", "Bits per sample: 16"])
        let movie = lines("com.apple.quicktime-movie", ["kMDItemPixelWidth": 320, "kMDItemPixelHeight": 240, "kMDItemCodecs": ["H.264"],
                                                        "kMDItemDurationSeconds": 2, "kMDItemTotalBitRate": 14])
        #expect(movie.brief == ["Dimensions: 320\(by)240", "Duration: 00:02"])
        #expect(movie.full == ["Dimensions: 320\(by)240", "Codecs: H.264", "Duration: 00:02"])
        // A plain text file and an archive have nothing beyond their dates.
        #expect(lines("public.plain-text", ["kMDItemContentCreationDate": Date()]).full == [])
        #expect(lines("public.zip-archive", [:]).full == [])
    }

    @Test func numbersAreWrittenAsFindersLinesWriteThem() {
        #expect(PreviewInformation.clock(2) == "00:02")
        #expect(PreviewInformation.clock(75.4) == "01:15")
        #expect(PreviewInformation.clock(3723) == "1:02:03")
        #expect(PreviewInformation.decimal(22.05, digits: 1) == "22")
        #expect(PreviewInformation.decimal(44.1, digits: 1) == "44.1")
        #expect(PreviewInformation.decimal(48, digits: 1) == "48")
        #expect(PreviewInformation.decimal(2026) == "2026")
        #expect(PreviewInformation.angle(-33.8688, positive: "N", negative: "S") == "33° 52' 7.68\" S")
        #expect(PreviewInformation.written(NSNumber(value: 2), of: "kMDItemAudioChannelCount") == .text("Stereo"))
        #expect(PreviewInformation.written(NSNumber(value: 6), of: "kMDItemAudioChannelCount") == .text("6"))
        #expect(PreviewInformation.written(NSNumber(value: 3), of: "kMDItemExposureProgram") == .text("Aperture priority"))
        #expect(PreviewInformation.written(NSNumber(value: 2.5), of: "kMDItemExposureTimeSeconds") == .text("2.5 s"))
        #expect(PreviewInformation.written("", of: "kMDItemTitle") == nil)
        #expect(PreviewInformation.written([String](), of: "kMDItemKeywords") == nil)
    }
}
