// swift-tools-version:5.9
//
// Deskbuddy native-messaging host: the small stdio program Chrome launches for
// the Deskbuddy extension. It relays messages between the extension and the
// Deskbuddy app's local MCP server (docs/P4-CONTRACTS.md §3).
//
// The pure logic (framing, origin check, ready tracking, connection.json, MCP
// request/response handling) lives in `DeskbuddyBrowserHostCore` so it can be
// unit tested without stdin/stdout or a running app.

import PackageDescription

let package = Package(
    name: "DeskbuddyBrowserHost",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "deskbuddy-browser-host", targets: ["deskbuddy-browser-host"]),
    ],
    targets: [
        .target(name: "DeskbuddyBrowserHostCore"),
        .executableTarget(
            name: "deskbuddy-browser-host",
            dependencies: ["DeskbuddyBrowserHostCore"]
        ),
        .testTarget(
            name: "DeskbuddyBrowserHostCoreTests",
            dependencies: ["DeskbuddyBrowserHostCore"]
        ),
    ]
)
