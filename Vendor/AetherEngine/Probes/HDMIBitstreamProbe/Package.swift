// swift-tools-version: 6.0

import PackageDescription

// Standalone HDMI audio bitstream passthrough probe for Apple TV 4K (tvOS 26/27).
// Kept independent from AetherEngine's root Package.swift (which includes macOS-only aetherctl)
// and independent from production playback so hardware experiments cannot regress playback.
let package = Package(
    name: "HDMIBitstreamProbe",
    platforms: [
        .tvOS(.v17),
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "HDMIBitstreamProbeCore",
            targets: ["HDMIBitstreamProbeCore"]
        ),
    ],
    targets: [
        .target(
            name: "HDMIBitstreamProbeCore",
            path: "Sources/HDMIBitstreamProbeCore",
            resources: [
                .copy("Resources/Samples"),
            ]
        ),
        .testTarget(
            name: "HDMIBitstreamProbeTests",
            dependencies: ["HDMIBitstreamProbeCore"],
            path: "Tests/HDMIBitstreamProbeTests"
        ),
    ]
)
