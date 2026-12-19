// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PlexKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "PlexKit", targets: ["PlexKit"]),
        .library(name: "SonicKit", targets: ["SonicKit"]),
    ],
    targets: [
        .target(
            name: "PlexKit",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // On-device audio analysis (notes/sonic-analysis.md): Accelerate and
        // AVFAudio only, so it tests natively on macOS like PlexKit.
        .target(
            name: "SonicKit",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // `swift run -c release sonic <files>`: the analysis as JSON lines,
        // for measuring it against real tracks from the terminal.
        .executableTarget(
            name: "sonic",
            dependencies: ["SonicKit"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "SonicKitTests",
            dependencies: ["SonicKit"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "PlexKitTests",
            dependencies: ["PlexKit"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
