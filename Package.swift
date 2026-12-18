// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Gubu",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Gubu", targets: ["Gubu"]),
        .executable(name: "GubuSelfTest", targets: ["GubuSelfTest"])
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
            name: "GubuCore",
            path: "Sources/GubuCore",
            linkerSettings: [.linkedFramework("NetFS")]
        ),
        .target(
            name: "GubuUI",
            dependencies: [
                "GubuCore",
                .product(name: "Highlightr", package: "Highlightr"),
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ],
            path: "Sources/GubuUI"
        ),
        .target(
            name: "GubuApp",
            dependencies: ["GubuCore", "GubuUI"],
            path: "Sources/GubuApp"
        ),
        .executableTarget(
            name: "Gubu",
            dependencies: ["GubuCore", "GubuUI", "GubuApp"],
            path: "Sources/Gubu"
        ),
        // Runs the same checks as Tests/GubuTests without XCTest, which
        // requires a full Xcode install. Once Xcode is present the XCTest
        // target in Tests/GubuTests can be re-enabled in this manifest.
        .executableTarget(
            name: "GubuSelfTest",
            dependencies: ["GubuCore"],
            path: "Tests/GubuSelfTest"
        ),
        // Starts the app in its test mode and checks it from outside
        // (Scripts/ui-test.sh).
        .executableTarget(
            name: "GubuUITest",
            path: "Tests/GubuUITest"
        ),
        .executableTarget(
            name: "GubuBench",
            dependencies: ["GubuCore"],
            path: "Sources/GubuBench"
        )
    ]
)
