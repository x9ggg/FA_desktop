// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FinanceAgent",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "FinanceAgent", targets: ["FinanceAgent"]),
    ],
    targets: [
        // Library holds all product logic so formal tests can import the market-data seam.
        .target(
            name: "FinanceAgentCore",
            path: "Sources/FinanceAgent",
            resources: [
                .copy("Resources/prompts"),
                .copy("Resources/prompts_internal"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "FinanceAgent",
            dependencies: ["FinanceAgentCore"],
            path: "Sources/FinanceAgentApp",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "FinanceAgentTests",
            dependencies: ["FinanceAgentCore"],
            path: "Tests/FinanceAgentTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
