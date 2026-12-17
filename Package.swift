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
    dependencies: [
        // Syntax colors in the preview (MIT; bundles highlight.js, BSD-3-Clause).
        // Pinned to a reviewed commit; see THIRD_PARTY_NOTICES.md.
        .package(url: "https://github.com/raspu/Highlightr.git", revision: "da9bb2e4604da001f1d1a1adaa55f6a38509b405"),
        // The terminal that can take the preview's place (MIT), v1.99.6.
        // Pinned to a reviewed commit; see THIRD_PARTY_NOTICES.md.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", revision: "2ac12e98beadedc67cd56e622285a38f369075b8")
    ],
    targets: [
        .target(
            name: "HippoCore",
            path: "Sources/HippoCore",
            linkerSettings: [.linkedFramework("NetFS")]
        ),
        .target(
            name: "HippoUI",
            dependencies: [
                "HippoCore",
                .product(name: "Highlightr", package: "Highlightr"),
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ],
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
