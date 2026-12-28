// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "FuguangCore",
    platforms: [
        .macOS(.v14),
        .iOS("18.0")
    ],
    products: [
        .library(
            name: "FuguangCore",
            targets: ["FuguangCore"]
        ),
        .executable(
            name: "FuguangTestRunner",
            targets: ["FuguangTestRunner"]
        )
    ],
    targets: [
        .target(
            name: "FuguangCore",
            path: "Sources/FuguangCore"
        ),
        .executableTarget(
            name: "FuguangTestRunner",
            dependencies: ["FuguangCore"],
            path: "Sources/FuguangTestRunner"
        ),
        .testTarget(
            name: "FuguangCoreTests",
            dependencies: ["FuguangCore"],
            path: "Tests/FuguangCoreTests"
        )
    ]
)
