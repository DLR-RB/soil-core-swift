// swift-tools-version: 6.2
import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances")
]

let package = Package(
    name: "soil-swift",
    platforms: [
        .macOS(.v13),
        .iOS(.v15),
        .tvOS(.v15),
        .watchOS(.v8)
    ],
    products: [
        .library(
            name: "Soil",
            targets: ["Soil"]
        ),
        .library(
            name: "SoilFileStorage",
            targets: ["SoilFileStorage"]
        ),
    ],
    targets: [
        .target(
            name: "Soil",
            swiftSettings: swiftSettings
        ),
        .target(
            name: "SoilFileStorage",
            dependencies: ["Soil"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "SoilTests",
            dependencies: ["Soil"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "SoilFileStorageTests",
            dependencies: ["Soil", "SoilFileStorage"],
            swiftSettings: swiftSettings
        ),
    ]
)
