// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "TellyDesk",
    platforms: [.macOS(.v14)],
    targets: [
        // Protocol, crypto, discovery and Keychain. No UI, no third-party code.
        // Always optimised: pairing does 3072-bit arithmetic, which takes seconds in an unoptimised build.
        .target(name: "CompanionCore", swiftSettings: [.unsafeFlags(["-O"])]),
        // The app itself.
        .executableTarget(name: "TellyDesk", dependencies: ["CompanionCore"]),
        // A pretend Apple TV used by the tests, and by the `fake-apple-tv` developer tool. Never bundled in the app.
        .target(name: "FakeAppleTVKit", dependencies: ["CompanionCore"]),
        .executableTarget(name: "fake-apple-tv", dependencies: ["FakeAppleTVKit"]),
        .testTarget(name: "CompanionCoreTests", dependencies: ["CompanionCore", "FakeAppleTVKit"]),
        .testTarget(name: "TellyDeskTests", dependencies: ["TellyDesk", "CompanionCore", "FakeAppleTVKit"]),
    ],
    swiftLanguageModes: [.v5]
)
