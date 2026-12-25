// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Inline",
    platforms: [.iOS(.v15)],
    products: [.library(name: "Inline", targets: ["Inline"])],
    targets: [
        .target(name: "Inline", resources: [.process("Resources")]),
        .testTarget(name: "InlineTests", dependencies: ["Inline"]),
    ]
)
