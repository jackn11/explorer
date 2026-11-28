import AppKit
import Sparkle

/// Looking for a newer Explorer and installing it.
public protocol AppUpdating: AnyObject {
    /// Whether Explorer looks for a newer version by itself, about once a day.
    var checksAutomatically: Bool { get set }
    /// Whether a check can start now (not while one is running).
    var canCheck: Bool { get }
    /// Explorer > Check for Updates…: looks now and says what it found.
    func checkNow()
}

/// Sparkle (sparkle-project.org), the updater most Mac apps from outside the App Store use, and the one
/// library in Explorer not from Apple. It reads the list of releases that `SUFeedURL` in Info.plist names
/// (the appcast published with each release), checks what it downloads against `SUPublicEDKey`, replaces
/// the app and opens it again. `SUEnableAutomaticChecks` in Info.plist makes it look once a day without
/// first asking whether it may; Explorer's Settings switch that off.
public final class SparkleUpdates: AppUpdating {
    private let controller: SPUStandardUpdaterController

    /// Nil for a copy of Explorer that names no list of releases (one built for a single Mac), or that is not
    /// an app bundle (the tests): there is nothing to look for.
    public init?(bundle: Bundle = .main) {
        guard bundle.bundleURL.pathExtension == "app",
              let feed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String, !feed.isEmpty else { return nil }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    public var checksAutomatically: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    public var canCheck: Bool { controller.updater.canCheckForUpdates }

    public func checkNow() { controller.checkForUpdates(nil) }
}
