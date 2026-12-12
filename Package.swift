// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "OpenUsage",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "Tanks", targets: ["OpenUsageApp"]),
        .executable(name: "tanks-cli", targets: ["OpenUsageCLI"])
    ],
    dependencies: [],
    targets: [
        .target(
            name: "OpenUsage",
            dependencies: [],
            path: "Sources/OpenUsage",
            // script/build_and_run.sh and script/release.sh compile the catalog into the app bundle.
            exclude: ["Localizable.xcstrings"],
            resources: [
                .copy("Resources/ProviderIcons")
            ]
        ),
        .executableTarget(
            name: "OpenUsageApp",
            dependencies: ["OpenUsage"],
            path: "Sources/OpenUsageApp"
        ),
        .executableTarget(
            name: "OpenUsageCLI",
            dependencies: ["OpenUsage"],
            path: "Sources/OpenUsageCLI"
        ),
        .testTarget(
            name: "OpenUsageTests",
            dependencies: ["OpenUsage"],
            path: "Tests/OpenUsageTests"
        ),
        .testTarget(
            name: "OpenUsageCLITests",
            dependencies: ["OpenUsageCLI"],
            path: "Tests/OpenUsageCLITests"
        )
    ]
)
