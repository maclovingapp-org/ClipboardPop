// swift-tools-version: 6.2
// ClipboardPopCore: the UI-independent heart of ClipboardPop — snapshot model, capture policy,
// processing, encrypted SQLite persistence and search. Everything here is unit tested.
import PackageDescription

let package = Package(
    name: "ClipboardPopCore",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "ClipboardPopCore", targets: ["ClipboardPopCore"])
    ],
    targets: [
        .target(
            name: "ClipboardPopCore",
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "ClipboardPopCoreTests",
            dependencies: ["ClipboardPopCore"],
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),
    ]
)
