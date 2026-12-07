// swift-tools-version:6.0
// The Kerr simulator (physics from the Rust project in ../src) inside the Swift/Metal app of
// github.com/Niranjan-Nair/totally-accurate-black-hole-simulator (its picture: turbulent gas, ray cache, film look, wallpaper).
import PackageDescription

let package = Package(
    name: "BlackHole",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "BlackHole", targets: ["BlackHole"])],
    targets: [
        // Everything that is plain physics: no Metal, no AppKit. Ported from ../src/*.rs, with the hole's charge added.
        .target(name: "KerrPhysics", path: "Sources/KerrPhysics",
                swiftSettings: [.unsafeFlags(["-Ounchecked"], .when(configuration: .release))]),
        .executableTarget(name: "BlackHole", dependencies: ["KerrPhysics"], path: "Sources/BlackHole",
                          resources: [.copy("Resources/Shaders.metal"), .copy("Resources/stars.bin"), .copy("Resources/milkyway.jpg")]),
        .testTarget(name: "KerrPhysicsTests", dependencies: ["KerrPhysics"], path: "Tests/KerrPhysicsTests"),
    ],
    swiftLanguageModes: [.v5]
)
