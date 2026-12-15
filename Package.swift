// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LogPlayer",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "LogPlayer", targets: ["LogPlayer"])
    ],
    targets: [
        .executableTarget(
            name: "LogPlayer",
            path: "Sources/LogPlayer",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .testTarget(
            name: "LogPlayerTests",
            dependencies: ["LogPlayer"],
            path: "Tests/LogPlayerTests"
        )
    ]
)
