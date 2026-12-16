// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Hippo",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Hippo", targets: ["Hippo"]),
        .executable(name: "HippoSelfTest", targets: ["HippoSelfTest"])
    ],
    targets: [
        .target(
            name: "HippoCore",
            path: "Sources/HippoCore",
            linkerSettings: [.linkedFramework("NetFS")]
        ),
        .target(
            name: "HippoUI",
            dependencies: ["HippoCore"],
            path: "Sources/HippoUI"
        ),
        .target(
            name: "HippoApp",
            dependencies: ["HippoCore", "HippoUI"],
            path: "Sources/HippoApp"
        ),
        .executableTarget(
            name: "Hippo",
            dependencies: ["HippoCore", "HippoUI", "HippoApp"],
            path: "Sources/Hippo"
        ),
        // Runs the same checks as Tests/HippoTests without XCTest, which
        // requires a full Xcode install. Once Xcode is present the XCTest
        // target in Tests/HippoTests can be re-enabled in this manifest.
        .executableTarget(
            name: "HippoSelfTest",
            dependencies: ["HippoCore"],
            path: "Tests/HippoSelfTest"
        ),
        .executableTarget(
            name: "HippoBench",
            dependencies: ["HippoCore"],
            path: "Sources/HippoBench"
        )
    ]
)
