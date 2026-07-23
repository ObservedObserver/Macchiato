// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "MacchiatoCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MacchiatoCore", targets: ["MacchiatoCore"]),
    ],
    targets: [
        .target(
            name: "MacchiatoCore",
            path: "Macchiato",
            exclude: [
                "Assets.xcassets",
                "Info.plist",
                "MacchiatoApp.swift",
                "MenuView.swift",
                "PowerHelperClient.swift",
                "PowerManager.swift",
            ],
            sources: [
                "SleepDisabledRecovery.swift",
                "SleepDisabledWatchdog.swift",
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("IOKit"),
            ]
        ),
        .testTarget(
            name: "MacchiatoCoreTests",
            dependencies: ["MacchiatoCore"]
        ),
    ]
)
