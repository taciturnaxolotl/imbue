// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "ImbueKit",
    platforms: [
        .iOS(.v18),
        .tvOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "ServerKit", targets: ["ServerKit"]),
        .library(name: "PlayerKit", targets: ["PlayerKit"]),
        .library(name: "DownloadKit", targets: ["DownloadKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/superuser404notfound/AetherEngine", .upToNextMinor(from: "7.80.0")),
    ],
    targets: [
        .target(name: "ServerKit"),
        .target(
            name: "PlayerKit",
            dependencies: [
                "ServerKit",
                .product(name: "AetherEngine", package: "AetherEngine"),
            ]
        ),
        .target(name: "DownloadKit", dependencies: ["ServerKit"]),
        .testTarget(name: "ServerKitTests", dependencies: ["ServerKit"]),
        .testTarget(name: "PlayerKitTests", dependencies: ["PlayerKit", "ServerKit"]),
        .testTarget(name: "DownloadKitTests", dependencies: ["DownloadKit", "ServerKit"]),
    ]
)
