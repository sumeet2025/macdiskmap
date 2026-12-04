// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SpaceMapKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SpaceMapKit", targets: ["SpaceMapKit"]),
    ],
    targets: [
        .target(
            name: "SpaceMapKit",
            linkerSettings: [
                // Android phones are read over MTP through IOUSBHost (Darwin only).
                .linkedFramework("IOKit", .when(platforms: [.macOS])),
                .linkedFramework("IOUSBHost", .when(platforms: [.macOS])),
            ]
        ),
        .testTarget(name: "SpaceMapKitTests", dependencies: ["SpaceMapKit"]),
    ]
)
