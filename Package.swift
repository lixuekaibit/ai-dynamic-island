// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AIDynamicIsland",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "AIDynamicIsland", targets: ["AIDynamicIslandApp"]),
        .executable(name: "aidi-hook-bridge", targets: ["HookBridgeCLI"]),
        .library(name: "IslandCore", targets: ["IslandCore"]),
        .library(name: "IslandIPC", targets: ["IslandIPC"]),
        .library(name: "IslandDetection", targets: ["IslandDetection"]),
        .library(name: "IslandUI", targets: ["IslandUI"])
    ],
    targets: [
        .target(
            name: "IslandCore",
            path: "Sources/IslandCore"
        ),
        .target(
            name: "IslandIPC",
            dependencies: ["IslandCore"],
            path: "Sources/IslandIPC"
        ),
        .target(
            name: "IslandDetection",
            dependencies: ["IslandCore"],
            path: "Sources/IslandDetection"
        ),
        .target(
            name: "IslandUI",
            dependencies: ["IslandCore", "IslandIPC", "IslandDetection"],
            path: "Sources/IslandUI"
        ),
        .executableTarget(
            name: "AIDynamicIslandApp",
            dependencies: ["IslandCore", "IslandIPC", "IslandDetection", "IslandUI"],
            path: "Sources/AIDynamicIslandApp"
        ),
        .executableTarget(
            name: "HookBridgeCLI",
            dependencies: ["IslandCore", "IslandIPC"],
            path: "Sources/HookBridgeCLI"
        ),
        .testTarget(
            name: "IslandCoreTests",
            dependencies: ["IslandCore"],
            path: "Tests/IslandCoreTests"
        ),
        .testTarget(
            name: "IslandIPCTests",
            dependencies: ["IslandCore", "IslandIPC"],
            path: "Tests/IslandIPCTests"
        ),
        .testTarget(
            name: "IslandDetectionTests",
            dependencies: ["IslandCore", "IslandDetection"],
            path: "Tests/IslandDetectionTests"
        )
    ]
)
