import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

extension UITests {
    /// The Semantic Search page while the index keeps itself up to date in the background (not only while
    /// the page is open), and films are transcribed.
    /// A stand-in answers for the index; it says when it changed by itself through `changes()`.
    @Suite struct SemanticSearchBackgroundTests {
        private nonisolated final class ChangingSearch: SemanticSearching, @unchecked Sendable {
            let folders = [URL(fileURLWithPath: "/fixtures/Choir", isDirectory: true)]
            private let lock = NSLock()
            private var held = SemanticIndexStatus()
            private var found: [SemanticMatch] = []
            private var continuations: [AsyncStream<SemanticIndexStatus>.Continuation] = []
            private(set) var queries: [String] = []

            init() {
                held.files = 2
                held.passages = 7
                held.seconds = 1.5
                held.revision = 1
                found = [SemanticMatch(url: URL(fileURLWithPath: "/fixtures/Choir/Concert seating.docx"), score: 0.71, snippet: "The altos sit behind the piano"),
                         SemanticMatch(url: URL(fileURLWithPath: "/fixtures/Choir/Tea rota.txt"), score: 0.6, snippet: "Bring cups on Thursday")]
            }

            func status() async -> SemanticIndexStatus { lock.withLock { held } }
            func build(fresh: Bool, onProgress: @escaping @Sendable (SemanticIndexStatus) -> Void) async -> SemanticIndexStatus { await status() }
            func search(_ query: String, limit: Int, within folders: [URL]?) async -> [SemanticMatch] {
                lock.withLock {
                    queries.append(query)
                    return found
                }
            }
            func changes() -> AsyncStream<SemanticIndexStatus> {
                let (stream, continuation) = AsyncStream.makeStream(of: SemanticIndexStatus.self)
                lock.withLock { continuations.append(continuation) }
                return stream
            }
            var asked: [String] { lock.withLock { queries } }

            /// The index changed by itself: a film was read with what is said in it, and now comes first.
            func changeByItself(waitingVideos: Int) {
                let now = lock.withLock {
                    held.files = 3
                    held.passages = 9
                    held.revision += 1
                    held.videosWaiting = waitingVideos
                    found.insert(SemanticMatch(url: URL(fileURLWithPath: "/fixtures/Choir/Warm up.mov"), score: 0.8, snippet: "breathe in slowly for four counts"), at: 0)
                    return (held, continuations)
                }
                for continuation in now.1 { continuation.yield(now.0) }
            }
        }

        /// A change the index made by itself is shown at once: the line under the field says what it
        /// holds now and what is still being transcribed, the words are looked for again, and what was
        /// selected stays selected. A change that is only progress (the index being read) looks for nothing.
        @Test func aChangeByItselfIsShownWithTheSelectionKept() async throws {
            let world = TestWorld()
            let stub = ChangingSearch()
            world.services.semanticSearch = stub
            let page = SemanticSearchViewController(services: world.services)
            page.show(.semanticSearch, selecting: [])
            #expect(await HiddenWindows.waitUntil { page.building == nil && page.status.revision == 1 })
            page.take(query: "altos seating")
            await page.searching?.value
            #expect(page.table.numberOfRows == 2)
            page.table.selectRowIndexes([1], byExtendingSelection: false)
            #expect(page.selectedItems.map(\.name) == ["Tea rota.txt"])

            var reading = await stub.status()
            reading.isBuilding = true
            reading.changedOnly = true
            reading.filesFound = 1
            page.heard(reading)
            #expect(stub.asked == ["altos seating"])

            stub.changeByItself(waitingVideos: 2)
            #expect(await HiddenWindows.waitUntil { page.table.numberOfRows == 3 })
            await page.searching?.value
            #expect(stub.asked == ["altos seating", "altos seating"])
            #expect(page.selectedItems.map(\.name) == ["Tea rota.txt"])
            #expect((page.statusLabel.toolTip ?? "").contains("3 documents, 9 passages"))
            #expect((page.statusLabel.toolTip ?? "").contains("Transcribing 2 videos…"))
            page.close()
        }

        /// What the line says while films and recordings wait to be transcribed.
        @Test func theLineSaysWhatIsBeingTranscribed() {
            var status = SemanticIndexStatus()
            #expect(SemanticSearchViewController.transcribing(status) == "")
            status.videosWaiting = 1
            #expect(SemanticSearchViewController.transcribing(status) == " Transcribing 1 video…")
            status.recordingsWaiting = 3
            #expect(SemanticSearchViewController.transcribing(status) == " Transcribing 1 video and 3 recordings…")
            status.videosWaiting = 0
            status.recordingsWaiting = 1
            #expect(SemanticSearchViewController.transcribing(status) == " Transcribing 1 recording…")
        }
    }
}
