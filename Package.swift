// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Tini",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Tini", targets: ["Yanki"])],
    dependencies: [.package(url: "https://github.com/jpsim/Yams.git", exact: "6.4.1"),
                   .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", exact: "1.2.0")],
    targets: [
        .target(name: "YankiCore", dependencies: [.product(name: "Yams", package: "Yams")]),
        .executableTarget(name: "Yanki", dependencies: ["YankiCore", .product(name: "WhisperKit", package: "argmax-oss-swift")], exclude: ["CameraMirror.swift", "WallpaperGallery.swift", "SystemContext.swift", "SystemContextView.swift"]),
        .testTarget(name: "YankiCoreTests", dependencies: ["YankiCore"]),
        .testTarget(name: "YankiTests", dependencies: ["Yanki", "YankiCore"])
    ]
)
