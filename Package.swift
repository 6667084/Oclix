// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Oclix",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "OclixCore", targets: ["OclixCore"]),
        .executable(name: "Oclix", targets: ["OclixApp"]),
        .executable(name: "oclix-cli", targets: ["OclixCLI"])
    ],
    targets: [
        .target(
            name: "OclixCore",
            path: "Sources/OclixCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("Security"),
                .linkedFramework("CFNetwork")
            ]
        ),
        .executableTarget(
            name: "OclixApp",
            dependencies: ["OclixCore"],
            path: "Sources/OclixApp",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Vision"),
                .linkedFramework("Translation"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("NaturalLanguage"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Carbon"),
                .linkedFramework("PDFKit"),
                .linkedFramework("CoreServices"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Security")
            ]
        ),
        .executableTarget(
            name: "OclixCLI",
            dependencies: ["OclixCore"],
            path: "Sources/OclixCLI",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Vision"),
                .linkedFramework("PDFKit"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .testTarget(
            name: "OclixCoreTests",
            dependencies: ["OclixCore"],
            path: "Tests/OclixCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
