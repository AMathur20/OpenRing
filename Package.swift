// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenRing",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "OpenRingCore",
            targets: ["OpenRingCore"]
        ),
        .library(
            name: "OpenRingStorage",
            targets: ["OpenRingStorage"]
        ),
        .library(
            name: "OpenRingMock",
            targets: ["OpenRingMock"]
        ),
        .library(
            name: "OpenRingAI",
            targets: ["OpenRingAI"]
        ),
        .library(
            name: "OpenRingUI",
            targets: ["OpenRingUI"]
        ),
        .executable(
            name: "OpenRingApp",
            targets: ["OpenRingApp"]
        ),
        .executable(
            name: "openring-mock",
            targets: ["MockRunner"]
        )
    ],
    dependencies: [],
    targets: [
        // Core protocol, cryptography, event decoders, packet reassembly & DSP
        .target(
            name: "OpenRingCore",
            dependencies: [],
            path: "Sources/OpenRingCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),

        // Persistence layer: SQLite WAL mode via Apple libsqlite3 (zero external dependencies)
        .target(
            name: "OpenRingStorage",
            dependencies: [
                "OpenRingCore"
            ],
            path: "Sources/OpenRingStorage",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),

        // Virtual BLE Peripheral & Synthetic Telemetry Generator
        .target(
            name: "OpenRingMock",
            dependencies: ["OpenRingCore"],
            path: "Sources/OpenRingMock",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),

        // Prebuilt Metal-accelerated llama.cpp XCFramework (b13556, ios-arm64 + macos-arm64_x86_64)
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b13556/llama-b13556-xcframework.zip",
            checksum: "69cd0d4adffb062a25022afb906d685096f6025b3b28eecf74ec611d58970c63"
        ),

        // On-device Edge AI: quantized Qwen3 / llama.cpp Metal GPU inference engine & recovery synthesis
        .target(
            name: "OpenRingAI",
            dependencies: [
                "OpenRingCore",
                "OpenRingStorage",
                "llama"
            ],
            path: "Sources/OpenRingAI",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),

        // Native SwiftUI presentation layer & interactive 60 FPS charts (DEC-018)
        .target(
            name: "OpenRingUI",
            dependencies: [
                "OpenRingCore",
                "OpenRingStorage",
                "OpenRingAI"
            ],
            path: "Sources/OpenRingUI",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),

        // Application entry point wrapper
        .executableTarget(
            name: "OpenRingApp",
            dependencies: [
                "OpenRingUI",
                "OpenRingCore",
                "OpenRingStorage",
                "OpenRingAI"
            ],
            path: "Sources/OpenRingApp",
            exclude: ["Info.plist", "OpenRing.entitlements", "Assets.xcassets"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),

        // macOS CLI tool to run the virtual Oura peripheral
        .executableTarget(
            name: "MockRunner",
            dependencies: [
                "OpenRingMock",
                "OpenRingCore"
            ],
            path: "Sources/MockRunner",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),

        // Unit tests for core protocol, framing, crypto, decoders & DSP
        .testTarget(
            name: "OpenRingCoreTests",
            dependencies: ["OpenRingCore"],
            path: "Tests/OpenRingCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),

        // Unit tests for local storage & queries
        .testTarget(
            name: "OpenRingStorageTests",
            dependencies: [
                "OpenRingStorage",
                "OpenRingCore",
                "OpenRingMock"
            ],
            path: "Tests/OpenRingStorageTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),

        // Unit tests for virtual mock peripheral
        .testTarget(
            name: "OpenRingMockTests",
            dependencies: [
                "OpenRingMock",
                "OpenRingCore"
            ],
            path: "Tests/OpenRingMockTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),

        // Unit tests for Edge AI engine, prompt builder & inference pipeline
        .testTarget(
            name: "OpenRingAITests",
            dependencies: [
                "OpenRingAI",
                "OpenRingStorage",
                "OpenRingCore"
            ],
            path: "Tests/OpenRingAITests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),

        // Unit tests for UI ViewModels, formatting & presentation
        .testTarget(
            name: "OpenRingUITests",
            dependencies: [
                "OpenRingUI",
                "OpenRingCore",
                "OpenRingStorage",
                "OpenRingAI"
            ],
            path: "Tests/OpenRingUITests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)

