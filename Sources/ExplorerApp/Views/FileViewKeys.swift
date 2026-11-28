import AppKit

/// What the keys a file view handles itself ask it to do. Each file view (a column pane, the list, the
/// icons) implements this once and hands every key press to a `FileViewKeyHandler` first.
public protocol FileViewKeyResponder: AnyObject {
    /// "/" or "~" was typed: a path is to be started in the address bar with that character.
    func beginPathEntry(with text: String)
    /// Space was pressed while no name was being typed.
    func toggleQuickLook()
    /// Tab (forward) or Shift-Tab: select the next or previous item by name.
    func selectAdjacentByName(forward: Bool)
    /// Command-Down or Command-O: open what is selected. `modifiers` are the other modifier keys held
    /// (the shortcut's own Command is left out).
    func openSelection(modifiers: NSEvent.ModifierFlags)
    /// F2, or Return and Enter while they rename: rename the selected item in place.
    func beginRename()
}

/// Looks at a key press before AppKit does and takes the ones that mean something special in a file view.
/// The one place where those keys are decided, shared by every file view.
///
/// - "/" and "~" start a path in the address bar.
/// - Space opens or closes Quick Look, unless a name is being typed (then it is part of the name).
/// - Tab and Shift-Tab select the next and previous item by name.
/// - F2 renames the selected item in place, as in Windows. Return and Enter open the selection, as in
///   Windows, unless Explorer's Settings say that they rename it, as in Finder (`BrowserSettings.returnOpens`).
/// - Command-Down and Command-O open the selection (they normally arrive as menu commands; they come here
///   when a key press is handed to the view directly, as Quick Look does while its panel is open).
/// - Everything else goes on to AppKit: arrows, and the letters that select by name.
///
/// When a name is "being typed": AppKit keeps what was typed for a while and then forgets it. On macOS 27.0
/// with a key repeat delay of 0.5 s it still had it after 1.2 s and had dropped it after 1.5 s. A Space
/// that reaches AppKit after that is not taken as part of a name; AppKit passes it up the responder chain,
/// where the window answers with the alert sound. So Space counts as typing here only within a shorter
/// time of the last typed character: one second, or twice the key repeat delay when that is shorter.
public final class FileViewKeyHandler {
    /// What a key press means in a file view.
    public nonisolated enum Action: Equatable, Sendable {
        case beginPathEntry(String)
        case toggleQuickLook
        case selectNextByName
        case selectPreviousByName
        /// Open the selection; the modifiers are the keys held besides the shortcut's Command.
        case open(NSEvent.ModifierFlags)
        /// F2, or Return and Enter while they rename: rename the selected item.
        case rename
        /// The Delete key (forward delete, fn-Delete on a Mac keyboard): the selection goes to the Trash, as
        /// with Command-Delete. Not in Finder; as in Windows.
        case moveToTrash
        /// A character that selects by name: it goes to AppKit, and typing counts as in progress.
        case typing
        /// Not ours: it goes to AppKit.
        case passOn
    }

    public weak var responder: (any FileViewKeyResponder)?
    /// The view whose keys these are: commands that belong to the window (Move to Trash) are sent up the
    /// responder chain from it.
    public weak var view: NSResponder?
    /// Whether Return and Enter open the selection (asked at each key press: the setting can change).
    public var returnOpens: () -> Bool = { true }
    /// When the last character that selects by name was typed, by the event's own clock.
    private var lastTypedAt: TimeInterval?

    public init() {}

    /// How long after a typed character Space still belongs to the name being typed.
    public static var typingInterval: TimeInterval {
        min(1.0, 2 * NSEvent.keyRepeatDelay)
    }

    /// True when a character was typed so recently that the next one continues the same name.
    public func isTyping(at time: TimeInterval) -> Bool {
        guard let lastTypedAt else { return false }
        let elapsed = time - lastTypedAt
        return elapsed >= 0 && elapsed < Self.typingInterval
    }

    /// Looks at one key press. Returns true when it was taken; false means it is AppKit's.
    public func handle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        switch Self.action(for: event, isTyping: isTyping(at: event.timestamp), returnOpens: returnOpens()) {
        case .beginPathEntry(let text):
            lastTypedAt = nil
            responder?.beginPathEntry(with: text)
        case .toggleQuickLook:
            responder?.toggleQuickLook()
        case .selectNextByName:
            lastTypedAt = nil
            responder?.selectAdjacentByName(forward: true)
        case .selectPreviousByName:
            lastTypedAt = nil
            responder?.selectAdjacentByName(forward: false)
        case .open(let modifiers):
            responder?.openSelection(modifiers: modifiers)
        case .rename:
            lastTypedAt = nil
            responder?.beginRename()
        case .moveToTrash:
            lastTypedAt = nil
            // The window's own command: it decides whether anything goes.
            return view?.tryToPerform(#selector(BrowserWindowController.moveToTrashWithDeleteKey(_:)), with: nil) ?? false
        case .typing:
            lastTypedAt = event.timestamp
            return false
        case .passOn:
            return false
        }
        return true
    }

    /// What a key press means, given whether a name is being typed. No state: the same event always
    /// gives the same answer.
    public static func action(for event: NSEvent, isTyping: Bool, returnOpens: Bool = true) -> Action {
        let held = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let characters = event.characters ?? ""
        let plain = event.charactersIgnoringModifiers ?? ""

        if held.contains(.command) {
            let isDownArrow = event.keyCode == 125 || plain.unicodeScalars.first?.value == UInt32(NSDownArrowFunctionKey)
            if isDownArrow || plain.lowercased() == "o" {
                return .open(held.subtracting(.command))
            }
            return .passOn
        }
        // Control and Option turn a key into something else (a shortcut, another character).
        guard held.isDisjoint(with: [.control, .option]) else {
            // Option types characters of its own, and those select by name like any other.
            if !held.contains(.control), isText(characters) { return .typing }
            return .passOn
        }
        if characters == "/" || characters == "~" { return .beginPathEntry(characters) }
        if characters == " " { return isTyping ? .typing : .toggleQuickLook }
        if event.keyCode == 48 || characters == "\t" || characters == "\u{19}" {
            return held.contains(.shift) ? .selectPreviousByName : .selectNextByName
        }
        if event.keyCode == 36 || event.keyCode == 76 || characters == "\r" || characters == "\u{3}" {
            return returnOpens ? .open([]) : .rename
        }
        // F2, alone or with Shift: rename, as in Windows (Finder does nothing with it).
        if event.keyCode == 120 || plain.unicodeScalars.first?.value == UInt32(NSF2FunctionKey) { return .rename }
        // Forward delete, alone (with Shift it is left alone: on Windows that deletes for good).
        if !held.contains(.shift), event.keyCode == 117 || characters.unicodeScalars.first?.value == UInt32(NSDeleteFunctionKey) {
            return .moveToTrash
        }
        return isText(characters) ? .typing : .passOn
    }

    /// True for a key press a file view does something with: one of the keys decided here, a character
    /// that selects by name, or a key that moves through the rows. A view that is handed a key press from
    /// outside (`BrowserContentView.handleKey`) leaves every other key alone: given to AppKit, it would
    /// travel up the responder chain and end as the window's alert sound.
    public static func isViewKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        if action(for: event, isTyping: false) != .passOn { return true }
        guard event.modifierFlags.isDisjoint(with: [.command, .control]) else { return false }
        // Arrows, Page Up and Page Down, Home and End.
        return [123, 124, 125, 126, 116, 121, 115, 119].contains(event.keyCode)
    }

    /// True for characters that select by name: anything printable. Arrows and function keys arrive as
    /// characters from a private range, Escape and Delete as control characters.
    private static func isText(_ characters: String) -> Bool {
        guard let first = characters.unicodeScalars.first else { return false }
        if first.value < 0x20 || first.value == 0x7F { return false }
        if (0xF700...0xF8FF).contains(first.value) { return false }
        return true
    }
}
