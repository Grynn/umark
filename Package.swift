// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "umark",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "umark",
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
