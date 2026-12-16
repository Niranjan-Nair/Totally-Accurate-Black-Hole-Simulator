# The Windows version

The same physics, shaders, gas simulations and settings as on macOS, drawn through Vulkan. It has everything but the desktop wallpaper.

## Build and run

Needs Windows 10 or 11 (64-bit), [Swift 6.4 for Windows](https://www.swift.org/install/windows/), and a graphics card whose driver has
Vulkan 1.3 (NVIDIA GTX 900, AMD RX 400, Intel Arc or 11th-generation graphics, or later, with an up-to-date driver). From `swift\`, in PowerShell:

    .\build.ps1         # makes the folder "Totally Accurate Black Hole Simulator", which can be copied to another PC
    swift test          # the physics tests

Start `Totally Accurate Black Hole Simulator.exe` in it. `blackhole.exe` beside it is the same program for the command line:

    .\blackhole.exe --render out.png --size 1200x700 --gargantua

The keys are the Mac's, with Ctrl for ⌘ and F11 for full screen. A `.blackhole` file can be dropped on the window. Settings are kept in
`%LOCALAPPDATA%\Black Hole`.

| Variable | Does |
|---|---|
| `BH_GPU=name` | uses the graphics card whose name contains this, where there are several |
| `BH_VALIDATE=1` | turns on Vulkan's validation layer, if its SDK is installed |
| `BH_SHOT=file.png`, `BH_FRAMES=n` | saves the whole window, panel and all, after n frames (200), then quits |

**The installer** is made by the workflow, with [Inno Setup](https://jrsoftware.org/isinfo.php) (`Installer/Windows/TABHS.iss`), and tried there
(`test.ps1`): see [releasing.md](releasing.md).

## How it is put together

    Sources/BlackHole        shared, but App/ (macOS) and Windows/ (the window, the panel, their state)
        Platform/            what drawing needs of the system, side by side for both
        Interface/           what both interfaces show: actions, presets, readouts
        Resources/Vulkan/    the shaders as SPIR-V, made from the Metal files
    Sources/MetalOnVulkan    the part of Metal the app uses, under Metal's names, over Vulkan
    Sources/GPU              Vulkan, the window (GLFW), the panel's widgets (Dear ImGui) and pictures (stb), in C++. vendor/ holds
                             those libraries' own sources
    Sources/simd             what the code uses of Apple's simd module (Windows only)

**The Metal files are the only source of the shaders.** `scripts/vulkan-shaders.py` rewrites them as [Slang](https://github.com/shader-slang/slang)
and compiles each kernel to SPIR-V. Run it after changing a shader, and commit what it makes, so that building needs no shader compiler:

    SLANGC=path/to/slangc scripts/vulkan-shaders.py

What has no like in Slang is replaced by hand in the script's `PATCHES`. One that no longer matches the Metal code stops it.

**The icon** is the Mac's, without its margin: `scripts/icons.swift` (on a Mac) saves it as `Icons/App.res`, which is linked into the program, and `Icons/App.ico`,
the installer's.

**A setting added to the Mac's inspector** (`App/Inspector.swift`) has to be added to `Windows/Panel.swift` too.

**On a Mac**, `BH_VULKAN=1 swift build -c release --scratch-path .build-vulkan` builds the Windows version's renderer and window, which run
on [MoltenVK](https://github.com/KhronosGroup/MoltenVK) (`BH_VULKAN_LIB=path/to/libMoltenVK.dylib`). Stills made with it can be compared with Metal's.

## What differs

- The fine turbulence's field is made with the app's own FFT rather than Accelerate's, so it can differ in its last bit.
- Stills are scaled down by averaging the pixels each covers (`--ss`), not with Core Graphics' filter.
- The smaller levels of the volumes (the noise, the gas map) are averaged by the app (`Vulkan/volume.slang`, `replaceVolume`), not by
  scaling the image: MoltenVK takes one slice for the whole depth there.
- GPU drivers round differently: pictures aren't the same byte for byte from one card to another.
