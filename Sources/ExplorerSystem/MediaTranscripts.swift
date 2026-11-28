import AVFoundation
import CoreMedia
import Foundation
import Speech

/// What is said in a film or a sound recording, as text, so that a search by meaning finds it.
public protocol MediaTranscribing: Sendable {
    /// The words said in a file's sound, in order: "" when there is nothing to transcribe (no sound track,
    /// nothing said, a kind that cannot be read), which is final; nil when it could not be done now and may
    /// be tried again later.
    func transcript(of url: URL) async -> String?
}

/// Apple's on-device speech model (Speech's `SpeechAnalyzer` with a `SpeechTranscriber`, macOS 26): nothing
/// leaves the Mac. It asks for no permission (Speech Recognition stays "not determined") and, with the
/// language's model already on the Mac, downloads nothing: tried with a recording made by `say`, 5 seconds
/// of speech written out word for word in 0.19 s (2026-11-27). The sound is taken out of the file with
/// AVFoundation's reader, so a film's sound track is read the same way as an audio file.
public struct AppleMediaTranscriber: MediaTranscribing {
    /// The language listened for: the Mac's own when the model knows it, English otherwise.
    public let locale: Locale
    /// Longer than this, in seconds, a file is not transcribed (`AppleMediaTranscriber.longest`).
    let longest: Double
    /// How much sound, in seconds, is handed over before the model is waited for (`stretch`).
    let stretchLength: Double

    public init(locale: Locale = .current) {
        self.init(locale: locale, longest: Self.longest, stretch: Self.stretch)
    }

    init(locale: Locale, longest: Double, stretch: Double) {
        self.locale = locale
        self.longest = longest
        stretchLength = stretch
    }

    /// Errors that mean "not now", as against "never".
    private struct NotNow: Error {}

    /// Longer than this (three hours), a file is not transcribed.
    static let longest: Double = 3 * 3600
    /// The sound is handed to the model a part at a time, each about this long (five minutes) and ending at
    /// a pause (`transcribe`).
    static let stretch: Double = 300

    public func transcript(of url: URL) async -> String? {
        guard SpeechTranscriber.isAvailable else { return nil }
        let chosen: Locale?
        if let own = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            chosen = own
        } else {
            chosen = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en_US"))
        }
        guard let chosen else { return nil }
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio) else { return "" }
        guard !tracks.isEmpty else { return "" }
        // A feature film or an hours-long recording is found by its name: transcribing it would keep the
        // Mac busy for a long while, in the background, for little.
        if let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds > longest { return "" }
        do {
            return try await Self.transcribe(tracks: tracks, of: asset, locale: chosen, stretch: stretchLength)
        } catch is NotNow {
            return nil
        } catch {
            // The model may want its files fetched first (most Macs have them already; this is for one
            // that does not): asked for once, then tried again.
            let transcriber = SpeechTranscriber(locale: chosen, preset: .transcription)
            if let request = try? await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try? await request.downloadAndInstall()
                return try? await Self.transcribe(tracks: tracks, of: asset, locale: chosen, stretch: stretchLength)
            }
            return nil
        }
    }

    private static func transcribe(tracks: [AVAssetTrack], of asset: AVURLAsset, locale: Locale, stretch: Double) async throws -> String {
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [SpeechTranscriber(locale: locale, preset: .transcription)])
        else { throw NotNow() }
        let reader = try AVAssetReader(asset: asset)
        // The sound as the model takes it: its own sample rate, channels and kind of number.
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: format.commonFormat == .pcmFormatInt16 ? 16 : 32,
            AVLinearPCMIsFloatKey: format.commonFormat != .pcmFormatInt16,
            AVLinearPCMIsNonInterleaved: !format.isInterleaved,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        let samples = reader.outputProvider(for: output)
        do { try reader.start() } catch { throw NotNow() }

        // The sound goes to the model a part at a time, each part about `stretch` seconds and ending at a
        // pause, so that no word is cut in two; the next part is read only when the model is done with
        // this one. (Handed over all at once, a film's whole sound stood in memory while the model worked
        // through it, some hundreds of megabytes for two hours; made to finish at a fixed point instead,
        // the model lost the words around it. Both found in review, 2026-11-27.)
        var said: [String] = []
        var part: [AVAudioPCMBuffer] = []
        var length: Double = 0
        while let ready = try await samples.next() {
            if Task.isCancelled { throw NotNow() }
            let frames = AVAudioFrameCount(ready.withUnsafeSampleBuffer { CMSampleBufferGetNumSamples($0) })
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { continue }
            buffer.frameLength = frames
            let copied = ready.withUnsafeSampleBuffer { sample in
                CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList) == noErr
            }
            guard copied else { continue }
            part.append(buffer)
            length += Double(frames) / format.sampleRate
            // A long stretch without a pause (music, a crowd) is cut all the same, half a minute later.
            if length >= stretch, isQuiet(buffer) || length >= stretch + 30 {
                said.append(try await transcribe(part, locale: locale))
                part = []
                length = 0
            }
        }
        if reader.status == .failed { throw NotNow() }
        if !part.isEmpty { said.append(try await transcribe(part, locale: locale)) }
        return said.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// What is said in one part of the sound.
    private static func transcribe(_ part: [AVAudioPCMBuffer], locale: Locale) async throws -> String {
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        let (input, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        for buffer in part { feed.yield(AnalyzerInput(buffer: buffer)) }
        feed.finish()
        let heard = Task { () throws -> String in
            var said: [String] = []
            for try await result in transcriber.results where result.isFinal {
                let words = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                if !words.isEmpty { said.append(words) }
            }
            return said.joined(separator: " ")
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        do {
            try await analyzer.start(inputSequence: input)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            await analyzer.cancelAndFinishNow()
            heard.cancel()
            throw error
        }
        return try await heard.value
    }

    /// Whether a piece of sound is a pause: its loudness (the root of its mean square) is under a hundredth
    /// of full scale.
    static func isQuiet(_ buffer: AVAudioPCMBuffer) -> Bool {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0 else { return true }
        let interleaved = buffer.format.isInterleaved
        let step = interleaved ? channels : 1
        let count = interleaved ? frames * channels : frames
        var sum: Double = 0
        if let data = buffer.floatChannelData {
            for index in stride(from: 0, to: count, by: step) { sum += Double(data[0][index] * data[0][index]) }
        } else if let data = buffer.int16ChannelData {
            for index in stride(from: 0, to: count, by: step) {
                let value = Double(data[0][index]) / 32768
                sum += value * value
            }
        } else {
            return false
        }
        return (sum / Double(frames)).squareRoot() < 0.01
    }
}

/// The transcripts made so far, by file, each with the size and date the file had when it was transcribed:
/// a file that has changed since is transcribed again. Kept in one file beside the index.
public final class TranscriptStore: @unchecked Sendable {
    struct Entry: Codable, Equatable {
        var size: Int64
        var modified: Double
        var text: String
        /// True when the transcript could not be made (kept as "" so the file is not tried at every
        /// update); they are tried again each time Explorer starts (`forgetFailures`).
        var failed: Bool?
    }

    private let file: URL?
    private let lock = NSLock()
    /// Guarded by `lock`.
    private var entries: [String: Entry] = [:]

    /// - Parameter file: where the transcripts are kept; nil keeps them in memory only.
    public init(file: URL?) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = saved
        }
    }

    /// What was said in the file as it is now; nil when it has not been transcribed in this form.
    func text(for url: URL, stamp: SemanticIndex.Stamp) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[url.path], entry.size == stamp.size, entry.modified == stamp.modified else { return nil }
        return entry.text
    }

    /// Public form of `text(for:stamp:)`, for the file as it is on disk now.
    public func text(for url: URL) -> String? {
        text(for: url, stamp: .of(url))
    }

    /// Keeps what was said in the file as it is now ("" for nothing to transcribe; `failed` when it could
    /// not be made).
    public func save(_ text: String, for url: URL, failed: Bool = false) {
        let stamp = SemanticIndex.Stamp.of(url)
        lock.lock()
        entries[url.path] = Entry(size: stamp.size, modified: stamp.modified, text: text, failed: failed ? true : nil)
        let all = entries
        lock.unlock()
        write(all)
    }

    /// Forgets the files whose transcript could not be made, so that they are tried again.
    public func forgetFailures() {
        lock.lock()
        let before = entries.count
        entries = entries.filter { $0.value.failed != true }
        let changed = entries.count != before
        let all = entries
        lock.unlock()
        if changed { write(all) }
    }

    /// Forgets the transcripts of files that are no longer there.
    public func forgetMissing() {
        lock.lock()
        let before = entries.count
        entries = entries.filter { FileManager.default.fileExists(atPath: $0.key) }
        let changed = entries.count != before
        let all = entries
        lock.unlock()
        if changed { write(all) }
    }

    /// How many transcripts are kept (for tests and the log).
    public var count: Int { lock.withLock { entries.count } }

    private func write(_ all: [String: Entry]) {
        guard let file, let data = try? JSONEncoder().encode(all) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
