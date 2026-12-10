// swift-tools-version: 6.0
import PackageDescription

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
                .unsafeFlags([
                    "-L../../target/release",
                    "-L../../target/debug",
                    "-lavpp_engine",
                ]),
                .linkedFramework("Metal"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("IOKit"),
                .linkedFramework("IOSurface"),
            ]
        ),
    ]
)
