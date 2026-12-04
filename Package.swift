// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "umark",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        .executableTarget(
            name: "umark",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/umark",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "umarkTests",
            dependencies: ["umark"],
            path: "Tests/umarkTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
