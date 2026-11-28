import AppKit
import ExplorerCore
import ExplorerSystem

/// What Eject needs from the volume monitor: the mounted volumes Finder shows, and the unmount itself.
/// `VolumeMonitor` is the real one; tests record what would have been ejected.
public protocol VolumeEjecting: AnyObject {
    /// The volumes Finder would show, as last listed.
    var volumes: [Volume] { get }
    /// Asks macOS to unmount the volume with exactly these options.
    func eject(_ volume: Volume, options: FileManager.UnmountOptions) async throws(EjectFailure)
}

extension VolumeMonitor: VolumeEjecting {}

/// Ejects a volume the way Finder does (the sidebar's eject button; File > Eject uses the same object).
///
/// - A volume alone on its disk: the disk is ejected with it.
/// - A disk with several mounted volumes: Finder's question, "Eject" for this volume only or "Eject All".
///   Holding Option means all and Control means this one, without the question.
/// - The unmount is asked for without the "no UI" option, so macOS shows its own dialog when the disk is
///   in use, with its Force Eject button. If an error still comes back and it is not the user cancelling,
///   one message says why, naming the app that is using the disk when macOS names one.
public final class VolumeEjector {
    private let volumes: any VolumeEjecting
    private let disks: any DiskGroupProviding
    private let services: AppServices

    /// - Parameters:
    ///   - volumes: the mounted volumes and the unmount (the app's `VolumeMonitor`).
    ///   - disks: which volumes share a physical disk (`DiskGrouping()` in the app).
    ///   - services: the app's gateway; questions and messages go through `services.windows`.
    public init(volumes: any VolumeEjecting, disks: any DiskGroupProviding, services: AppServices) {
        self.volumes = volumes
        self.disks = disks
        self.services = services
    }

    /// The two things Eject can mean on a disk with several volumes.
    enum Choice: Equatable {
        /// Unmount this volume and leave the others.
        case thisVolume
        /// Unmount every volume of the disk and eject the disk.
        case all
    }

    /// Ejects the volume mounted at `url`. `name` is what the sidebar calls it, for the dialogs when the
    /// monitor no longer lists the volume. `modifiers` are the keys held when Eject was chosen. Questions
    /// and messages appear as sheets on `window` when there is one.
    public func eject(volumeAt url: URL, named name: String, modifiers: NSEvent.ModifierFlags, in window: NSWindow?) async {
        let listed = volumes.volumes
        let path = url.standardizedFileURL.path
        let volume = listed.first { $0.url.path == path } ?? Volume(url: url, name: name)
        // The startup disk has no eject button; should a command still ask, there is nothing to do.
        guard volume.canBeEjected else { return }
        let sharing = await disks.volumesSharingDisk(with: volume.url, among: listed.map(\.url))
        let sharingPaths = Set(sharing.map { $0.standardizedFileURL.path })
        let onDisk = listed.filter { sharingPaths.contains($0.url.path) }

        let choice: Choice
        if let decided = Self.choice(for: volume, onDisk: onDisk, modifiers: modifiers) {
            choice = decided
        } else {
            let count = Self.others(on: onDisk, than: volume).count + 1
            switch await services.windows.ask(Self.question(volumeName: volume.name, count: count), in: window) {
            case .alertFirstButtonReturn: choice = .all
            case .alertThirdButtonReturn: choice = .thisVolume
            default: return
            }
        }
        let steps = Self.steps(for: choice, volume: volume, onDisk: onDisk)
        for target in steps.volumes {
            do {
                try await volumes.eject(target, options: steps.options)
            } catch {
                await report(error, in: window)
                return
            }
        }
    }

    /// The other volumes on the disk that could be ejected.
    private static func others(on disk: [Volume], than volume: Volume) -> [Volume] {
        disk.filter { $0.url != volume.url && $0.canBeEjected }
    }

    /// Finder's rule for which of the two is meant, from the volumes that share the disk (the volume
    /// itself among them) and the modifier keys. Nil means: ask.
    static func choice(for volume: Volume, onDisk: [Volume], modifiers: NSEvent.ModifierFlags) -> Choice? {
        if others(on: onDisk, than: volume).isEmpty { return .all }
        if modifiers.contains(.option) { return .all }
        if modifiers.contains(.control) { return .thisVolume }
        return nil
    }

    /// What is unmounted, and with which options, for a choice.
    static func steps(for choice: Choice, volume: Volume, onDisk: [Volume]) -> (volumes: [Volume], options: FileManager.UnmountOptions) {
        switch choice {
        case .thisVolume:
            return ([volume], [])
        case .all:
            // The startup disk itself can never be ejected. A volume that shares it is unmounted by
            // itself, and "all" there means each of the others in turn.
            if onDisk.contains(where: \.isRootFileSystem) {
                return ([volume] + others(on: onDisk, than: volume), [])
            }
            return ([volume], .allPartitionsAndEjectDisk)
        }
    }

    /// Finder's question for a disk with several volumes, in Finder's words (its strings N202, N203, N199
    /// and N199.1, read from Finder 27.0). Buttons, in the order added: "Eject All" (the default),
    /// "Cancel", "Eject".
    static func question(volumeName: String, count: Int) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        let all = count == 2 ? "both volumes" : "all the volumes"
        alert.messageText = "“\(volumeName)” is a volume on a disk that has \(count) volumes. Do you want to eject “\(volumeName)” only, or \(all)?"
        let which = count == 2 ? "both" : "all \(count)"
        alert.informativeText = "To eject \(which), click Eject All, or hold down the Option key while ejecting.\n\n"
            + "To eject only “\(volumeName)”, click Eject, or hold down the Control key while ejecting."
        alert.addButton(withTitle: "Eject All")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Eject")
        return alert
    }

    /// Whether the failure is the user backing out of the system's own dialog, which needs no message.
    static func isCancellation(_ failure: EjectFailure) -> Bool {
        (failure.domain == NSCocoaErrorDomain && failure.code == NSUserCancelledError)
            || (failure.domain == NSPOSIXErrorDomain && failure.code == Int(ECANCELED))
    }

    /// The message for an eject that failed, in the words of macOS's own eject dialog (the strings of
    /// `UnmountAssistantAgent` on macOS 27.0).
    static func failureMessage(_ failure: EjectFailure) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if let app = failure.dissentingProcessName, !app.isEmpty {
            alert.messageText = "The disk “\(failure.volumeName)” couldn’t be ejected because “\(app)” is using it."
            alert.informativeText = "Quit that application and try to eject the disk again."
        } else if failure.isBusy {
            alert.messageText = "The disk “\(failure.volumeName)” wasn’t ejected because one or more programs may be using it."
        } else {
            alert.messageText = "The disk “\(failure.volumeName)” couldn’t be ejected."
            alert.informativeText = failure.systemDescription
        }
        alert.addButton(withTitle: "OK")
        return alert
    }

    private func report(_ failure: EjectFailure, in window: NSWindow?) async {
        guard !Self.isCancellation(failure) else { return }
        Log.system.error("eject failed: \(failure.domain, privacy: .public) \(failure.code, privacy: .public), busy \(failure.isBusy, privacy: .public)")
        _ = await services.windows.ask(Self.failureMessage(failure), in: window)
    }
}
