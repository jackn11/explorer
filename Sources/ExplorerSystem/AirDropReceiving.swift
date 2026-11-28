import ExplorerCore
import Foundation

/// Who may discover this Mac with AirDrop: Finder's three choices (its `AirDropDiscoverableModePopoverView`).
public enum AirDropReceiving: String, CaseIterable, Sendable {
    case noOne = "No One"
    case contactsOnly = "Contacts Only"
    case everyone = "Everyone"
}

/// Changes who may discover this Mac with AirDrop.
///
/// Finder changes it with a permission only Apple's own apps are given. Any app may instead run a shortcut,
/// and macOS's Shortcuts has a "Set AirDrop Receiving" action: Explorer keeps one shortcut of its own,
/// "Explorer AirDrop Receiving", which it asks the user to add once (Shortcuts' own "Add Shortcut" window),
/// and runs with the `shortcuts` command. No app can read the setting, so Explorer shows the choice made
/// last in Explorer.
public protocol AirDropReceivingSetting: Sendable {
    /// Whether the shortcut is in the user's Shortcuts.
    func isInstalled() async -> Bool
    /// Puts the shortcut in front of the user to be added (Shortcuts' "Add Shortcut" window). False when it
    /// could not be made.
    func install() async -> Bool
    /// Sets who may discover this Mac. False when the shortcut is missing or failed.
    func set(_ mode: AirDropReceiving) async -> Bool
}

public struct ShortcutAirDropReceiving: AirDropReceivingSetting {
    /// The shortcut's name in Shortcuts (the file's name when it is added).
    public static let shortcutName = "Explorer AirDrop Receiving"
    static let tool = URL(fileURLWithPath: "/usr/bin/shortcuts")

    public init() {}

    public func isInstalled() async -> Bool {
        await Task.detached {
            let (status, output) = Self.run(["list"])
            return status == 0 && output.split(separator: "\n").contains { $0 == Self.shortcutName }
        }.value
    }

    public func install() async -> Bool {
        await Task.detached { () -> Bool in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("explorer-shortcut-\(UUID().uuidString)", isDirectory: true)
            let unsigned = folder.appendingPathComponent("unsigned.shortcut")
            let signed = folder.appendingPathComponent(Self.shortcutName + ".shortcut")
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Self.workflow().write(to: unsigned)
            } catch {
                return false
            }
            // A shortcut must be signed to be added.
            guard Self.sign(unsigned, to: signed) else { return false }
            // Opening the file brings up Shortcuts' "Add Shortcut" window. Shortcuts is started first and
            // given a moment: a file handed to it while it is still starting can be lost (it left an empty
            // "New Shortcut" and no window to add this one).
            guard Self.open(["-g", "-a", "Shortcuts"]) else { return false }
            try? await Task.sleep(for: .seconds(2))
            return Self.open([signed.path])
        }.value
    }

    public func set(_ mode: AirDropReceiving) async -> Bool {
        await Task.detached {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("explorer-shortcut-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                return false
            }
            // The spellings in turn, until the action takes one.
            for value in AirDropShortcut.values(for: mode) {
                let input = folder.appendingPathComponent("state.txt")
                guard (try? Data(value.utf8).write(to: input)) != nil else { return false }
                let (status, output) = Self.run(["run", Self.shortcutName, "--input-path", input.path])
                if status == 0 {
                    Log.app.info("airdrop: set to \(mode.rawValue, privacy: .public) as \(value, privacy: .public)")
                    return true
                }
                Log.app.error("airdrop: \(value, privacy: .public) refused: \(output.prefix(200), privacy: .public)")
            }
            return false
        }.value
    }

    /// The shortcut, as a Shortcuts file before signing: the text it is given decides, with "Set AirDrop
    /// Receiving" set to No One, Everyone or (anything else) Contacts Only.
    static func workflow() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: AirDropShortcut.workflow, format: .binary, options: 0)
    }

    /// Signs the shortcut: with the user's own account first (enough on the user's own Mac), else as
    /// Shortcuts signs a shortcut for anyone.
    static func sign(_ unsigned: URL, to signed: URL) -> Bool {
        for mode in ["people-who-know-me", "anyone"] {
            try? FileManager.default.removeItem(at: signed)
            if run(["sign", "--mode", mode, "--input", unsigned.path, "--output", signed.path]).status == 0,
               FileManager.default.fileExists(atPath: signed.path) {
                return true
            }
        }
        return false
    }

    /// Runs `/usr/bin/open` with these arguments; true when it succeeded.
    static func open(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = arguments
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return false
        }
        return process.terminationStatus == 0
    }

    /// Runs the `shortcuts` command; its status and what it printed.
    static func run(_ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return (-1, "")
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// Explorer's shortcut, as a Shortcuts file before signing. Two actions: "Get Text from Input" (the text
/// Explorer gives it), then "Set AirDrop Receiving" with that text as its state. The action's identifier
/// and parameter are macOS's own (`is.workflow.actions.setairdropreceiving`, `WFAirDropState`, read from the
/// system's Shortcuts code on macOS 27.0, 2026-11-26).
///
/// The state comes from Explorer rather than being written into the shortcut, so that the spelling the
/// action wants ("Off" or "No One" for No One) is Explorer's to try and correct, without the user having to
/// add the shortcut again.
enum AirDropShortcut {
    static let actionIdentifier = "is.workflow.actions.setairdropreceiving"
    static let parameter = "WFAirDropState"
    static let textUUID = "6C3A21E4-8F0B-4D3E-9B1C-7E5F2A9D4C10"

    static var workflow: [String: Any] {
        let input: [String: Any] = [
            "Value": ["Type": "ExtensionInput"],
            "WFSerializationType": "WFTextTokenAttachment",
        ]
        let text: [String: Any] = [
            "Value": ["OutputName": "Text", "OutputUUID": textUUID, "Type": "ActionOutput"],
            "WFSerializationType": "WFTextTokenAttachment",
        ]
        return [
            "WFWorkflowClientVersion": "2700.0.1",
            "WFWorkflowMinimumClientVersion": 900,
            "WFWorkflowMinimumClientVersionString": "900",
            "WFWorkflowHasShortcutInputVariables": true,
            "WFWorkflowHasOutputFallback": false,
            "WFWorkflowIcon": ["WFWorkflowIconStartColor": 463140863, "WFWorkflowIconGlyphNumber": 59511],
            "WFWorkflowImportQuestions": [Any](),
            "WFWorkflowInputContentItemClasses": ["WFStringContentItem", "WFGenericFileContentItem"],
            "WFWorkflowOutputContentItemClasses": [Any](),
            "WFWorkflowTypes": [Any](),
            "WFQuickActionSurfaces": [Any](),
            "WFWorkflowActions": [
                [
                    "WFWorkflowActionIdentifier": "is.workflow.actions.detect.text",
                    "WFWorkflowActionParameters": ["UUID": textUUID, "WFInput": input],
                ],
                [
                    "WFWorkflowActionIdentifier": actionIdentifier,
                    "WFWorkflowActionParameters": [parameter: text],
                ],
            ],
        ]
    }

    /// The spellings to try for each choice, the likeliest first: the system's code lists "Off", "Contacts
    /// Only" and "Everyone" for this action, and Finder and Shortcuts' descriptions also say "No One" and
    /// "Everyone for 10 Minutes". Tried with the shortcut added: "Off" and "Contacts Only" are taken, a word
    /// that is no state is refused ("Unable to set the selected AirDrop receiving setting."); "Everyone" was
    /// not tried.
    static func values(for mode: AirDropReceiving) -> [String] {
        switch mode {
        case .noOne: return ["Off", "No One", "Receiving Off"]
        case .contactsOnly: return ["Contacts Only"]
        case .everyone: return ["Everyone", "Everyone for 10 Minutes"]
        }
    }
}
