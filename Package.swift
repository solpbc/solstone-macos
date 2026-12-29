// swift-tools-version: 6.1
// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import PackageDescription

let package = Package(
    name: "solstone",
    defaultLocalization: "en-US",
    platforms: [
        .macOS(.v15)
    ],
    // The shared Mac libraries (including SetupChrome) the Journal app consumes at an exact revision of this
    // repository (solstone-journal, platforms/macos). The capture app and its helpers
    // stay local to this package.
    products: [
        .library(name: "SolstoneCore", targets: ["SolstoneCore"]),
        .library(name: "JournalMarkKit", targets: ["JournalMarkKit"]),
        .library(name: "JournalLocalAccess", targets: ["JournalLocalAccess"]),
        .library(name: "SetupChrome", targets: ["SetupChrome"]),
        .library(name: "UpdateKit", targets: ["UpdateKit"]),
        .library(name: "Sparkle", targets: ["Sparkle"]),
        .library(name: "WatchdogKit", targets: ["WatchdogKit"]),
        .library(name: "MacTestSupport", targets: ["MacTestSupport"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
        .package(url: "https://github.com/solpbc/solstone-photos-swift.git", exact: "0.2.18")
    ],
    targets: [
        .binaryTarget(name: "Sparkle", path: "vendor/sparkle/Sparkle.xcframework"),
        .target(
            name: "SolstoneCore",
            path: "Sources/SolstoneCore",
            resources: [.process("Localization")],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "JournalLocalAccess",
            dependencies: [.target(name: "SolstoneCore")],
            path: "Sources/JournalLocalAccess",
            resources: [.process("Localization")],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "JournalMarkKit",
            dependencies: [
                .target(name: "SolstoneCore")
            ],
            path: "Sources/JournalMarkKit",
            resources: [
                .process("Localization"),
                .copy("Resources")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreText")
            ]
        ),
        .target(
            name: "SetupChrome",
            dependencies: [
                .target(name: "JournalMarkKit")
            ],
            path: "Sources/SetupChrome",
            resources: [
                .process("Localization"),
                .copy("Resources")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("AppKit")
            ]
        ),
        .target(
            name: "UpdateKit",
            dependencies: [
                .target(name: "SolstoneCore"),
                .target(name: "Sparkle")
            ],
            path: "Sources/UpdateKit",
            resources: [.process("Localization")],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(name: "ImportArchiveBridge"),
        .target(
            name: "SolstoneSPL",
            dependencies: [
                .target(name: "ImportArchiveBridge"),
                .product(name: "Crypto", package: "swift-crypto")
            ],
            path: "Sources/SolstoneSPL",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedLibrary("solstone_import_bridge"),
                .linkedFramework("Security"),
                .linkedFramework("Network")
            ]
        ),
        .executableTarget(
            name: "solstone",
            dependencies: [
                .target(name: "SolstoneCore"),
                .target(name: "JournalLocalAccess"),
                .target(name: "JournalMarkKit"),
                .target(name: "SetupChrome"),
                .target(name: "UpdateKit"),
                .target(name: "TileHostKit"),
                .target(name: "SolstoneSPL"),
                .target(name: "ObjCHelpers"),
                .target(name: "ImportArchiveBridge"),
                .target(name: "Sparkle"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "SolstonePhotosCore", package: "solstone-photos-swift"),
                .product(name: "SolstonePhotoKit", package: "solstone-photos-swift")
            ],
            path: "Sources/solstone",
            exclude: [
                "Info.plist",
                "entitlements.plist",
                "app.solstone.observer.watchdog.plist",
                "host-contract.provenance.json",
                "import-host-contract.provenance.json",
                "export-host-contract.provenance.json",
                "tile-host-contract.provenance.json"
            ],
            resources: [
                .process("Localization"),
                .copy("Resources")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .define("SOLSTONE_BROWSER_INTAKE_PREVIEW", .when(configuration: .debug))
            ],
            linkerSettings: [
                .linkedLibrary("solstone_import_bridge"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("SoundAnalysis"),
                .linkedFramework("Carbon"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "WatchdogKit",
            dependencies: [
                .target(name: "SolstoneCore")
            ],
            path: "Sources/WatchdogKit",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "solstone-watchdog",
            dependencies: [
                .target(name: "WatchdogKit")
            ],
            path: "Sources/solstone-watchdog",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "solstone-browser-host",
            path: "Sources/solstone-browser-host",
            exclude: ["entitlements.plist"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .define("SOLSTONE_BROWSER_INTAKE_PREVIEW", .when(configuration: .debug))
            ]
        ),
        .target(
            name: "ObjCHelpers",
            path: "Sources/ObjCHelpers",
            publicHeadersPath: "include"
        ),
        .target(
            name: "MacTestSupport",
            dependencies: [
                .target(name: "SolstoneCore")
            ],
            path: "Tests/MacTestSupport",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "TileHostKit",
            path: "Sources/TileHostKit",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("WebKit"),
                .linkedFramework("Network")
            ]
        ),
        .testTarget(
            name: "TileHostKitTests",
            dependencies: [
                .target(name: "TileHostKit")
            ],
            path: "Tests/TileHostKitTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "JournalLocalAccessTests",
            dependencies: [
                .target(name: "JournalLocalAccess"),
                .target(name: "SolstoneCore")
            ],
            path: "Tests/JournalLocalAccessTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "JournalMarkKitTests",
            dependencies: [
                .target(name: "JournalMarkKit"),
                .target(name: "MacTestSupport"),
                .target(name: "SolstoneCore")
            ],
            path: "Tests/JournalMarkKitTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "UpdateKitTests",
            dependencies: [
                .target(name: "UpdateKit"),
                .target(name: "SolstoneCore"),
                .target(name: "Sparkle")
            ],
            path: "Tests/UpdateKitTests",
            resources: [
                .copy("Fixtures")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "solstoneTests",
            dependencies: [
                .target(name: "solstone"),
                .target(name: "SolstoneCore"),
                .target(name: "JournalLocalAccess"),
                .target(name: "JournalMarkKit"),
                .target(name: "SetupChrome"),
                .target(name: "UpdateKit"),
                .target(name: "TileHostKit"),
                .target(name: "SolstoneSPL"),
                .product(name: "SolstonePhotosCore", package: "solstone-photos-swift"),
                .target(name: "MacTestSupport"),
                .target(name: "WatchdogKit")
            ],
            path: "Tests/solstoneTests",
            resources: [
                .copy("Fixtures")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .define("SOLSTONE_BROWSER_INTAKE_PREVIEW", .when(configuration: .debug))
            ]
        ),
        .testTarget(
            name: "SetupChromeTests",
            dependencies: [
                .target(name: "SetupChrome")
            ],
            path: "Tests/SetupChromeTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
    ]
)
