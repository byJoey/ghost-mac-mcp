// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GhostMacMCP",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "ghost-mac-mcp", targets: ["GhostMacMCP"])
    ],
    targets: [
        .executableTarget(
            name: "GhostMacMCP",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("Network")
            ]
        )
    ],
    swiftLanguageModes: [.v5]
)
