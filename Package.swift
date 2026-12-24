// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "StitchRelay",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "StitchRelay", targets: ["StitchRelay"]),
        .library(name: "StitchRelayUI", targets: ["StitchRelayUI"])
    ],
    targets: [
        .target(name: "StitchRelay"),
        .target(name: "StitchRelayUI", dependencies: ["StitchRelay"]),
        .testTarget(name: "StitchRelayUITests", dependencies: ["StitchRelayUI", "StitchRelay"]),
        .target(name: "LabModel", dependencies: ["StitchRelay"], path: "Examples/RelayDemo/Model"),
        .testTarget(name: "StitchRelayTests", dependencies: ["StitchRelay", "LabModel"])
    ]
)
