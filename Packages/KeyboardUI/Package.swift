// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "KeyboardUI",
    platforms: [
        .iOS(.v26)
    ],
    products: [
        .library(
            name: "KeyboardUI",
            targets: ["KeyboardUI"]
        )
    ],
    dependencies: [
        .package(path: "../KeyboardCore")
    ],
    targets: [
        .target(
            name: "KeyboardUI",
            dependencies: [
                .product(name: "KeyboardCore", package: "KeyboardCore")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
