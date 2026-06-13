// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "iDRACController",
    platforms: [
        .macOS(.v13)
    ],
    targets: [
        .executableTarget(
            name: "iDRACController",
            path: "Sources/iDRACController"
        )
    ]
)
