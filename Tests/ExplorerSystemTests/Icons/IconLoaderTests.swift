import AppKit
import Foundation
import Synchronization
import Testing
@testable import ExplorerSystem

/// The icon loader on files made in a scratch folder, and the pool of threads it reads on.
@Suite struct IconLoaderTests {
    /// How many of the image's pixels are not fully transparent.
    private func visiblePixels(_ image: CGImage) -> Int {
        guard let data = image.dataProvider?.data as Data? else { return 0 }
        var count = 0
        var index = 3
        while index < data.count {
            if data[index] != 0 { count += 1 }
            index += 4
        }
        return count
    }

    @Test func theIconHasThePixelSizeAskedFor() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let file = folder.url.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: file)
        let loader = IconLoader()
        for side in [16, 32, 37, 64, 128, 512] {
            let image = try #require(await loader.icon(forFileAt: file, pixelSize: side, dark: false))
            #expect(image.width == side)
            #expect(image.height == side)
            // A picture, not an empty bitmap.
            #expect(visiblePixels(image) > side * side / 8)
        }
        // A folder has an icon too.
        let image = try #require(await loader.icon(forFileAt: folder.url, pixelSize: 64, dark: true))
        #expect(image.width == 64 && image.height == 64)
    }

    @Test func aPlaceWhereNothingIsHasNoIcon() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let loader = IconLoader()
        #expect(await loader.icon(forFileAt: folder.url.appendingPathComponent("nothing-here.txt"), pixelSize: 32, dark: false) == nil)
        // Sizes that make no sense give nothing, not a crash.
        #expect(await loader.icon(forFileAt: folder.url, pixelSize: 0, dark: false) == nil)
        #expect(await loader.icon(forFileAt: folder.url, pixelSize: -4, dark: false) == nil)
    }

    /// An application's icon is drawn differently in the dark appearance (macOS 27.0); a folder's is not.
    /// The application is one of the system's own.
    @Test func theIconIsDrawnForTheAppearanceAskedFor() async throws {
        let loader = IconLoader()
        let app = URL(fileURLWithPath: "/System/Applications/Calculator.app", isDirectory: true)
        let light = try #require(await loader.icon(forFileAt: app, pixelSize: 128, dark: false))
        let dark = try #require(await loader.icon(forFileAt: app, pixelSize: 128, dark: true))
        let again = try #require(await loader.icon(forFileAt: app, pixelSize: 128, dark: true))
        #expect(dark.dataProvider?.data as Data? == again.dataProvider?.data as Data?)
        #expect(light.dataProvider?.data as Data? != dark.dataProvider?.data as Data?)

        let system = URL(fileURLWithPath: "/System/Library", isDirectory: true)
        let lightFolder = try #require(await loader.icon(forFileAt: system, pixelSize: 128, dark: false))
        let darkFolder = try #require(await loader.icon(forFileAt: system, pixelSize: 128, dark: true))
        #expect(lightFolder.dataProvider?.data as Data? == darkFolder.dataProvider?.data as Data?)
    }

    // MARK: The pool

    @Test func workRunsOffTheMainThreadAndAtMostAsManyAtOnceAsThePoolIsWide() async {
        let pool = WorkPool(label: "test-pool", width: 2)
        let state = Mutex((running: 0, most: 0, onMain: 0))
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    _ = await pool.run {
                        state.withLock { state in
                            state.running += 1
                            state.most = max(state.most, state.running)
                            if Thread.isMainThread { state.onMain += 1 }
                        }
                        Thread.sleep(forTimeInterval: 0.02)
                        state.withLock { $0.running -= 1 }
                    }
                }
            }
        }
        let result = state.withLock { $0 }
        #expect(result.most == 2)
        #expect(result.onMain == 0)
        #expect(result.running == 0)
    }

    @Test func workWhoseTaskIsCancelledBeforeItBeginsIsNeverDone() async {
        let pool = WorkPool(label: "test-pool", width: 1)
        let gate = DispatchSemaphore(value: 0)
        let ran = Mutex<[String]>([])
        let isBusy = Mutex(false)
        // The pool's one thread is busy until the gate opens.
        let first = Task {
            await pool.run {
                isBusy.withLock { $0 = true }
                gate.wait()
                ran.withLock { $0.append("first") }
                return 1
            }
        }
        #expect(await waitUntil { isBusy.withLock { $0 } })
        let second = Task { await pool.run { ran.withLock { $0.append("second") }; return 2 } }
        #expect(await waitUntil { pool.queuedCount == 2 })
        second.cancel()
        // The caller is answered at once, long before the pool gets to it.
        #expect(await second.value == nil)
        #expect(ran.withLock { $0 } == [])
        gate.signal()
        #expect(await first.value == 1)
        #expect(await waitUntil { pool.queuedCount == 0 })
        #expect(ran.withLock { $0 } == ["first"])
    }

    @Test func aTaskThatIsAlreadyCancelledStartsNothing() async {
        let pool = WorkPool(label: "test-pool", width: 1)
        let ran = Mutex(false)
        let task = Task { () -> Int? in
            // Wait until the test has cancelled this task.
            while !Task.isCancelled { await Task.yield() }
            return await pool.run { ran.withLock { $0 = true }; return 1 }
        }
        task.cancel()
        #expect(await task.value == nil)
        #expect(pool.queuedCount == 0)
        #expect(!ran.withLock { $0 })
    }
}
