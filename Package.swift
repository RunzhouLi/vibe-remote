// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "OpenVoiceBridge",
    platforms: [.macOS(.v14)],
    products: [
        .executable(
            name: "XiaomiRemoteBridgeMac",
            targets: ["XiaomiRemoteBridgeMac"]
        )
    ],
    dependencies: [
        // A2UI 1.0 core only (parsing, validation). A2UISwiftUI needs Xcode's SwiftUI
        // macro plugin, which Command Line Tools builds lack; see docs/VOICE_SHORTCUTS.md.
        .package(url: "https://github.com/a2ui-project/a2ui", exact: "0.13.0+swift"),
        // For `Schema` in the ask catalog's custom component; A2UI pins it to 0.13.x.
        .package(url: "https://github.com/ajevans99/swift-json-schema", .upToNextMinor(from: "0.13.1")),
    ],
    targets: [
        // Sparkle 2.9.2, vendored and pinned; see scripts/test.sh.
        .binaryTarget(
            name: "Sparkle",
            path: "Vendor/Sparkle.xcframework"
        ),
        // The ask_user panel's catalog and parser, shared by the app and AskSurfaceCheck.
        .target(
            name: "AskSurface",
            dependencies: [
                .product(name: "A2UISwiftCore", package: "a2ui"),
                .product(name: "BasicCatalog", package: "a2ui"),
                .product(name: "JSONSchema", package: "swift-json-schema"),
            ],
            path: "Sources/AskSurface"
        ),
        .executableTarget(
            name: "AskSurfaceCheck",
            dependencies: ["AskSurface"],
            path: "Sources/AskSurfaceCheck"
        ),
        .executableTarget(
            name: "XiaomiRemoteBridgeMac",
            dependencies: ["Sparkle", "AskSurface"],
            path: "Sources/XiaomiRemoteBridgeMac",
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-rpath",
                    "-Xlinker", "@executable_path/../Frameworks"
                ])
            ]
        ),
        .testTarget(
            name: "XiaomiRemoteBridgeMacTests",
            dependencies: ["XiaomiRemoteBridgeMac"],
            path: "Tests/XiaomiRemoteBridgeMacTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
