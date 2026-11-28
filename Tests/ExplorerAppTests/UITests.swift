import Testing

/// Parent of every test that puts up a window.
///
/// `.serialized` covers the suites nested in it, so only one such test runs at a time. `UITestScope` ends
/// each one with the checks that nothing was seen and nothing is left up.
///
/// How these tests wait: they are `async` and wait with `await` (`HiddenWindows.settle`, `waitUntil`), never
/// by spinning the run loop. Work that comes back to the main thread from elsewhere (a lookup finishing, a
/// `Task { @MainActor in … }`) is queued on the main dispatch queue, and a run loop spun from inside a test
/// does not serve that queue, so a spinning wait would never see it arrive.
@Suite(.serialized, UITestScope()) struct UITests {}
