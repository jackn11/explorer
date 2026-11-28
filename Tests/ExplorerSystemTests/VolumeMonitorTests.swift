import AppKit
import Foundation
import Testing
@testable import ExplorerSystem

/// What a made-up system holds: the volumes the monitor's list function returns, and what unmounting does.
private final class FakeDisks: @unchecked Sendable {
    // `@unchecked Sendable`: every property is read and written under `lock`.
    private let lock = NSLock()
    private var mounted: [Volume]
    private var listings = 0
    private var requests: [(url: URL, options: FileManager.UnmountOptions)] = []
    private var failure: (any Error)?

    init(_ volumes: [Volume]) {
        mounted = volumes
    }

    func set(_ volumes: [Volume]) { lock.withLock { mounted = volumes } }
    func failUnmounts(with error: (any Error)?) { lock.withLock { failure = error } }
    var listingCount: Int { lock.withLock { listings } }
    var unmountRequests: [(url: URL, options: FileManager.UnmountOptions)] { lock.withLock { requests } }

    func list() -> [Volume] {
        lock.withLock {
            listings += 1
            return mounted
        }
    }

    /// Stands in for `FileManager.unmountVolume`: answers on another thread, as the real one does.
    func unmount(_ url: URL, _ options: FileManager.UnmountOptions, _ completion: @escaping @Sendable ((any Error)?) -> Void) {
        let error: (any Error)? = lock.withLock {
            requests.append((url, options))
            if failure == nil {
                mounted.removeAll { $0.url == Volume.normalized(url) }
            }
            return failure
        }
        DispatchQueue.global().async {
            completion(error)
        }
    }
}

/// The monitor's own behaviour, on a made-up system and a private notification centre: no real volume is
/// listed or unmounted here.
@MainActor
@Suite struct VolumeMonitorTests {
    private struct Setup {
        let disks: FakeDisks
        let center: NotificationCenter
        let monitor: VolumeMonitor
        let reported: Collected<[Volume]>
    }

    private func makeMonitor(_ volumes: [Volume] = [Sample.startupDisk]) -> Setup {
        let disks = FakeDisks(volumes)
        let center = NotificationCenter()
        let monitor = VolumeMonitor(notifications: center, list: { disks.list() },
                                    unmounter: { url, options, completion in disks.unmount(url, options, completion) })
        let reported = Collected<[Volume]>()
        monitor.addChangeHandler { reported.add($0) }
        return Setup(disks: disks, center: center, monitor: monitor, reported: reported)
    }

    @Test func startListsTheVolumesAndTellsItsHandlers() async {
        let setup = makeMonitor([Sample.startupDisk, Sample.stick])
        #expect(setup.monitor.volumes.isEmpty)
        #expect(!setup.monitor.hasLoaded)
        setup.monitor.start()
        #expect(await waitUntil { setup.reported.count == 1 })
        #expect(setup.monitor.hasLoaded)
        #expect(setup.monitor.volumes == [Sample.startupDisk, Sample.stick])
        #expect(setup.reported.last == [Sample.startupDisk, Sample.stick])
        setup.monitor.stop()
    }

    @Test func anEmptyFirstListIsStillReported() async {
        let setup = makeMonitor([])
        setup.monitor.start()
        #expect(await waitUntil { setup.reported.count == 1 })
        #expect(setup.reported.last == [])
        #expect(setup.monitor.hasLoaded)
        setup.monitor.stop()
    }

    @Test func mountUnmountAndRenameNotificationsEachLeadToANewList() async {
        let setup = makeMonitor()
        setup.monitor.start()
        #expect(await waitUntil { setup.reported.count == 1 })

        setup.disks.set([Sample.startupDisk, Sample.stick])
        setup.center.post(name: NSWorkspace.didMountNotification, object: nil)
        #expect(await waitUntil { setup.reported.count == 2 })
        #expect(setup.monitor.volumes == [Sample.startupDisk, Sample.stick])

        var renamed = Sample.stick
        renamed.name = "Renamed"
        setup.disks.set([Sample.startupDisk, renamed])
        setup.center.post(name: NSWorkspace.didRenameVolumeNotification, object: nil)
        #expect(await waitUntil { setup.reported.count == 3 })
        #expect(setup.monitor.volumes.map(\.name) == ["Startup", "Renamed"])

        setup.disks.set([Sample.startupDisk])
        setup.center.post(name: NSWorkspace.didUnmountNotification, object: nil)
        #expect(await waitUntil { setup.reported.count == 4 })
        #expect(setup.monitor.volumes == [Sample.startupDisk])
        setup.monitor.stop()
    }

    @Test func aListThatDidNotChangeIsNotReported() async {
        let setup = makeMonitor()
        setup.monitor.start()
        #expect(await waitUntil { setup.reported.count == 1 })
        let listings = setup.disks.listingCount
        // As when a volume that is not shown (a hidden disk image, say) is mounted.
        setup.center.post(name: NSWorkspace.didMountNotification, object: nil)
        #expect(await waitUntil { setup.disks.listingCount > listings })
        await settle()
        #expect(setup.reported.count == 1)
        setup.monitor.stop()
    }

    @Test func otherNotificationsAreIgnored() async {
        let setup = makeMonitor()
        setup.monitor.start()
        #expect(await waitUntil { setup.reported.count == 1 })
        let listings = setup.disks.listingCount
        setup.center.post(name: NSWorkspace.willUnmountNotification, object: nil)
        setup.center.post(name: NSWorkspace.didWakeNotification, object: nil)
        await settle()
        #expect(setup.disks.listingCount == listings)
        setup.monitor.stop()
    }

    @Test func stopEndsUpdatesAndRefreshStillWorks() async {
        let setup = makeMonitor()
        setup.monitor.start()
        #expect(await waitUntil { setup.reported.count == 1 })
        setup.monitor.stop()
        let listings = setup.disks.listingCount
        setup.disks.set([Sample.startupDisk, Sample.stick])
        setup.center.post(name: NSWorkspace.didMountNotification, object: nil)
        await settle()
        #expect(setup.disks.listingCount == listings)
        #expect(setup.reported.count == 1)

        let listed = await setup.monitor.refresh()
        #expect(listed == [Sample.startupDisk, Sample.stick])
        #expect(setup.reported.count == 2)
    }

    @Test func stopRightAfterStartReportsNothing() async {
        let setup = makeMonitor()
        setup.monitor.start()
        setup.monitor.stop()
        await settle()
        #expect(setup.reported.count == 0)
        #expect(setup.monitor.volumes.isEmpty)
    }

    @Test func stopDropsAListingThatWasWaitingBehindAnother() async {
        let disks = FakeDisks([Sample.startupDisk])
        let gate = Gate()
        gate.close()
        let center = NotificationCenter()
        let monitor = VolumeMonitor(notifications: center, list: { gate.pass(); return disks.list() },
                                    unmounter: { url, options, completion in disks.unmount(url, options, completion) })
        let reported = Collected<[Volume]>()
        monitor.addChangeHandler { reported.add($0) }
        monitor.start()
        // The first listing is under way (held at the gate), and a mount is announced meanwhile.
        #expect(await waitUntil { gate.waiting == 1 })
        center.post(name: NSWorkspace.didMountNotification, object: nil)
        await settle()
        monitor.stop()
        gate.open()
        await settle()
        // The listing under way finished and was thrown away; the one waiting behind it never ran.
        #expect(reported.count == 0)
        #expect(disks.listingCount == 1)
    }

    @Test func aRemovedHandlerIsNotCalled() async {
        let setup = makeMonitor()
        let second = Collected<[Volume]>()
        let token = setup.monitor.addChangeHandler { second.add($0) }
        await setup.monitor.refresh()
        #expect(setup.reported.count == 1)
        #expect(second.count == 1)
        setup.monitor.removeChangeHandler(token)
        setup.disks.set([])
        await setup.monitor.refresh()
        #expect(setup.reported.count == 2)
        #expect(second.count == 1)
    }

    @Test func aMonitorThatIsLetGoStopsListening() async {
        let disks = FakeDisks([Sample.startupDisk])
        let center = NotificationCenter()
        do {
            let monitor = VolumeMonitor(notifications: center, list: { disks.list() })
            monitor.start()
            await monitor.refresh()
        }
        let listings = disks.listingCount
        center.post(name: NSWorkspace.didMountNotification, object: nil)
        await settle()
        #expect(disks.listingCount == listings)
    }

    // MARK: Eject

    @Test func ejectHandsTheOptionsToTheSystemUnchanged() async throws {
        let setup = makeMonitor([Sample.startupDisk, Sample.stick])
        await setup.monitor.refresh()
        try await setup.monitor.eject(Sample.stick, options: [.allPartitionsAndEjectDisk, .withoutUI])
        try await setup.monitor.eject(Sample.stick, options: [.withoutUI])
        try await setup.monitor.eject(Sample.stick, options: [])
        let requests = setup.disks.unmountRequests
        let expected: [FileManager.UnmountOptions] = [[.allPartitionsAndEjectDisk, .withoutUI], [.withoutUI], []]
        #expect(requests.map { $0.url.path } == ["/Volumes/Stick", "/Volumes/Stick", "/Volumes/Stick"])
        #expect(requests.map { $0.options } == expected)
        // The list is read again after an eject even when no notification arrives.
        #expect(await waitUntil { setup.monitor.volumes == [Sample.startupDisk] })
    }

    @Test func aFailedEjectNamesTheProcessUsingTheDisk() async {
        let setup = makeMonitor([Sample.startupDisk, Sample.stick])
        let ownID = ProcessInfo.processInfo.processIdentifier
        setup.disks.failUnmounts(with: NSError(domain: NSCocoaErrorDomain, code: CocoaError.Code.fileManagerUnmountBusy.rawValue, userInfo: [
            NSFileManagerUnmountDissentingProcessIdentifierErrorKey: NSNumber(value: ownID),
            NSLocalizedDescriptionKey: "The volume is busy.",
        ]))
        do {
            try await setup.monitor.eject(Sample.stick, options: [.withoutUI])
            Issue.record("the eject did not fail")
        } catch {
            #expect(error.isBusy)
            #expect(error.volumeURL == Sample.stick.url)
            #expect(error.volumeName == "Stick")
            #expect(error.dissentingProcessID == ownID)
            #expect(error.dissentingProcessName == VolumeMonitor.nameOfProcess(ownID))
            #expect(error.dissentingProcessName?.isEmpty == false)
            #expect(error.domain == NSCocoaErrorDomain)
            #expect(error.code == 769)
            #expect(error.systemDescription == "The volume is busy.")
        }
    }

    @Test func aFailedEjectWithoutACulpritSaysSo() async {
        let setup = makeMonitor([Sample.stick])
        setup.disks.failUnmounts(with: NSError(domain: NSPOSIXErrorDomain, code: 5))
        do {
            try await setup.monitor.eject(Sample.stick, options: [.withoutUI])
            Issue.record("the eject did not fail")
        } catch {
            #expect(!error.isBusy)
            #expect(error.dissentingProcessID == nil)
            #expect(error.dissentingProcessName == nil)
            #expect(error.domain == NSPOSIXErrorDomain)
            #expect(error.code == 5)
        }
    }

    @Test func processNames() {
        let own = ProcessInfo.processInfo.processIdentifier
        let name = VolumeMonitor.nameOfProcess(own)
        // The test runner is not an app: its plain process name is what there is to show.
        #expect(name == ProcessInfo.processInfo.processName || name == NSRunningApplication.current.localizedName)
        // No process has this identifier.
        #expect(VolumeMonitor.nameOfProcess(Int32.max - 7) == nil)
    }

    // MARK: The real list

    /// The real volumes: shapes only, nothing printed.
    @Test func theRealListHoldsTheStartupDiskAndOnlyWhatFinderShows() async {
        let listed = await offMain { Volume.mounted() }
        #expect(listed.filter(\.isRootFileSystem).count == 1)
        #expect(listed.allSatisfy { $0.isBrowsable })
        #expect(listed.first { $0.isRootFileSystem }?.url.path == "/")
        #expect(listed.first { $0.isRootFileSystem }?.canBeEjected == false)
        #expect(listed.allSatisfy { !$0.name.isEmpty })
        #expect(Set(listed.map(\.url)).count == listed.count)
        let everything = await offMain { Volume.mounted(includingHidden: true) }
        #expect(everything.count >= listed.count)
        #expect(listed.allSatisfy { volume in everything.contains { $0.url == volume.url } })

        // The monitor lists the same volumes (free space may have moved between the two readings).
        let monitor = VolumeMonitor()
        #expect(await monitor.refresh().map(\.url) == listed.map(\.url))
        #expect(monitor.hasLoaded)
    }

    @Test func onlyAMountPointIsAVolume() async {
        let root = await offMain { Volume(mountedAt: URL(fileURLWithPath: "/", isDirectory: true)) }
        #expect(root?.isRootFileSystem == true)
        #expect(root?.url.path == "/")
        // A folder on a volume is not that volume.
        let folder = await offMain { Volume(mountedAt: URL(fileURLWithPath: "/usr/bin", isDirectory: true)) }
        #expect(folder == nil)
        let missing = await offMain { Volume(mountedAt: URL(fileURLWithPath: "/no/such/place-\(UUID().uuidString)", isDirectory: true)) }
        #expect(missing == nil)
    }
}
