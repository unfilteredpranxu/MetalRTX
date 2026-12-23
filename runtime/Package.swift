// swift-tools-version: 5.9
// MetalRTXLogger — Phase 0 1-frame Metal logger (non-jailbroken iOS/iPadOS, arm64)
// Built locally via `xtool` + SwiftPM on Linux, or via `.github/workflows/build-logger.yml`.

import PackageDescription

let package = Package(
    name: "MetalRTXLogger",
    platforms: [
        .iOS(.v16)
    ],
    products: [
        .library(
            name: "MetalRTXLogger",
            type: .dynamic,
            targets: ["MetalRTXLogger"]
        )
    ],
    targets: [
        .target(
            name: "MetalRTXLogger",
            path: "Sources/MetalRTXLogger",
            sources: [
                "Vendor/fishhook.c",
                "MetalRTXLogger.mm"
            ],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("Vendor"),
                .unsafeFlags(["-Wall", "-Wextra", "-Wno-unused-parameter"])
            ],
            cxxSettings: [
                .headerSearchPath("Vendor"),
                .unsafeFlags(["-std=c++17", "-fobjc-arc", "-Wall", "-Wextra", "-Wno-unused-parameter"])
            ],
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("UIKit"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Metal"),
                .unsafeFlags([
                    "-Xlinker", "-weak_framework", "-Xlinker", "MetalFX",
                    "-Wl,-install_name,@executable_path/MetalRTXLogger.dylib"
                ])
            ]
        )
    ]
)
