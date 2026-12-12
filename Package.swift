// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BatteryMonitor",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "BatteryCore", targets: ["BatteryCore"]),
        .executable(name: "BatteryMonitor", targets: ["BatteryMonitor"])
    ],
    targets: [
        .target(
            name: "BatteryCore",
            path: "Sources/BatteryCore",
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        ),
        .executableTarget(
            name: "BatteryMonitor",
            dependencies: ["BatteryCore"],
            path: "Sources/BatteryMonitor"
        ),
        .testTarget(
            name: "BatteryCoreTests",
            dependencies: ["BatteryCore"],
            path: "Tests/BatteryCoreTests"
        )
    ]
)
