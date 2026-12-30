// swift-tools-version:5.9
import PackageDescription

// MossMailCore: everything the app and the `mossmail` CLI share. The data-folder guard lives here so both
// follow the same fail-closed rule (DESIGN.md §4).
let package = Package(
    name: "MossMailCore",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "MossMailCore", targets: ["MossMailCore"]),
        .executable(name: "mossmail", targets: ["mossmail"]),
    ],
    targets: [
        .target(name: "MossMailCore"),
        .executableTarget(name: "mossmail", dependencies: ["MossMailCore"]),
        // A made-up mailbox for screenshots and tests; not in the app.
        .executableTarget(name: "demo-mailbox", dependencies: ["MossMailCore"]),
        .testTarget(name: "MossMailCoreTests", dependencies: ["MossMailCore"]),
    ]
)
