// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Everby",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Everby", targets: ["EverbyApp"]),
        .executable(name: "EverbySmokeTests", targets: ["EverbySmokeTests"]),
        .library(name: "EverbyCore", targets: ["EverbyCore"])
    ],
    targets: [
        .target(name: "EverbyCore"),
        .executableTarget(
            name: "EverbyApp",
            dependencies: ["EverbyCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Speech")
            ]
        ),
        .executableTarget(
            name: "EverbySmokeTests",
            dependencies: ["EverbyCore"]
        )
    ]
)
