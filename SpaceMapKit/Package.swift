// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SpaceMapKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SpaceMapKit", targets: ["SpaceMapKit"]),
    ],
    targets: [
        .target(name: "SpaceMapKit"),
        .testTarget(name: "SpaceMapKitTests", dependencies: ["SpaceMapKit"]),
    ]
)
