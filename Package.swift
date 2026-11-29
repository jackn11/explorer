// swift-tools-version: 6.4
import PackageDescription

// Explorer: a native Finder-style file manager with a typeable address bar.
// One dependency: Sparkle, which installs updates (in ExplorerApp, used only by Services/Updates.swift).
// Build the app with scripts/build-app.sh; see docs/ARCHITECTURE.md.
//
// Layers (each may use only the ones above it):
//   ExplorerCore     model, paths, folder listing and watching, sorting, file operations. No UI.
//   ExplorerSystem   what is read from or handed to macOS and Finder: Finder's settings and sidebar lists,
//                    volumes. The deprecated LSSharedFileList calls live behind the C target CSharedFileList.
//   ExplorerSearch   the Spotlight engine (MDQuery) and Finder's query strings.
//   ExplorerApp      the AppKit UI, as a library so tests drive it in-process. Main-actor by default.
//   Explorer         the executable: only an entry point.
// Every system API that calls back on a thread of its own (FSEvents, MDQuery, thumbnails, copyfile, NetFS,
// unmount) is wrapped below ExplorerApp and offered to it as async functions, streams or main-actor
// callbacks; ExplorerApp passes no closures to such APIs (a main-actor closure called from another thread
// is a run-time trap in Swift 6).
let package = Package(
    name: "Explorer",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        .target(name: "ExplorerCore"),
        .target(name: "CSharedFileList"),
        .target(name: "ExplorerSystem", dependencies: ["ExplorerCore", "CSharedFileList"]),
        .target(name: "ExplorerSearch", dependencies: ["ExplorerCore"]),
        .target(
            name: "ExplorerApp",
            dependencies: ["ExplorerCore", "ExplorerSystem", "ExplorerSearch", .product(name: "Sparkle", package: "Sparkle")],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .executableTarget(name: "Explorer", dependencies: ["ExplorerApp"]),
        .testTarget(name: "ExplorerCoreTests", dependencies: ["ExplorerCore"]),
        .testTarget(name: "ExplorerSystemTests", dependencies: ["ExplorerSystem", "ExplorerCore"]),
        .testTarget(name: "ExplorerSearchTests", dependencies: ["ExplorerSearch", "ExplorerCore"]),
        .testTarget(
            name: "ExplorerAppTests",
            dependencies: ["ExplorerApp", "ExplorerCore", "ExplorerSystem", "ExplorerSearch"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ]
)
