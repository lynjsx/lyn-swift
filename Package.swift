// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LynSwift",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "LynSwift", targets: ["LynSwift"]),
        .executable(name: "lyns", targets: ["LynCLI"])
    ],
    targets: [
        .target(
            name: "LynSwift",
            resources: [
                .copy("Resources/runtime"),
                .copy("Resources/ui")
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "LynCLI",
            dependencies: ["LynSwift"]
        ),
        .testTarget(
            name: "LynSwiftTests",
            dependencies: ["LynSwift"]
        )
    ]
)
