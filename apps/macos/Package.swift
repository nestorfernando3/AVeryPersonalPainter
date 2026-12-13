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
    let rawProfile = ProcessInfo.processInfo.environment["AVPP_RUST_PROFILE"]?
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()

    let profile: String
    switch rawProfile {
    case nil, "", "release":
        profile = "release"
    case "debug":
        profile = "debug"
    case let other?:
        fputs(
            "warning: [AVeryPersonalPainter] Unrecognized AVPP_RUST_PROFILE='\(other)' (expected 'release' or 'debug'); defaulting to 'release'.\n",
            stderr
        )
        profile = "release"
    }

    let selectedDir = (profile == "debug") ? rustDebugLibDir : rustReleaseLibDir
    let staticLibPath = "\(selectedDir)/libavpp_engine.a"
    if !fm.fileExists(atPath: staticLibPath) {
        let buildFlag = (profile == "debug") ? "--debug" : "--release"
        fputs(
            """
            warning: [AVeryPersonalPainter] Missing Rust static library for profile '\(profile)' at \(staticLibPath).
            Build it first with: ./scripts/build-rust.sh \(buildFlag)
            (Release is used by default; pass AVPP_RUST_PROFILE=debug only when linking a debug Rust build.)

            """,
            stderr
        )
    }
    return selectedDir
}

let activeRustLibDir = resolvedRustLibDir()

let engineLinkerSettings: [LinkerSetting] = [
    .unsafeFlags(["-L\(activeRustLibDir)", "-lavpp_engine"]),
    .linkedFramework("Metal"),
    .linkedFramework("AVFoundation"),
    .linkedFramework("CoreMedia"),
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
    defaultLocalization: "es",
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
            exclude: ["Resources/Localizable.xcstrings"],
            resources: [.process("Resources")],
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
