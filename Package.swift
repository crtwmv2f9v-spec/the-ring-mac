// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "TheRingMac",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "TheRingCore", targets: ["TheRingCore"]),
        .executable(name: "TheRingMac", targets: ["TheRingMac"]),
        .executable(name: "TheRingVerify", targets: ["TheRingVerify"])
    ],
    targets: [
        .target(
            name: "TheRingCore",
            path: "Sources/TheRingCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ScreenCaptureKit")
            ]
        ),
        .executableTarget(
            name: "TheRingMac",
            dependencies: ["TheRingCore"],
            path: "Sources/TheRingMac",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ScreenCaptureKit")
            ]
        ),
        .executableTarget(
            name: "TheRingVerify",
            dependencies: ["TheRingCore"],
            path: "Sources/TheRingVerify"
        )
    ]
)
