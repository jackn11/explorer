import AppKit

/// Where a window lives during tests so that it can never be seen.
public enum HiddenPlacement: String, Sendable {
    /// Far outside every display. Behaves like a normal window and pop-ups follow it there, but it has no
    /// pixels to capture. For behaviour tests.
    case offDisplay
    /// On the main display, behind the wallpaper. Fully composited, so it can be captured. For picture checks.
    case belowDesktop
}

/// A window that tests may put in a hidden place. Only the test support code sets `hiddenPlacement`, and
/// only before the window is first ordered in; in the running app it is always nil.
public protocol HiddenPlaceable: NSWindow {
    var hiddenPlacement: HiddenPlacement? { get set }
}

/// One of the app's own windows or panels, which can be passed over when the keyboard goes to the next
/// window (`FocusAfterClose`).
public protocol PassableForKeyboard: NSWindow {
    var passedOverForKeyboard: Bool { get set }
}

/// Base class of the app's windows.
open class ExplorerWindow: NSWindow, HiddenPlaceable, PassableForKeyboard {
    public var hiddenPlacement: HiddenPlacement?

    /// While true the window cannot take the keyboard, so the system does not pick it (and bring it forward)
    /// when another of the app's windows closes.
    public var passedOverForKeyboard = false
    open override var canBecomeKey: Bool { !passedOverForKeyboard && super.canBecomeKey }
    open override var canBecomeMain: Bool { !passedOverForKeyboard && super.canBecomeMain }

    /// For pictures of the window (the README's): it is drawn as the window being worked in, in the app in
    /// front, with the title bar's buttons in colour and selections in the accent colour. A test process is
    /// never the active app (it must not take the keyboard), so AppKit would otherwise draw its windows as
    /// windows in the background. AppKit draws from whether the window is key and main, so from now on it
    /// says it is both and is told that it became both; nothing changes for the system or the keyboard.
    /// Only a window placed for a test (`hiddenPlacement`) can be drawn this way.
    public func drawAsFocusedWindow() {
        guard hiddenPlacement != nil else { return }
        drawnAsFocused = true
        becomeMain()
        becomeKey()
    }

    private var drawnAsFocused = false
    open override var isKeyWindow: Bool { drawnAsFocused || isTakingFirstClick || super.isKeyWindow }

    /// True while the click that brought this window forward is handed to a file table
    /// (`FileTables.handOver`). A table ignores a plain click in a window that is not the key window, and at
    /// that moment this window is only about to be it: for the length of that click it says that it is.
    var isTakingFirstClick = false
    open override var isMainWindow: Bool { drawnAsFocused || super.isMainWindow }

    /// AppKit pulls a titled window back onto a screen; a window parked off every display must stay there.
    open override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        hiddenPlacement == .offDisplay ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    /// While hidden for a test the window is not a standard window to assistive clients, so window
    /// switchers and tilers leave it alone.
    open override func accessibilitySubrole() -> NSAccessibility.Subrole? {
        hiddenPlacement == nil ? super.accessibilitySubrole() : .unknown
    }

    /// Looks at every key press that reaches the window before whatever has the keyboard in it does, and
    /// says whether it took it. For the few keys that are a command of the window wherever the keyboard is
    /// in it, and that a view would otherwise take for something else (Option with a letter is a character
    /// to a file view, which selects by typed name).
    public var keyCommand: ((NSEvent) -> Bool)?

    /// Told when the modifier keys change while the window has the keyboard.
    public var modifiersChanged: ((NSEvent.ModifierFlags) -> Void)?

    /// Looks at every event of the window before its views do, and says whether it took it: for what a
    /// button of the mouse does wherever the pointer is in the window (the wheel's button scrolls,
    /// `WheelButtonScroller`).
    public var pointerCommand: ((NSEvent) -> Bool)?

    open override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let keyCommand, keyCommand(event) { return }
        if event.type == .flagsChanged { modifiersChanged?(event.modifierFlags) }
        if let pointerCommand, pointerCommand(event) { return }
        super.sendEvent(event)
    }
}

/// Base class of the app's panels (same test seam as `ExplorerWindow`).
open class ExplorerPanel: NSPanel, HiddenPlaceable, PassableForKeyboard {
    public var hiddenPlacement: HiddenPlacement?

    public var passedOverForKeyboard = false
    open override var canBecomeKey: Bool { !passedOverForKeyboard && super.canBecomeKey }
    open override var canBecomeMain: Bool { !passedOverForKeyboard && super.canBecomeMain }

    open override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        hiddenPlacement == .offDisplay ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    open override func accessibilitySubrole() -> NSAccessibility.Subrole? {
        hiddenPlacement == nil ? super.accessibilitySubrole() : .unknown
    }
}
