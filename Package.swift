// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Plainview",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "PlainviewKit"),
        .testTarget(name: "PlainviewKitTests", dependencies: ["PlainviewKit"]),
    ]
)
