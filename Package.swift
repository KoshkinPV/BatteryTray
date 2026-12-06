// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BatteryTray",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "BatteryTray", targets: ["BatteryTray"])
    ],
    targets: [
        .executableTarget(
            name: "BatteryTray",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreBluetooth")
            ]
        )
    ]
)
