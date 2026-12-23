// swift-tools-version: 5.9
// MetalRTX — Non-jailbroken iOS/iPadOS custom Metal runtime (arm64, iOS 16+)
// Built locally via `xtool` + SwiftPM on Linux, or via `.github/workflows/build-runtime.yml`.

import PackageDescription

let package = Package(
    name: "MetalRTX",
    platforms: [
        .iOS(.v16)
    ],
    products: [
        .library(
            name: "MetalRTX",
            type: .dynamic,
            targets: ["MetalRTX"]
        ),
        .library(
            name: "MetalRTXLogger",
            type: .dynamic,
            targets: ["MetalRTXLogger"]
        )
    ],
    targets: [
        .target(
            name: "MetalRTX",
            path: "Sources/MetalRTX",
            sources: [
                "Vendor/fishhook.c",
                "MRTXPackManager.mm",
                "MetalRTXMenu.mm",
                "MetalRTX.mm"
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
                    "-Wl,-install_name,@executable_path/Frameworks/MetalRTX.dylib"
                ])
            ]
        ),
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
