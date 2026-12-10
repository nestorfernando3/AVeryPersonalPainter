// swift-tools-version: 6.0
import Foundation
import PackageDescription

let packageDirectory = URL(fileURLWithPath: Context.packageDirectory)
let workspaceRoot = packageDirectory
    .deletingLastPathComponent()
    .deletingLastPathComponent()
let rustReleaseLibDir = workspaceRoot.appendingPathComponent("target/release").path
let rustDebugLibDir = workspaceRoot.appendingPathComponent("target/debug").path

let package = Package(
    name: "AVeryPersonalPainter",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "AVeryPersonalPainter", targets: ["AVeryPersonalPainter"]),
    ],
    targets: [
        .systemLibrary(
            name: "CAvppEngine",
            path: "Sources/CAvppEngine"
        ),
        .executableTarget(
            name: "AVeryPersonalPainter",
            dependencies: ["CAvppEngine"],
            path: "Sources/AVeryPersonalPainter",
            linkerSettings: [
                .unsafeFlags(
                    [
                        "-L\(rustReleaseLibDir)",
                        "-L\(rustDebugLibDir)",
                        "-lavpp_engine",
                    ],
                    .when(configuration: .release)
                ),
                .unsafeFlags(
                    [
                        "-L\(rustDebugLibDir)",
                        "-L\(rustReleaseLibDir)",
                        "-lavpp_engine",
                    ],
                    .when(configuration: .debug)
                ),
                .linkedFramework("Metal"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Foundation"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("IOKit"),
                .linkedFramework("IOSurface"),
            ]
        ),
    ]
)
