// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacDiskMapKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MacDiskMapKit", targets: ["MacDiskMapKit"]),
    ],
    targets: [
        .target(
            name: "MacDiskMapKit",
            linkerSettings: [
                // Android phones are read over MTP through IOUSBHost (Darwin only).
                .linkedFramework("IOKit", .when(platforms: [.macOS])),
                .linkedFramework("IOUSBHost", .when(platforms: [.macOS])),
                // The USB debugging (ADB) key is created and used with Security.framework.
                .linkedFramework("Security", .when(platforms: [.macOS])),
            ]
        ),
        .testTarget(name: "MacDiskMapKitTests", dependencies: ["MacDiskMapKit"]),
    ]
)
