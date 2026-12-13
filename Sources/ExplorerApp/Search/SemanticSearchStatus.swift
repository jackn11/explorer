import Foundation
import ExplorerCore
import ExplorerSystem

/// What the search bar says of the index a search by meaning reads: a few words in the bar (`short`), the
/// whole of it as their tooltip (`full`).
enum SemanticSearchStatus {
    /// In place of the counts when even the best match is far from what was asked.
    static let far = "No close matches"
    /// Without a model to read with, nothing can be searched by meaning.
    static let noModel = "Apple’s language model isn’t on this Mac"
    static let noModelInFull = "Apple’s language model isn’t on this Mac, so nothing can be searched by meaning."

    /// The few words: how many documents are indexed, or how far the indexing is.
    static func short(_ status: SemanticIndexStatus) -> String {
        guard status.modelAvailable else { return noModel }
        if let fraction = status.modelDownload { return "Getting the search model… \(Int(fraction * 100))%" }
        if status.isBuilding, !(status.changedOnly && status.filesFound == 0) {
            if status.filesFound == 0 { return "Looking for documents…" }
            return "Indexing \(status.filesRead.formatted(.number)) of \(status.filesFound.formatted(.number))…"
        }
        if let fraction = status.pictureModelDownload { return "Getting the picture model… \(Int(fraction * 100))%" }
        guard status.passages > 0 else { return "Nothing indexed yet" }
        return status.files == 1 ? "1 document" : "\(status.files.formatted(.number)) documents"
    }

    /// The whole of it: the folders, how long the indexing took, what was left out, what is being
    /// transcribed, the models.
    static func full(_ status: SemanticIndexStatus, folders: [URL]) -> String {
        guard status.modelAvailable else { return noModelInFull }
        if let fraction = status.modelDownload {
            return "Downloading the search model, once (about 200 MB): \(Int(fraction * 100))%."
        }
        let fallback = status.modelDownloadFailed
            ? " The search model could not be downloaded, so Apple’s general model is used until Explorer starts again." : ""
        return sentence(status, folders: folders) + fallback + pictures(status)
    }

    /// What is said of pictures read by what they show: how far the picture model's download is, that it
    /// waits for a connection that does not cost, that it failed, or how many pictures and videos are read
    /// that way; "" when none are.
    static func pictures(_ status: SemanticIndexStatus) -> String {
        if let fraction = status.pictureModelDownload {
            return " Downloading the picture model, once (about 660 MB): \(Int(fraction * 100))%."
        }
        if status.pictureModelWaits {
            return " The picture model is downloaded once this Mac is off a phone’s hotspot and Low Data Mode; until then pictures are found by their words."
        }
        if status.pictureModelDownloadFailed {
            return " The picture model could not be downloaded yet, so pictures are found by their words for now."
        }
        guard status.pictures > 0 else { return "" }
        return status.pictures == 1 ? " 1 picture or video found by what it shows." : " \(status.pictures.formatted(.number)) pictures and videos found by what they show."
    }

    private static func sentence(_ status: SemanticIndexStatus, folders: [URL]) -> String {
        let places = folders.map { FileNames.shown($0.lastPathComponent) }.joined(separator: ", ")
        // While only what changed is read, the words stay as they are unless something did change.
        if status.isBuilding, !(status.changedOnly && status.filesFound == 0) {
            if status.filesFound == 0 { return "Looking for documents in \(places)…" }
            let what = status.changedOnly ? "new or changed documents" : "documents"
            return "Reading \(status.filesRead) of \(status.filesFound) \(what) in \(places)…"
        }
        guard status.passages > 0 else { return "Nothing indexed yet in \(places)." }
        let seconds = status.seconds < 10 ? String(format: "%.1f", status.seconds) : String(Int(status.seconds.rounded()))
        let model = status.model.isEmpty ? "" : " Model: \(status.model)."
        let leftOut = status.filesLeftOut > 0
            ? " \(status.filesLeftOut.formatted(.number)) older documents left out (the most recent are read)." : ""
        return "\(status.files.formatted(.number)) documents, \(status.passages.formatted(.number)) passages from \(places), indexed in \(seconds) seconds."
            + leftOut + transcribing(status) + model
    }

    /// " Transcribing 2 videos and 1 recording…" while what is said in them is being written out; "" otherwise.
    static func transcribing(_ status: SemanticIndexStatus) -> String {
        func counted(_ count: Int, _ one: String, _ many: String) -> String? {
            count == 0 ? nil : "\(count) \(count == 1 ? one : many)"
        }
        let parts = [counted(status.videosWaiting, "video", "videos"), counted(status.recordingsWaiting, "recording", "recordings")].compactMap { $0 }
        return parts.isEmpty ? "" : " Transcribing " + parts.joined(separator: " and ") + "…"
    }
}
