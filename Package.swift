// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Lectern",
    platforms: [.macOS("26.0")],  // Liquid Glass
    targets: [
        // Reine Logik ohne Kamera/Mikrofon: Skript lesen, Gesprochenes mit dem Text abgleichen.
        .target(name: "LecternCore"),
        .executableTarget(name: "Lectern", dependencies: ["LecternCore"]),
        // MCP-Server für Claude und Codex; liegt in der App als Contents/MacOS/lectern-mcp.
        .executableTarget(name: "LecternMCP", dependencies: ["LecternCore"]),
        .testTarget(name: "LecternCoreTests", dependencies: ["LecternCore"]),
    ],
    swiftLanguageModes: [.v5]
)
