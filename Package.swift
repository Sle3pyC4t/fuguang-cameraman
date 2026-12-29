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
        .target(
            name: "FuguangTestSuites",
            dependencies: ["FuguangCore"],
            path: "Sources/FuguangTestSuites"
        ),
        .executableTarget(
            name: "FuguangTestRunner",
            dependencies: ["FuguangTestSuites"],
            path: "Sources/FuguangTestRunner"
        ),
        .testTarget(
            name: "FuguangCoreTests",
            dependencies: ["FuguangCore", "FuguangTestSuites"],
            path: "Tests/FuguangCoreTests"
        )
    ]
)
