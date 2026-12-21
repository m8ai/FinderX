// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "FinderX",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "FinderX",
            path: "Sources/FinderX"
        ),
        .testTarget(
            name: "FinderXTests",
            dependencies: ["FinderX"],
            path: "Tests/FinderXTests"
        ),
    ]
)
