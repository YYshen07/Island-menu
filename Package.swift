// swift-tools-version: 6.0
import PackageDescription

// The linker would otherwise stamp the deployment target as the SDK version, and the system picks
// its compatibility behaviours from that stamp. Keep the one 1.0.0 shipped with.
let sdkStamp = ["-Xlinker", "-platform_version", "-Xlinker", "macos", "-Xlinker", "26.0", "-Xlinker", "27.0"]

let package = Package(
    name: "IslandMenu",
    platforms: [.macOS("26.0")],
    targets: [
        .testTarget(name: "IslandMenuTests", dependencies: ["IslandMenu"]),
        .target(
            name: "IslandShared",
            path: "Sources/IslandShared",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "IslandMenu",
            dependencies: ["IslandShared"],
            path: "Sources/IslandMenu",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.unsafeFlags(sdkStamp)]
        ),
        .executableTarget(
            name: "IslandMenuHelper",
            dependencies: ["IslandShared"],
            path: "Sources/IslandMenuHelper",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.unsafeFlags(sdkStamp)]
        ),
    ]
)
