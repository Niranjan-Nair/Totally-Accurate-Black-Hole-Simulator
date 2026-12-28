// swift-tools-version:6.0
// Totally Accurate Black Hole Simulator: a Kerr–Newman black hole simulator for macOS and Windows (see ../README.md). KerrPhysics is the
// physics library; BlackHole is the app, the wallpaper (macOS) and the command line.
import Foundation
import PackageDescription

// The GPU is driven through Metal on macOS and through Vulkan on Windows. BH_VULKAN=1 builds the Windows version on a Mac, to compare
// the two (docs/windows.md)
#if os(Windows)
let windows = true, vulkan = true
#else
let windows = false, vulkan = ProcessInfo.processInfo.environment["BH_VULKAN"] != nil
#endif

// Apple's simd module is part of macOS. Elsewhere Sources/simd has what the code uses of it
let simd: [Target.Dependency] = windows ? ["simd"] : []
let resources: [Resource] = (vulkan ? [.copy("Resources/Vulkan")] : [.copy("Resources/Shaders"), .copy("Resources/Gas3D")]) + [.copy("Resources/GasGR")]   // (GasGR: its states for both, its Metal code for macOS)
let others = vulkan ? ["App", "Resources/Shaders", "Resources/Gas3D"] : ["Windows", "Resources/Vulkan"]   // (the other system's)

var targets: [Target] = [
    // Everything that is plain physics: no GPU, no window.
    .target(name: "KerrPhysics", dependencies: simd, path: "Sources/KerrPhysics",
            swiftSettings: [.unsafeFlags(["-Ounchecked"], .when(configuration: .release))]),
    .executableTarget(name: "BlackHole", dependencies: ["KerrPhysics"] + simd + (vulkan ? ["MetalOnVulkan", "GPU"] : []), path: "Sources/BlackHole", exclude: others,
                      resources: resources + [.copy("Resources/stars.bin"), .copy("Resources/milkyway.jpg")], swiftSettings: vulkan ? [.define("VULKAN")] : [],
                      linkerSettings: windows ? [.unsafeFlags(["\(Context.packageDirectory)/Icons/App.res"])] : []),   // (the icon, from scripts/icons.swift)
    .testTarget(name: "KerrPhysicsTests", dependencies: ["KerrPhysics"] + simd, path: "Tests/KerrPhysicsTests"),
]

if windows { targets.append(.target(name: "simd", path: "Sources/simd", swiftSettings: [.unsafeFlags(["-Ounchecked"], .when(configuration: .release))])) }

if vulkan {
    targets += [
        // Metal's names over it, so that the renderer is the same code on both
        .target(name: "MetalOnVulkan", dependencies: ["GPU"], path: "Sources/MetalOnVulkan"),
        // Vulkan, the window (GLFW) and the panel's widgets (Dear ImGui), in C++
        .target(name: "GPU", path: "Sources/GPU",
                exclude: ["vendor/imgui/LICENSE.txt", "vendor/glfw/LICENSE.md", "vendor/stb/LICENSE", "vendor/vma/LICENSE.txt",
                          "vendor/vulkan/LICENSE.md", "vendor/vulkan/Apache-2.0.txt", "vendor/vulkan/MIT.txt"],
                cSettings: [.define(windows ? "_GLFW_WIN32" : "_GLFW_COCOA"), .define("_CRT_SECURE_NO_WARNINGS"), .headerSearchPath("vendor"), .headerSearchPath("vendor/glfw/include"),
                            .unsafeFlags(windows ? ["-w"] : ["-w", "-fno-objc-arc"])],
                // (Visual Studio 2026's C++ library asks for a newer Clang than the one Swift 6.4 has, unless told not to)
                cxxSettings: [.define("IMGUI_IMPL_VULKAN_NO_PROTOTYPES"), .define("_CRT_SECURE_NO_WARNINGS"), .define("_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH"),
                              .headerSearchPath("vendor"), .headerSearchPath("vendor/glfw/include"),
                              .headerSearchPath("vendor/imgui"), .headerSearchPath("vendor/vma"), .headerSearchPath("vendor/stb"), .unsafeFlags(["-Wno-nullability-completeness"])],
                linkerSettings: windows ? ["user32", "gdi32", "shell32", "comdlg32", "dwmapi", "winmm", "ole32", "imm32"].map { .linkedLibrary($0) }
                    : ["Cocoa", "IOKit", "QuartzCore"].map { .linkedFramework($0) }),
    ]
}

let package = Package(
    name: "BlackHole",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "BlackHole", targets: ["BlackHole"])],
    targets: targets,
    swiftLanguageModes: [.v5],
    cxxLanguageStandard: .cxx17
)
