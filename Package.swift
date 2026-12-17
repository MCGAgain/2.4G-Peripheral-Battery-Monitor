// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BatteryMonitor",
    platforms: [
        .macOS("27.3")
    ],
    products: [
        .library(name: "BatteryCore", targets: ["BatteryCore"]),
        .library(name: "BatteryUI", targets: ["BatteryUI"]),
        .executable(name: "BatteryMonitor", targets: ["BatteryMonitor"])
    ],
    targets: [
        .target(
            name: "BatteryCore",
            path: "Sources/BatteryCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics")
            ]
        ),
        .target(
            name: "BatteryUI",
            dependencies: ["BatteryCore"],
            path: "Sources/BatteryUI",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("QuartzCore")
            ]
        ),
        .executableTarget(
            name: "BatteryMonitor",
            dependencies: ["BatteryCore", "BatteryUI"],
            path: "Sources/BatteryMonitor",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications")
            ]
        ),
        .testTarget(
            name: "BatteryCoreTests",
            dependencies: ["BatteryCore", "BatteryUI"],
            path: "Tests/BatteryCoreTests"
        )
    ]
)
