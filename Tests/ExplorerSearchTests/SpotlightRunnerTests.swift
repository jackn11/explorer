import CoreServices
import Foundation
import Synchronization
import Testing
@testable import ExplorerSearch

/// Posts one of the engine's notifications for a runner's query the way the engine does (default centre,
/// the query as the object), from whatever thread calls this. The result objects are made from paths: an
/// item made for a file is equal to the one a query holds for that file and hashes alike (a test below
/// checks it), which is all the runner's bookkeeping goes by.
func postEngineNotification(_ name: CFString?, for query: Unchecked<MDQuery?>, added: [String] = [],
                            changed: [String] = [], removed: [String] = []) throws {
    func items(_ paths: [String]) throws -> [MDItem] {
        try paths.map { try #require(MDItemCreate(kCFAllocatorDefault, $0 as CFString)) }
    }
    var info: [String: Any] = [:]
    if !added.isEmpty { info[try #require(kMDQueryUpdateAddedItems) as String] = try items(added) }
    if !changed.isEmpty { info[try #require(kMDQueryUpdateChangedItems) as String] = try items(changed) }
    if !removed.isEmpty { info[try #require(kMDQueryUpdateRemovedItems) as String] = try items(removed) }
    let object: MDQuery = try #require(query.value)
    NotificationCenter.default.post(name: Notification.Name(try #require(name) as String), object: object, userInfo: info)
}

/// Waits until an engine object has been released.
func isReleased<Object: AnyObject>(_ reference: WeakReference<Object>, within timeout: Duration = .seconds(10)) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while reference.object != nil {
        if ContinuousClock.now >= deadline { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}

private let applications = SpotlightQueries.kind(.applications)
private let calculator = "/System/Applications/Calculator.app"
private let finder = "/System/Library/CoreServices/Finder.app"

extension SpotlightTests {
    /// How the runner behaves: where and in what order events arrive, how it ends, what it remembers. These
    /// are also the points the first experiment with MDQuery left open.
    @Suite struct SpotlightRunnerTests {
        // MARK: Swift 6, result objects as keys

        @Test func theRunnerIsBuiltInSwift6ModeAndCanCrossThreads() {
            #expect(SpotlightQueryRunner.swiftLanguageMode == 6)
            func mustBeSendable<T: Sendable>(_: T.Type) -> Bool { true }
            #expect(mustBeSendable(SpotlightQueryRunner.self))
            #expect(mustBeSendable(SpotlightRequest.self))
            #expect(mustBeSendable(SpotlightEvent.self))
            #expect(mustBeSendable(SpotlightResult.self))
            #expect(mustBeSendable(SpotlightQueryRunner.Handler.self))
        }

        @Test func resultObjectsWorkAsDictionaryKeys() throws {
            let query = try #require(MDQueryCreate(kCFAllocatorDefault, applications as CFString, nil, nil))
            MDQuerySetSearchScope(query, [SystemFolders.applications] as CFArray, 0)
            #expect(MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)))
            defer { MDQueryStop(query) }
            let count = MDQueryGetResultCount(query)
            #expect(count > 50)

            func result(at index: Int) throws -> MDItem {
                Unmanaged<MDItem>.fromOpaque(try #require(MDQueryGetResultAtIndex(query, index))).takeUnretainedValue()
            }
            var paths: [MDItem: String] = [:]
            for index in 0..<count {
                let item = try result(at: index)
                paths[item] = try #require(MDItemCopyAttribute(item, kMDItemPath) as? String)
            }
            // One entry per result: different files are different keys.
            #expect(paths.count == count)
            #expect(Set(paths.values).count == count)

            // The object the query returns for an index later is found again, under the same path.
            var foundAgain = 0
            for index in 0..<count {
                let item = try result(at: index)
                if paths[item] == (MDItemCopyAttribute(item, kMDItemPath) as? String) { foundAgain += 1 }
            }
            #expect(foundAgain == count)

            // So is an object made separately for the same file: it is equal, hashes alike, and is a key
            // that is already there.
            var equalWhenMadeApart = 0
            for (item, path) in paths {
                let made = try #require(MDItemCreate(kCFAllocatorDefault, path as CFString))
                if made == item, made.hashValue == item.hashValue, paths[made] == path { equalWhenMadeApart += 1 }
            }
            #expect(equalWhenMadeApart == count)

            // Removing by key works: what the runner does for a result that stops matching.
            let first = try result(at: 0)
            let removed = paths.removeValue(forKey: first)
            #expect(removed != nil)
            #expect(paths.count == count - 1)
            #expect(paths[first] == nil)
        }

        // MARK: Where events arrive

        @Test func eventsArriveInOrderOnTheRunnersOwnQueue() async throws {
            // The query is executed on the runner's queue, a dispatch queue whose threads run no run loop.
            let log = try await gather(rawRequest(applications, in: SystemFolders.applications))
            let entries = log.all
            #expect(entries.count >= 2)
            #expect(entries.allSatisfy { $0.queueLabel == SpotlightQueryRunner.queueLabel })
            #expect(entries.allSatisfy { !$0.onMainThread })
            // Batches of first results, then the finished event, and with nothing changing nothing after it.
            #expect(entries.last?.event == .finishedGathering)
            let batches = entries.dropLast().map { entry -> Bool in
                if case .added(let results) = entry.event { return !results.isEmpty }
                return false
            }
            #expect(batches.allSatisfy { $0 })
            #expect(zip(entries, entries.dropFirst()).allSatisfy { $0.time <= $1.time })
            #expect(log.added.count == (try await Mdfind.count(literal: applications, in: SystemFolders.applications)))
            #expect(log.added.allSatisfy { $0.path.hasPrefix(SystemFolders.applications + "/") })
        }

        @Test func gatheringDoesNotNeedTheMainThread() async throws {
            // MDQuery.h says a query gathers "only while the current thread's run loop is running". With a
            // dispatch queue set that does not hold: here the main thread, the only one in this process with
            // a run loop, stands still until the gathering is over.
            //
            // The main thread is held only for the length of one small query, one second at the very most
            // (should UI tests ever share this process, that does not hurt them). When Spotlight is busy
            // with other work the small query can take longer than that, which would say nothing about the
            // main thread: so each go first waits for a moment in which the same query answers quickly,
            // and there are up to three goes.
            let request = rawRequest(applications, in: SystemFolders.applications)
            let expected = try await Mdfind.count(literal: applications, in: SystemFolders.applications)
            for attempt in 1...3 {
                for _ in 0..<40 {
                    let mark = ContinuousClock.now
                    _ = try await gather(request)
                    if ContinuousClock.now - mark < .milliseconds(300) { break }
                    try await Task.sleep(for: .milliseconds(500))
                }
                let runner = try SpotlightQueryRunner(request)
                let log = EventLog()
                let outcome = await onAThreadOfItsOwn {
                    withTheMainThreadHeld(atMost: 2) { () -> (finished: Bool, seconds: Double) in
                        let finished = DispatchSemaphore(value: 0)
                        let started = ContinuousClock.now
                        runner.start { event in
                            log.record(event)
                            if event == .finishedGathering { finished.signal() }
                        }
                        let inTime = finished.wait(timeout: .now() + 1) == .success
                        return (inTime, seconds(ContinuousClock.now - started))
                    }
                }
                runner.stop()
                let held = try #require(outcome, "the main thread could not be held")
                if !held.value.finished, attempt < 3 { continue }
                // Gathering finished, and the main thread was let go only afterwards.
                #expect(held.value.finished)
                #expect(held.heldThroughout)
                #expect(log.added.count == expected)
                #expect(log.all.allSatisfy { !$0.onMainThread })
                print("ExplorerSearch: with the main thread held, a query of \(expected) results was gathered in \(held.value.seconds) s (go \(attempt))")
                return
            }
        }

        // Here, among the tests that run one at a time, and not with the other live tests: it holds the
        // main thread, and so must not overlap with the test above.
        @Test(.enabled(if: theSearchTestsHaveThisProcessToThemselves,
                       "holds the main thread for seconds: not in a process that also runs UI tests"))
        func liveUpdatesArriveWhileTheMainThreadStandsStill() async throws {
            let scratch = try await ScratchFolder.forALiveTest()
            defer { scratch.remove() }
            let request = try #require(SpotlightRequest(typedText: scratch.word, scopes: [scratch.path]))
            let runner = try SpotlightQueryRunner(request)
            defer { runner.stop() }
            let log = EventLog()
            let arrived = DispatchSemaphore(value: 0)
            runner.start { event in
                log.record(event)
                arrived.signal()
            }
            try await waitFor("the empty folder to be gathered", in: log, scratch) { $0.hasFinished }

            // With the main thread, and so the only run loop in the process, standing still: a new file is
            // reported, its rename is reported, its removal is reported. The whole of it runs on a thread
            // of its own, waiting on the handler's signals; each step is given a minute, which covers the
            // half minute Spotlight sometimes takes over a new file.
            let first = scratch.file("\(scratch.word) first.txt"), second = scratch.file("\(scratch.word) second.txt")
            let outcome = await onAThreadOfItsOwn {
                withTheMainThreadHeld(atMost: 200) { () -> (added: Bool, changed: Bool, removed: Bool, seconds: Double) in
                    func wait(_ condition: (EventLog) -> Bool) -> Bool {
                        let deadline = DispatchTime.now() + 60
                        while !condition(log) {
                            if arrived.wait(timeout: deadline) == .timedOut { return condition(log) }
                        }
                        return true
                    }
                    let started = ContinuousClock.now
                    guard FileManager.default.createFile(atPath: first, contents: Data("explorer test file".utf8)) else {
                        return (false, false, false, 0)
                    }
                    let added = wait { $0.currentPaths == [first] }
                    let moved = added && (try? FileManager.default.moveItem(atPath: first, toPath: second)) != nil
                    let changed = moved && wait { $0.currentPaths == [second] }
                    let deleted = changed && (try? FileManager.default.removeItem(atPath: second)) != nil
                    let removed = deleted && wait { $0.removed == [second] }
                    return (added, changed, removed, seconds(ContinuousClock.now - started))
                }
            }
            runner.stop()
            let held = try #require(outcome, "the main thread could not be held")
            #expect(held.value.added)
            #expect(held.value.changed)
            #expect(held.value.removed)
            #expect(held.heldThroughout)
            #expect(log.all.allSatisfy { $0.queueLabel == SpotlightQueryRunner.queueLabel && !$0.onMainThread })
            print("ExplorerSearch live: with the main thread held, create, rename and removal were all reported within \(held.value.seconds) s")
        }

        // MARK: Results

        @Test func theMaximumCountLimitsTheResults() async throws {
            var request = rawRequest(applications, in: SystemFolders.applications)
            request.maxCount = 5
            let log = try await gather(request)
            #expect(log.added.count == 5)
            #expect(Set(log.added.map(\.path)).count == 5)
            // Zero and negative limits mean no limit, like nil.
            request.maxCount = 0
            #expect(try await gather(request).added.count == (try await Mdfind.count(literal: applications, in: SystemFolders.applications)))
        }

        @Test func requestedAttributesComeWithEveryResult() async throws {
            let name = kMDItemDisplayName as String, tree = kMDItemContentTypeTree as String
            let created = kMDItemContentCreationDate as String, size = kMDItemFSSize as String
            let lastUsed = kMDItemLastUsedDate as String, none = "kMDItemNoSuchAttributeAnywhere"
            let names = [name, tree, created, size, lastUsed, none]
            let results = try await gather(rawRequest(applications, in: SystemFolders.applications, attributes: names)).added
            #expect(results.count == (try await Mdfind.count(literal: applications, in: SystemFolders.applications)))

            // Each kind of value arrives as its own kind: text, a list of text, a date, a number.
            let withoutName = results.filter { ($0.attributes[name]?.stringValue ?? "").isEmpty }.count
            let notApplications = results.filter { !($0.attributes[tree]?.flattenedStrings.contains("com.apple.application") ?? false) }.count
            let withoutDate = results.filter { $0.attributes[created]?.dateValue == nil }.count
            let withoutSize = results.filter { ($0.attributes[size]?.intValue ?? 0) <= 0 }.count
            #expect(withoutName == 0)
            #expect(notApplications == 0)
            #expect(withoutDate == 0)
            #expect(withoutSize == 0)
            // An attribute only some files have is a date where present and absent elsewhere; one no file
            // has is absent everywhere. Nothing that was not asked for comes along.
            let wronglyTyped = results.filter { $0.attributes[lastUsed] != nil && $0.attributes[lastUsed]?.dateValue == nil }.count
            let withTheUnknown = results.filter { $0.attributes[none] != nil }.count
            let withExtras = results.filter { !Set($0.attributes.keys).isSubset(of: Set(names)) }.count
            #expect(wronglyTyped == 0)
            #expect(withTheUnknown == 0)
            #expect(withExtras == 0)

            // What came with the batch is what each file answers when asked on its own. (The last-used date
            // is left out: it changes whenever one of these applications is opened.)
            var disagreeing = 0
            for result in results {
                let item = try #require(MDItemCreate(kCFAllocatorDefault, result.path as CFString))
                for attribute in [name, tree, created, size, none] {
                    let alone = MDItemCopyAttribute(item, attribute as CFString).flatMap { PropertyListValue($0) }
                    if alone != result.attributes[attribute] { disagreeing += 1 }
                }
            }
            #expect(disagreeing == 0)
        }

        @Test func aRequestWithoutAttributesDeliversPathsAlone() async throws {
            let results = try await gather(rawRequest(applications, in: SystemFolders.applications)).added
            #expect(results.contains(SpotlightResult(path: calculator)))
            #expect(results.allSatisfy { $0.attributes.isEmpty })
        }

        // MARK: Errors

        @Test func aMalformedQueryIsATypedError() {
            // The string is refused when the runner is created; nothing is started and nothing crashes.
            for raw in ["(((", "", "   ", "kMDItemFSName ==", "LIKE", #"(** = "a"b*"cdw)"#, "kMDItemFSName == \"x\" &&"] {
                #expect(throws: SpotlightQueryError.malformedQuery(raw), "\(raw.debugDescription)") {
                    _ = try SpotlightQueryRunner(SpotlightRequest(rawQuery: raw, scopes: [SystemFolders.applications], appliesFinderFilter: false))
                }
            }
        }

        @Test func aMalformedQueryInsideTheFilterIsRefusedToo() {
            let request = SpotlightRequest(rawQuery: "(((", scopes: [SystemFolders.applications], appliesFinderFilter: true)
            #expect(throws: SpotlightQueryError.malformedQuery(request.queryString)) {
                _ = try SpotlightQueryRunner(request)
            }
        }

        @Test func aQueryTheEngineWillNotStartReportsAFailure() async throws {
            let runner = try SpotlightQueryRunner(rawRequest(applications, in: SystemFolders.applications))
            // A query runs once. This one is run behind the runner's back, so the runner's own start is refused.
            #expect(runner.withQuery { MDQueryExecute($0, CFOptionFlags(kMDQuerySynchronous.rawValue)) })
            let log = EventLog()
            runner.start(log.handler)
            #expect(await log.wait(.seconds(10)) { $0.count >= 1 })
            try await Task.sleep(for: .milliseconds(200))
            #expect(log.events == [.failed(.notStarted)])
            let after = runner.snapshot()
            #expect(!after.isRunning && after.observers == 0 && !after.hasHandler)
        }

        // MARK: Ending

        @Test func stoppingInsideTheHandlerEndsDelivery() async throws {
            let runner = try SpotlightQueryRunner(rawRequest("* = *", in: SystemFolders.frameworks))
            let log = EventLog()
            runner.start { [runner] event in
                log.record(event)
                runner.stop()
            }
            #expect(await log.wait(.seconds(30)) { $0.count >= 1 })
            try await Task.sleep(for: .milliseconds(400))
            // Tens of thousands of results were still to come; none was delivered.
            #expect(log.count == 1)
            #expect(log.added.count < (try await Mdfind.count(literal: "* = *", in: SystemFolders.frameworks)))
            let after = runner.snapshot()
            #expect(!after.isRunning && after.observers == 0 && !after.hasHandler && after.remembered == 0)
        }

        @Test func stopWaitsForTheDeliveryInProgress() async throws {
            let runner = try SpotlightQueryRunner(rawRequest("* = *", in: SystemFolders.frameworks))
            let log = EventLog()
            let release = DispatchSemaphore(value: 0)
            let handlerReturned = Flag(), stopCalled = Flag(), stopReturned = Flag(), stopReturnedAfterTheHandler = Flag()
            runner.start { event in
                log.record(event)
                guard log.count == 1 else { return }
                _ = release.wait(timeout: .now() + 30)
                handlerReturned.set()
            }
            #expect(await log.wait(.seconds(30)) { $0.count >= 1 })
            // The handler is now held inside its first call. stop() is called from a thread of its own.
            Thread.detachNewThread {
                stopCalled.set()
                runner.stop()
                if handlerReturned.isSet { stopReturnedAfterTheHandler.set() }
                stopReturned.set()
            }
            var deadline = ContinuousClock.now + .seconds(10)
            while !stopCalled.isSet, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            try #require(stopCalled.isSet)
            try await Task.sleep(for: .milliseconds(300))
            // stop() has not come back: it is waiting for the delivery in progress.
            #expect(!stopReturned.isSet)
            release.signal()
            deadline = ContinuousClock.now + .seconds(10)
            while !stopReturned.isSet, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            #expect(stopReturned.isSet)
            #expect(stopReturnedAfterTheHandler.isSet)
            try await Task.sleep(for: .milliseconds(300))
            // And although tens of thousands of results were still to come, that delivery was the last.
            #expect(log.count == 1)
        }

        @Test func cancelDoesNotWaitAndEndsDelivery() async throws {
            let runner = try SpotlightQueryRunner(rawRequest("* = *", in: SystemFolders.frameworks))
            let log = EventLog()
            let release = DispatchSemaphore(value: 0)
            let handlerReturned = Flag()
            runner.start { event in
                log.record(event)
                guard log.count == 1 else { return }
                _ = release.wait(timeout: .now() + 30)
                handlerReturned.set()
            }
            #expect(await log.wait(.seconds(30)) { $0.count >= 1 })
            runner.cancel()
            // Back already, though the handler is still held inside its first call.
            #expect(!handlerReturned.isSet)
            try await Task.sleep(for: .milliseconds(200))
            #expect(log.count == 1)
            release.signal()
            // Reading the state waits for the queue, and so for the take-down that cancel() left there.
            let after = runner.snapshot()
            #expect(handlerReturned.isSet)
            #expect(!after.isRunning && after.observers == 0 && !after.hasHandler && after.remembered == 0)
            try await Task.sleep(for: .milliseconds(300))
            #expect(log.count == 1)
        }

        @Test func startingTwiceRunsTheQueryOnce() async throws {
            let runner = try SpotlightQueryRunner(rawRequest(applications, in: SystemFolders.applications))
            let first = EventLog(), second = EventLog()
            runner.start(first.handler)
            runner.start(second.handler)
            #expect(await first.wait(.seconds(30)) { $0.hasFinished })
            try await Task.sleep(for: .milliseconds(200))
            runner.stop()
            #expect(second.count == 0)
            #expect(first.added.count == (try await Mdfind.count(literal: applications, in: SystemFolders.applications)))
            #expect(first.events.filter { $0 == .finishedGathering }.count == 1)
        }

        @Test func aRunnerEndedBeforeItStartsDeliversNothing() async throws {
            for waiting in [true, false] {
                let runner = try SpotlightQueryRunner(rawRequest(applications, in: SystemFolders.applications))
                let log = EventLog()
                if waiting { runner.stop() } else { runner.cancel() }
                runner.start(log.handler)
                try await Task.sleep(for: .milliseconds(400))
                #expect(log.count == 0)
                let after = runner.snapshot()
                #expect(!after.isRunning && after.observers == 0 && !after.hasHandler)
                // Ending again, either way, is harmless.
                runner.stop()
                runner.cancel()
                runner.stop()
            }
        }

        // MARK: Nothing left behind

        @Test func stoppingReleasesTheQueryAndItsObservers() async throws {
            let query = WeakReference<MDQuery>()
            do {
                let runner = try SpotlightQueryRunner(rawRequest(applications, in: SystemFolders.applications))
                let log = EventLog()
                runner.start(log.handler)
                #expect(await log.wait(.seconds(30)) { $0.hasFinished })
                runner.withQuery { query.object = $0 }
                #expect(query.object != nil)
                let running = runner.snapshot()
                #expect(running.isRunning && running.hasHandler)
                #expect(running.observers == 3)
                #expect(running.remembered == log.added.count)
                #expect(running.unresolved == 0)

                runner.stop()
                let stopped = runner.snapshot()
                #expect(!stopped.isRunning && !stopped.hasHandler)
                #expect(stopped.observers == 0)
                #expect(stopped.remembered == 0 && stopped.unresolved == 0)
            }
            // With the runner gone, the engine's query object is gone too.
            #expect(await isReleased(query))
        }

        @Test func aRunnerThatIsLetGoEndsItself() async throws {
            let query = WeakReference<MDQuery>()
            let log = EventLog()
            do {
                let runner = try SpotlightQueryRunner(rawRequest("* = *", in: SystemFolders.frameworks))
                runner.withQuery { query.object = $0 }
                runner.start(log.handler)
                #expect(await log.wait(.seconds(30)) { $0.count >= 1 })
            }
            #expect(await isReleased(query))
            let delivered = log.count
            try await Task.sleep(for: .milliseconds(400))
            #expect(log.count == delivered)
        }

        @Test func aRunnerNeverStartedLeavesNothingEither() async throws {
            let query = WeakReference<MDQuery>()
            do {
                let runner = try SpotlightQueryRunner(rawRequest(applications, in: SystemFolders.applications))
                runner.withQuery { query.object = $0 }
                #expect(query.object != nil)
                #expect(runner.snapshot().observers == 0)
            }
            #expect(await isReleased(query))
        }

        // MARK: Changes after gathering

        @Test func removalsAndChangesAreReportedByTheRememberedPath() async throws {
            let runner = try SpotlightQueryRunner(rawRequest(applications, in: SystemFolders.applications))
            let query = Unchecked<MDQuery?>(nil)
            runner.withQuery { query.value = $0 }
            let log = EventLog()
            runner.start(log.handler)
            #expect(await log.wait(.seconds(30)) { $0.hasFinished })
            let total = log.added.count
            #expect(log.added.contains(SpotlightResult(path: calculator)))
            let update = kMDQueryDidUpdateNotification

            // The engine's own notifications, posted from this thread instead of the runner's queue.
            // A result that stops matching: reported by the path it was delivered under, and forgotten.
            try postEngineNotification(update, for: query, removed: [calculator])
            #expect(await log.wait(.seconds(10)) { $0.removed == [calculator] })
            #expect(runner.snapshot().remembered == total - 1)
            // Removed again: there is nothing to report.
            try postEngineNotification(update, for: query, removed: [calculator])
            // Changed while it is not a remembered result: to the handler it is a new one.
            try postEngineNotification(update, for: query, changed: [calculator])
            // Changed while remembered: a change, and with the same path not a move.
            try postEngineNotification(update, for: query, changed: [calculator])
            // Added: one that is already a result (nothing to report) and one that is new.
            try postEngineNotification(update, for: query, added: [calculator, finder])
            // All three lists at once: what went is reported before what came.
            try postEngineNotification(update, for: query, added: [calculator], changed: [finder], removed: [calculator, finder])

            let expected: [SpotlightEvent] = [
                .removed([calculator]),
                .added([SpotlightResult(path: calculator)]),
                .changed([SpotlightChange(previousPath: calculator, result: SpotlightResult(path: calculator))]),
                .added([SpotlightResult(path: finder)]),
                .removed([calculator, finder]),
                .added([SpotlightResult(path: finder)]),
                .added([SpotlightResult(path: calculator)]),
            ]
            #expect(await log.wait(.seconds(10)) { log in
                let events = log.events
                guard let finished = events.firstIndex(of: .finishedGathering) else { return false }
                return events.count - finished - 1 >= expected.count
            })
            let state = runner.snapshot()
            runner.stop()
            let afterFinish = Array(log.events.drop { $0 != .finishedGathering }.dropFirst())
            #expect(afterFinish == expected)
            #expect(log.changed.first?.isMove == false)
            #expect(state.remembered == total + 1)
            #expect(log.currentPaths.count == total + 1)
            // Handed over from a foreign thread, every one of them was still delivered on the runner's queue.
            #expect(log.all.allSatisfy { $0.queueLabel == SpotlightQueryRunner.queueLabel && !$0.onMainThread })
        }

        @Test func liveUpdatesCarryTheAttributesTheQueryHoldsOrElseTheFilesOwn() async throws {
            // With attributes asked for, a result named by a live update is looked up in the query's list
            // and comes with the values held there. One the list does not hold (here: Finder, which is
            // not in /System/Applications) is asked for its attributes itself. Either way the values are
            // the ones the file has.
            let name = kMDItemDisplayName as String, size = kMDItemFSSize as String
            let runner = try SpotlightQueryRunner(rawRequest(applications, in: SystemFolders.applications, attributes: [name, size]))
            let query = Unchecked<MDQuery?>(nil)
            runner.withQuery { query.value = $0 }
            let log = EventLog()
            runner.start(log.handler)
            #expect(await log.wait(.seconds(30)) { $0.hasFinished })
            func own(_ path: String) throws -> [String: PropertyListValue] {
                MetadataAttributes.valuesAlone(of: try #require(MDItemCreate(kCFAllocatorDefault, path as CFString)), attributes: [name, size])
            }
            let calculatorsOwn = try own(calculator), findersOwn = try own(finder)
            #expect(calculatorsOwn.count == 2 && findersOwn.count == 2)
            #expect(log.added.first { $0.path == calculator }?.attributes == calculatorsOwn)

            try postEngineNotification(kMDQueryDidUpdateNotification, for: query, added: [finder], changed: [calculator])
            let expected: [SpotlightEvent] = [
                .changed([SpotlightChange(previousPath: calculator, result: SpotlightResult(path: calculator, attributes: calculatorsOwn))]),
                .added([SpotlightResult(path: finder, attributes: findersOwn)]),
            ]
            #expect(await log.wait(.seconds(10)) { log in
                guard let finished = log.events.firstIndex(of: .finishedGathering) else { return false }
                return log.events.count - finished - 1 >= expected.count
            })
            runner.stop()
            #expect(Array(log.events.drop { $0 != .finishedGathering }.dropFirst()) == expected)
        }

        @Test func whatGoesWrongWhileGatheringIsMadeGoodAtTheEnd() async throws {
            // Two things the engine may do while results are still coming in are played to the runner from
            // inside its first delivery, on its own queue: a result is reported removed (which moves the
            // unread index) although the query still holds it, and a file the query does not hold is
            // reported changed. The pass over every index when gathering ends has to deliver the first
            // again and report the second gone, so that what was delivered is exactly what the query holds.
            let runner = try SpotlightQueryRunner(rawRequest("* = *", in: SystemFolders.frameworks))
            let query = Unchecked<MDQuery?>(nil)
            runner.withQuery { query.value = $0 }
            let log = EventLog()
            let played = Flag()
            runner.start { event in
                log.record(event)
                guard !played.isSet, case .added(let results) = event, let first = results.first else { return }
                played.set()
                try? postEngineNotification(kMDQueryProgressNotification, for: query, changed: [finder], removed: [first.path])
            }
            #expect(await log.wait(.seconds(60)) { $0.hasFinished })
            let state = runner.snapshot()
            runner.stop()

            let events = log.events
            try #require(events.count >= 5)
            guard case .added(let firstBatch) = events[0], let victim = firstBatch.first?.path else {
                Issue.record("the first event was not a batch of results")
                return
            }
            // While gathering: the removal is passed on by path, the foreign file as a new result.
            #expect(events[1] == .removed([victim]))
            #expect(events[2] == .added([SpotlightResult(path: finder)]))
            // At the end: the foreign file is reported gone, the removed result is delivered again.
            #expect(log.removed == [victim, finder])
            #expect(log.added.filter { $0.path == victim }.count == 2)
            #expect(state.foundAtFinish >= 1)
            #expect(events.last == .finishedGathering)
            let expected = try await Mdfind.count(literal: "* = *", in: SystemFolders.frameworks)
            #expect(log.currentPaths.count == expected)
            #expect(log.currentPaths.contains(victim))
            #expect(!log.currentPaths.contains(finder))
            #expect(state.remembered == expected)
            #expect(state.unresolved == 0)
        }
    }
}
