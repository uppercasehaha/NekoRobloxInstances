// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "neko-roblox-instances",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "neko-roblox-instances", targets: ["NekoRobloxInstancesCLI"]),
        .executable(name: "neko-roblox-instances-app", targets: ["NekoRobloxInstancesApp"]),
        .executable(name: "neko-roblox-instances-selftest", targets: ["NekoRobloxInstancesSelfTest"]),
        .library(name: "NekoRobloxInstancesCore", targets: ["NekoRobloxInstancesCore"])
    ],
    targets: [
        .target(
            name: "NekoRobloxInstancesCore",
            path: "Sources/NekoRobloxInstancesCore"
        ),
        .executableTarget(
            name: "NekoRobloxInstancesCLI",
            dependencies: ["NekoRobloxInstancesCore"],
            path: "Sources/NekoRobloxInstancesCLI"
        ),
        .executableTarget(
            name: "NekoRobloxInstancesApp",
            dependencies: ["NekoRobloxInstancesCore"],
            path: "Sources/NekoRobloxInstancesApp"
        ),
        .executableTarget(
            name: "NekoRobloxInstancesSelfTest",
            dependencies: ["NekoRobloxInstancesCore"],
            path: "Tests/NekoRobloxInstancesSelfTest"
        )
    ]
)
