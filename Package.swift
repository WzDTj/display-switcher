// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "display-switcher",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(
            name: "display-switcher",
            targets: ["display-switcher"]
        ),
        .library(
            name: "DisplaySwitcherCore",
            targets: ["DisplaySwitcherCore"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0")
    ],
    targets: [
        .target(
            name: "CIOAVService",
            path: "Sources/CIOAVService",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .target(
            name: "DisplaySwitcherCore",
            dependencies: ["CIOAVService"],
            path: "Sources/DisplaySwitcherCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .executableTarget(
            name: "display-switcher",
            dependencies: [
                "DisplaySwitcherCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser")
            ],
            path: "Sources/display-switcher"
        ),
        .testTarget(
            name: "DisplaySwitcherCoreTests",
            dependencies: ["DisplaySwitcherCore"],
            path: "Tests/DisplaySwitcherCoreTests"
        )
    ]
)
