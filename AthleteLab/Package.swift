// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AthleteLabCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "AthleteLabCore", targets: ["AthleteLabCore"])
    ],
    targets: [
        .target(
            name: "AthleteLabCore",
            path: "iOS",
            sources: ["Models.swift"]
        ),
        .testTarget(
            name: "AthleteLabCoreTests",
            dependencies: ["AthleteLabCore"],
            path: "Tests/SwiftTests"
        )
    ]
)
