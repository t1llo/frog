// swift-tools-version: 6.2
// Frog, rebuilt. docs/rebuild/architecture.md is the blueprint.
// Lower modules never import higher ones, and features never import each other:
//   FrogCore → FrogKit, FrogStorage, system services → FrogIntelligence → features → FrogApp
import Foundation
import PackageDescription

let strict: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
]

/// One system service: a module that wraps one part of macOS behind a protocol.
/// A service may keep a README.md beside its code; it's documentation, not a resource. SwiftPM caches this manifest,
/// so after adding a README, touch Package.swift.
func service(_ name: String, _ deps: [Target.Dependency] = []) -> Target {
    let path = "Sources/System/\(name)"
    return .target(name: name, dependencies: ["FrogCore"] + deps, path: path, exclude: readme(in: path),
                   swiftSettings: strict)
}

func readme(in path: String) -> [String] {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(path)
    return FileManager.default.fileExists(atPath: url.appendingPathComponent("README.md").path) ? ["README.md"] : []
}

/// One feature: a module that depends on FrogCore, FrogKit and the services it uses, never on another feature.
func feature(_ name: String, _ deps: [Target.Dependency] = []) -> Target {
    let path = "Sources/Features/\(name)"
    return .target(name: name, dependencies: ["FrogCore", "FrogKit"] + deps, path: path, exclude: readme(in: path),
                   swiftSettings: strict)
}

/// Every module gets its own test target, so work on one never breaks the build of another's tests.
func tests(_ module: String, _ extra: [Target.Dependency] = []) -> Target {
    .testTarget(name: "\(module)Tests", dependencies: [.target(name: module)] + extra, path: "Tests/\(module)Tests",
                swiftSettings: strict)
}

let services = ["FrogInput", "FrogAccessibility", "FrogWindows", "FrogPasteboard", "FrogSelection",
                "FrogCapture", "FrogPower", "FrogSensors", "FrogMenuBar", "FrogApps"]
let features = ["WritingFeature", "ExplainFeature", "DictationFeature", "CommandBarFeature", "ShortcutsFeature",
                "ClipboardFeature", "WindowSwitcherFeature", "WindowManagementFeature",
                "SystemMonitorFeature", "LLMUsageFeature", "StayAwakeFeature", "HiddenBarFeature",
                "ScreenshotsFeature", "AppCleanerFeature", "PhoneFeature"]

let package = Package(
    name: "Frog",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Frog", targets: ["FrogApp"]),
        .executable(name: "FrogInference", targets: ["FrogInference"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0"),
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.12.1"),
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "1.10.0"),
        // Only the FrogInference XPC service links the heavy model runtimes; the app stays small.
        // Parakeet speech recognition on the Neural Engine. No traits: speech recognition only.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.0", traits: []),
        // Local language models on MLX.
        .package(url: "https://github.com/ml-explore/mlx-swift-lm.git", exact: "2.31.3"),
        .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.2.1"),
    ],
    targets: [
        // Contracts every module shares: Feature, Action, settings, logging, signposts. No dependencies.
        .target(name: "FrogCore", path: "Sources/FrogCore", swiftSettings: strict),
        // The design system: tokens, surfaces, controls and the prebuilt floating panel. SwiftUI and AppKit only.
        .target(name: "FrogKit", dependencies: ["FrogCore"], path: "Sources/FrogKit", swiftSettings: strict),
        // The database (clipboard history, usage, run history) and the settings file.
        .target(name: "FrogStorage", dependencies: ["FrogCore", .product(name: "GRDB", package: "GRDB.swift")],
                path: "Sources/FrogStorage", swiftSettings: strict),

        service("FrogInput", ["FrogKit", .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts")]),
        service("FrogAccessibility"),
        service("FrogWindows", ["FrogAccessibility"]),
        service("FrogPasteboard"),
        service("FrogSelection", ["FrogAccessibility", "FrogPasteboard"]),
        service("FrogCapture"),
        service("FrogPower"),
        service("FrogSensors"),
        service("FrogMenuBar", ["FrogKit"]),
        service("FrogApps"),

        // Model catalog and management; speech and language clients. Heavy models run in FrogInference.
        .target(name: "FrogIntelligence", dependencies: ["FrogCore", "FrogKit"], path: "Sources/FrogIntelligence",
                swiftSettings: strict),

        feature("WritingFeature", ["FrogInput", "FrogSelection", "FrogPasteboard", "FrogIntelligence", "FrogStorage"]),
        feature("ExplainFeature", ["FrogInput", "FrogSelection", "FrogPasteboard", "FrogIntelligence", "FrogStorage"]),
        feature("DictationFeature", ["FrogInput", "FrogPasteboard", "FrogIntelligence", "FrogStorage"]),
        feature("CommandBarFeature", ["FrogInput", "FrogApps", "FrogStorage"]),
        feature("ShortcutsFeature", ["FrogInput", "FrogApps"]),
        feature("ClipboardFeature", ["FrogInput", "FrogPasteboard", "FrogStorage"]),
        feature("WindowSwitcherFeature", ["FrogInput", "FrogWindows"]),
        feature("WindowManagementFeature", ["FrogInput", "FrogWindows"]),
        feature("SystemMonitorFeature", ["FrogSensors", "FrogMenuBar"]),
        feature("LLMUsageFeature", ["FrogStorage", "FrogMenuBar"]),
        feature("StayAwakeFeature", ["FrogPower", "FrogMenuBar", "FrogInput"]),
        feature("HiddenBarFeature", ["FrogMenuBar", "FrogAccessibility", "FrogInput"]),
        feature("ScreenshotsFeature", ["FrogCapture", "FrogPasteboard"]),
        feature("AppCleanerFeature", ["FrogApps"]),
        feature("PhoneFeature", ["FrogPasteboard"]),

        // The composition root: builds the services, registers the features, owns the settings window.
        .executableTarget(
            name: "FrogApp",
            dependencies: ["FrogCore", "FrogKit", "FrogStorage", "FrogIntelligence",
                           .product(name: "Sparkle", package: "Sparkle")]
                + services.map { .target(name: $0) } + features.map { .target(name: $0) },
            path: "Sources/FrogApp",
            swiftSettings: strict,
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        // The XPC service that loads and runs speech and language models outside the app.
        .executableTarget(name: "FrogInference", dependencies: [
            "FrogIntelligence",
            .product(name: "FluidAudio", package: "FluidAudio"),
            .product(name: "MLXLLM", package: "mlx-swift-lm"),
            .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
            .product(name: "Hub", package: "swift-transformers"),
        ], path: "Sources/FrogInference", swiftSettings: strict),

        tests("FrogCore"),
        tests("FrogKit"),
        tests("FrogStorage"),
        tests("FrogInput"),
        tests("FrogAccessibility", ["FrogWindows"]),
        tests("FrogPasteboard"),
        tests("FrogSelection"),
        tests("FrogCapture"),
        tests("FrogPower"),
        tests("FrogSensors"),
        tests("FrogMenuBar"),
        tests("FrogApps"),
        tests("FrogIntelligence"),
    ] + features.map { tests($0, ["FrogInput", "FrogPasteboard", "FrogSelection", "FrogIntelligence", "FrogStorage", "FrogWindows"]) } + [
        tests("FrogApp", ["FrogCore", "FrogKit", "FrogStorage", "FrogIntelligence", "FrogInput", "FrogPasteboard",
                          "FrogPower", "FrogSensors", "FrogApps", "FrogMenuBar",
                          "StayAwakeFeature", "SystemMonitorFeature", "LLMUsageFeature", "HiddenBarFeature",
                          "PhoneFeature", "CommandBarFeature", "ClipboardFeature", "WindowSwitcherFeature"]),
        .testTarget(name: "FrogPerfTests", dependencies: ["FrogApp", "FrogCore"], path: "Tests/FrogPerfTests",
                    swiftSettings: strict),
    ]
)
