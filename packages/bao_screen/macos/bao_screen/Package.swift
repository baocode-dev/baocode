// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "bao_screen",
    platforms: [
        .macOS("12.0")
    ],
    products: [
        .library(name: "bao-screen", targets: ["bao_screen"])
    ],
    dependencies: [],
    targets: [
        .target(
            name: "bao_screen",
            dependencies: [],
            linkerSettings: [
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("IOKit"),
                .linkedFramework("WebKit"),
                .linkedFramework("Carbon")
            ]
        )
    ]
)
