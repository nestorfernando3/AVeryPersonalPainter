// swift-tools-version: 6.0
import Foundation
import PackageDescription

let packageDirectory = URL(fileURLWithPath: Context.packageDirectory)
let workspaceRoot = packageDirectory
    .deletingLastPathComponent()
    .deletingLastPathComponent()
let rustReleaseLibDir = workspaceRoot.appendingPathComponent("target/release").path
let rustDebugLibDir = workspaceRoot.appendingPathComponent("target/debug").path

func resolvedRustLibDir() -> String {
    let fm = FileManager.default
    if let explicit = ProcessInfo.processInfo.environment["AVPP_RUST_PROFILE"]?.lowercased() {
        if explicit == "release" { return rustReleaseLibDir }
        if explicit == "debug" { return rustDebugLibDir }
    }
    let debugLib = "\(rustDebugLibDir)/libavpp_engine.a"
    let releaseLib = "\(rustReleaseLibDir)/libavpp_engine.a"
    let debugDate = (try? fm.attributesOfItem(atPath: debugLib)[.modificationDate]) as? Date
    let releaseDate = (try? fm.attributesOfItem(atPath: releaseLib)[.modificationDate]) as? Date
    switch (debugDate, releaseDate) {
    case let (d?, r?):
        return r > d ? rustReleaseLibDir : rustDebugLibDir
    case (.some, .none):
        return rustDebugLibDir
    case (.none, .some):
        return rustReleaseLibDir
    case (.none, .none):
        return rustDebugLibDir
    }
}

let activeRustLibDir = resolvedRustLibDir()

let engineLinkerSettings: [LinkerSetting] = [
    .unsafeFlags(["-L\(activeRustLibDir)", "-lavpp_engine"]),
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
