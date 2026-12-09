// swift-tools-version: 6.2
// Lectern menu bar app + Audiobook Studio window (spec §13).
//   swift build --package-path apps/Lectern
//   swift test  --package-path apps/Lectern
import PackageDescription

let package = Package(
    name: "Lectern",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Lectern", targets: ["Lectern"]),
        .library(name: "LecternKit", targets: ["LecternKit"]),
    ],
    targets: [
        // Models, API client, live events, app state and every view (so previews and tests can use them).
        .target(name: "LecternKit"),
        // The app entry point: MenuBarExtra panel + the "Audiobook Studio" window.
        .executableTarget(name: "Lectern", dependencies: ["LecternKit"]),
        .testTarget(
            name: "LecternKitTests",
            dependencies: ["LecternKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
