// swift-tools-version: 6.0
import Foundation
import PackageDescription

let packageDirectory = URL(fileURLWithPath: Context.packageDirectory)
let workspaceRoot = packageDirectory
    .deletingLastPathComponent()
    .deletingLastPathComponent()
let rustReleaseLibDir = workspaceRoot.appendingPathComponent("target/release").path
let rustDebugLibDir = workspaceRoot.appendingPathComponent("target/debug").path

func rustLinkerFlags(preferRelease: Bool) -> [String] {
    let candidates = preferRelease
        ? [rustReleaseLibDir, rustDebugLibDir]
        : [rustDebugLibDir, rustReleaseLibDir]
    let existing = candidates.filter { FileManager.default.fileExists(atPath: $0) }
    let dirs = existing.isEmpty ? candidates : existing
    return dirs.map { "-L\($0)" } + ["-lavpp_engine"]
}

let engineLinkerSettings: [LinkerSetting] = [
    .unsafeFlags(
        rustLinkerFlags(preferRelease: true),
        .when(configuration: .release)
    ),
    .unsafeFlags(
        rustLinkerFlags(preferRelease: false),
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

let package = Package(
    name: "AVeryPersonalPainter",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "AVeryPersonalPainterCore", targets: ["AVeryPersonalPainterCore"]),
        .executable(name: "AVeryPersonalPainter", targets: ["AVeryPersonalPainter"]),
    ],
    targets: [
        .systemLibrary(
            name: "CAvppEngine",
            path: "Sources/CAvppEngine"
        ),
        .target(
            name: "AVeryPersonalPainterCore",
            dependencies: ["CAvppEngine"],
            path: "Sources/AVeryPersonalPainterCore",
            linkerSettings: engineLinkerSettings
        ),
        .executableTarget(
            name: "AVeryPersonalPainter",
            dependencies: ["AVeryPersonalPainterCore", "CAvppEngine"],
            path: "Sources/AVeryPersonalPainter",
            linkerSettings: engineLinkerSettings
        ),
        .testTarget(
            name: "AVeryPersonalPainterTests",
            dependencies: ["AVeryPersonalPainterCore"],
            path: "Tests/AVeryPersonalPainterTests"
        ),
    ]
)
