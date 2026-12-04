// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Beemr",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "Beemr",
            path: "Sources/Beemr",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
