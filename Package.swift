// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Plainview",
    platforms: [.macOS(.v26)],
    dependencies: [
        // The JSON grammar refers to the wrapper by this address. Using another one gives two copies.
        .package(url: "https://github.com/ChimeHQ/SwiftTreeSitter", from: "0.10.0"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-json", from: "0.24.8"),
        .package(url: "https://github.com/jpsim/Yams", from: "6.4.1"),
    ],
    targets: [
        .target(name: "PlainviewKit", dependencies: [.product(name: "SwiftTreeSitter", package: "SwiftTreeSitter")]),
        .target(name: "JSONBundle", dependencies: [
            "PlainviewKit",
            .product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
            .product(name: "TreeSitterJSON", package: "tree-sitter-json"),
        ]),
        // A copy, because the grammar's own package leaves out scanner.c when used as a dependency.
        .target(name: "TreeSitterYAML", exclude: ["LICENSE", "schema.core.c"], cSettings: [.headerSearchPath(".")]),
        .target(name: "YAMLBundle", dependencies: [
            "PlainviewKit",
            .product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
            "TreeSitterYAML",
            .product(name: "Yams", package: "Yams"),
        ]),
        .target(name: "CSVBundle", dependencies: ["PlainviewKit"]),
        .target(name: "PlainviewEditor", dependencies: ["PlainviewKit"]),
        .target(name: "PlainviewApp", dependencies: ["PlainviewEditor", "PlainviewKit", "JSONBundle", "YAMLBundle", "CSVBundle"]),
        .executableTarget(name: "Plainview", dependencies: ["PlainviewApp"]),
        .testTarget(name: "PlainviewKitTests", dependencies: ["PlainviewKit"]),
        .testTarget(name: "JSONBundleTests", dependencies: ["JSONBundle", "PlainviewKit"]),
        .testTarget(name: "YAMLBundleTests", dependencies: ["YAMLBundle", "JSONBundle", "PlainviewKit"]),
        .testTarget(name: "CSVBundleTests", dependencies: ["CSVBundle", "PlainviewKit"]),
        .testTarget(name: "PlainviewEditorTests", dependencies: ["PlainviewEditor", "PlainviewKit", "JSONBundle", "CSVBundle"]),
        .testTarget(name: "PlainviewAppTests", dependencies: ["PlainviewApp", "PlainviewEditor", "PlainviewKit"]),
    ]
)
