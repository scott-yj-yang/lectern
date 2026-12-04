// swift-tools-version: 6.2
// Academic TTS menu bar app + Audiobook Studio window (spec §13).
//   swift build --package-path apps/AcademicTTS
//   swift test  --package-path apps/AcademicTTS
import PackageDescription

let package = Package(
    name: "AcademicTTS",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "AcademicTTS", targets: ["AcademicTTS"]),
        .library(name: "AcademicTTSKit", targets: ["AcademicTTSKit"]),
    ],
    targets: [
        // Models, API client, live events, app state and every view (so previews and tests can use them).
        .target(name: "AcademicTTSKit"),
        // The app entry point: MenuBarExtra panel + the "Audiobook Studio" window.
        .executableTarget(name: "AcademicTTS", dependencies: ["AcademicTTSKit"]),
        .testTarget(
            name: "AcademicTTSKitTests",
            dependencies: ["AcademicTTSKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
