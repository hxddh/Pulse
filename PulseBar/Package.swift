// swift-tools-version: 6.2
// Pulse 47.0.0 — Clean-slate Agent Inbox architecture.
// Targets macOS 15+ (Sequoia) with progressive macOS 26 (Tahoe) Liquid Glass support.
// Swift 6 strict concurrency everywhere; every shipping target treats warnings as errors.
import PackageDescription

let strict: [SwiftSetting] = [
    .treatAllWarnings(as: .error),
]

let package = Package(
    name: "PulseBar",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "PulseBar", targets: ["PulseBar"]),
        .executable(name: "pulse-hook", targets: ["PulseHook"]),
        .executable(name: "PulseQA", targets: ["PulseQA"]),
    ],
    targets: [
        // Pure Foundation + Darwin + SQLite3 kernel (zero AppKit / SwiftUI).
        .target(
            name: "PulseKit",
            path: "Sources/PulseKit",
            exclude: ["Agents/JS"],
            swiftSettings: strict,
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // Lightweight native hook receiver (zero AppKit, <5ms write + wakeup).
        .executableTarget(
            name: "PulseHook",
            dependencies: ["PulseKit"],
            path: "Sources/PulseHook",
            swiftSettings: strict
        ),
        // Native macOS menu-bar lamp + dual-mode Agent Inbox NSPanel app.
        .target(
            name: "PulseApp",
            dependencies: ["PulseKit"],
            path: "Sources/PulseApp",
            resources: [
                .copy("Resources/AgentIcons"),
                .copy("Resources/Brand"),
            ],
            swiftSettings: strict
        ),
        // Shipping app launcher.
        .executableTarget(
            name: "PulseBar",
            dependencies: ["PulseApp"],
            path: "Sources/PulseBar",
            swiftSettings: strict
        ),
        // Non-shipping QA/E2E helper (never packaged; verified by package_check.py).
        .executableTarget(
            name: "PulseQA",
            dependencies: ["PulseApp", "PulseKit"],
            path: "Sources/PulseQA",
            swiftSettings: strict
        ),
        // Comprehensive Swift Testing suite.
        .testTarget(
            name: "PulseBarTests",
            dependencies: ["PulseApp", "PulseQA", "PulseKit"],
            path: "Tests/PulseBarTests"
        ),
    ]
)
