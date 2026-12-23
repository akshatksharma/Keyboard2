// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "KeyboardCore",
    platforms: [
        .iOS(.v26),
        .macOS(.v26)
    ],
    products: [
        .library(
            name: "KeyboardCore",
            targets: ["KeyboardCore"]
        )
    ],
    targets: [
        .target(
            name: "KeyboardCore",
            resources: [
                .process("HitZones/Resources")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "KeyboardCoreTests",
            dependencies: ["KeyboardCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
