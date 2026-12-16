// swift-tools-version:6.0
// Totally Accurate Black Hole Simulator: a Kerr–Newman black hole simulator for macOS (see ../README.md). KerrPhysics is the physics library; BlackHole is the
// app, the wallpaper and the command line.
import PackageDescription

let package = Package(
    name: "BlackHole",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "BlackHole", targets: ["BlackHole"])],
    targets: [
        // Everything that is plain physics: no Metal, no AppKit.
        .target(name: "KerrPhysics", path: "Sources/KerrPhysics",
                swiftSettings: [.unsafeFlags(["-Ounchecked"], .when(configuration: .release))]),
        .executableTarget(name: "BlackHole", dependencies: ["KerrPhysics"], path: "Sources/BlackHole",
                          resources: [.copy("Resources/Shaders"), .copy("Resources/Gas3D"), .copy("Resources/GasGR"), .copy("Resources/stars.bin"), .copy("Resources/milkyway.jpg")]),
        .testTarget(name: "KerrPhysicsTests", dependencies: ["KerrPhysics"], path: "Tests/KerrPhysicsTests"),
    ],
    swiftLanguageModes: [.v5]
)
