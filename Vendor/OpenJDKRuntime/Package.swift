// swift-tools-version: 5.9
import PackageDescription

// The OpenJDK Zero VM for tvOS (OpenJDK, GPL-2.0 with the Classpath Exception), the code
// of CS3Bridge: CloudStream plugins in Nuvio (Core/CS3). The VM alone: its Java class
// library and the engine are downloaded when someone turns CloudStream plugins on
// (CS3Runtime). Built and published by david325345/NuvioTVOS's "CS3Bridge runtime for
// Nuvio" workflow (branch cs3bridge); after a new build, update the URL and the checksum it
// prints, and CS3Runtime.Release.
let package = Package(
    name: "OpenJDKRuntime",
    platforms: [
        .tvOS("18.0"),
    ],
    products: [
        .library(
            name: "OpenJDKRuntime",
            targets: ["OpenJDKRuntime"]
        ),
    ],
    targets: [
        .binaryTarget(
            name: "OpenJDKRuntime",
            url: "https://github.com/david325345/NuvioTVOS/releases/download/cs3-runtime-r1/OpenJDKRuntime.xcframework.zip",
            checksum: "21b6e138c93462967f143d929ec4dc2a15d4dcaaee9119a343220d336d581093"
        ),
    ]
)
