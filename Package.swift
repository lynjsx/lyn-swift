// swift-tools-version: 6.0
import PackageDescription

// Linux has no CryptoKit, Secure Transport or SQLite module: there they are the system's OpenSSL 3 and SQLite
#if os(Linux)
let systemLibraries: [Target] = [
    .systemLibrary(name: "CLynOpenSSL", providers: [.apt(["libssl-dev"]), .yum(["openssl-devel"])]),
    .systemLibrary(name: "CLynSQLite", providers: [.apt(["libsqlite3-dev"]), .yum(["sqlite-devel"])]),
    .systemLibrary(name: "CLynStdio"),
    .systemLibrary(name: "CLynJail")
]
#else
let systemLibraries: [Target] = []
#endif

let package = Package(
    name: "LynSwift",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "LynSwift", targets: ["LynSwift"]),
        .executable(name: "lyns", targets: ["LynCLI"])
    ],
    targets: systemLibraries + [
        .target(
            name: "LynSwift",
            dependencies: systemLibraries.map { .init(stringLiteral: $0.name) },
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
            dependencies: ["LynSwift"],
            exclude: ["Fixtures"]
        )
    ]
)
