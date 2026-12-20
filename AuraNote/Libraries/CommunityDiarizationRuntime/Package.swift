// swift-tools-version: 6.2
import PackageDescription

// XcodeGen 2.45 does not preserve Swift package traits in generated projects.
// Declare the dependency here so regeneration keeps the app free of TTS assets and binaries.
let package = Package(
    name: "CommunityDiarizationRuntime",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "CommunityDiarizationRuntime", targets: ["CommunityDiarizationRuntime"])],
    dependencies: [
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git",
            revision: "4f2da071b5c4d2fd948676163fb55a4a78e5de3c",
            traits: ["Diarizer"]
        )
    ],
    targets: [
        .target(name: "CommunityDiarizationRuntime", dependencies: [
            .product(name: "FluidAudio", package: "FluidAudio")
        ])
    ]
)
