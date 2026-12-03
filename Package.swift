// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Bench",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Bench", targets: ["Bench"])
    ],
    targets: [
        .executableTarget(
            name: "Bench",
            path: "Sources/Bench",
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("IOKit")
            ]
        ),
        .testTarget(
            name: "BenchTests",
            dependencies: ["Bench"],
            path: "Tests/BenchTests"
        )
    ],
    swiftLanguageModes: [.v5]
)
