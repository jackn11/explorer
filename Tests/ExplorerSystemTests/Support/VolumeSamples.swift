import Foundation
@testable import ExplorerSystem

/// Made-up values for the tests. None of these paths is ever touched.
enum Sample {
    static let startupDisk = Volume(url: URL(fileURLWithPath: "/", isDirectory: true), name: "Startup", isInternal: true,
                                    isRootFileSystem: true, totalCapacity: 1_000, availableCapacity: 400)
    static let secondDisk = Volume(url: URL(fileURLWithPath: "/Volumes/Second", isDirectory: true), name: "Second", isInternal: true)
    static let stick = Volume(url: URL(fileURLWithPath: "/Volumes/Stick", isDirectory: true), name: "Stick", isEjectable: true,
                              isRemovable: true, isInternal: false)
    static let server = Volume(url: URL(fileURLWithPath: "/Volumes/Share", isDirectory: true), name: "Share", isLocal: false)
}
