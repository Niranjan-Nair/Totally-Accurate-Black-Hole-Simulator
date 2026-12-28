<div align="center">

<img src="swift/docs/images/icon.png" width="128" alt="The app's icon">

# Totally Accurate Black Hole Simulator

**Fly around, fall into, or drop an apple into a physically accurate black hole, ray traced in real time.**

[![Latest release](https://img.shields.io/github/v/release/Niranjan-Nair/Totally-Accurate-Black-Hole-Simulator?label=release&color=e8703a)](https://github.com/Niranjan-Nair/Totally-Accurate-Black-Hole-Simulator/releases/latest)
[![Platforms](https://img.shields.io/badge/platforms-macOS%20%7C%20Windows%20(preview)-555)](#install)
[![MIT License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

[**Download**](https://github.com/Niranjan-Nair/Totally-Accurate-Black-Hole-Simulator/releases/latest) · [What it shows](#what-it-shows) · [Using the app](#using-the-app) · [Build from source](#build-from-source) · [The physics](swift/docs/physics.md)

<img src="swift/docs/images/hero.jpg" alt="Close above the glowing, turbulent accretion disc, with its far side bent up over the black hole's shadow and a thin ring of light inside the arch">

</div>

It shows a spinning, possibly charged (Kerr–Newman) black hole with its accretion disc, jets and the real night sky behind it, and works
out what you would see and feel from anywhere around it. On the Mac, the same picture can run as a live desktop wallpaper.

The physics comes first. Light follows exact null geodesics; the disc's temperature, the gas supply's effect on the flow, the jets'
power, the corona's X-rays and the radio view of M87* and Sgr A* all come from published models, each checked against its source in
the tests. Where something is approximated or left out, the code says so.

| Gargantua, from *Interstellar* | A quasar and its jet |
|:---:|:---:|
| <img src="swift/docs/images/gargantua.jpg" alt="Gargantua: a thin disc, brighter on the side that turns towards the viewer"> | <img src="swift/docs/images/quasar.jpg" alt="A quasar: a thick, blue-white disc with a narrow jet rising from its middle"> |
| **M87\* at 230 GHz, its gas simulated** | **The same, as the Event Horizon Telescope sees it** |
| <img src="swift/docs/images/m87-radio.jpg" alt="M87* in radio light: a ring of turbulent, glowing gas around the black hole's dark shadow"> | <img src="swift/docs/images/m87-eht.jpg" alt="The same through the EHT's 20 µas beam: a blurred orange crescent, brighter on one side, around a dark centre"> |

<p align="center"><sub>All the pictures are rendered by the simulator and not retouched. M87*'s is its radio view: the hot gas simulated
in general relativity (GRMHD), with the hole's measured mass and tilt, then blurred to the EHT's 20 µas beam.</sub></p>

## Install

Download the installer from the [latest release](https://github.com/Niranjan-Nair/Totally-Accurate-Black-Hole-Simulator/releases/latest).

**Mac** (Apple silicon, macOS 15 or later)

1. Open `TABHS-Installer-macOS.dmg`, then **TABHS Installer** in it.
2. The first time, macOS stops it, as it isn't notarised by Apple: go to System Settings > Privacy & Security, choose **Open Anyway**, and
   open it again.
3. Choose whether you want the live wallpaper too, and click **Install**. The wallpaper is turned on from the simulator.

**Windows** (preview; 64-bit Windows 10 or 11, a graphics card with an up-to-date Vulkan 1.3 driver)

1. Run `TABHS-Installer-Windows.exe`. If Windows warns about it, as it isn't signed, choose **More info**, then **Run anyway**.
2. Follow the steps. The live wallpaper is only on the Mac. To remove the app, go to Settings > Apps.

**To update**, click **Update** when the app says that there is a newer version, or run the installer again. Your settings stay. The app
asks GitHub once a day for the latest version's number, which can be turned off under Render > Updates, and installs nothing unasked.
[`swift/docs/releasing.md`](swift/docs/releasing.md) says how releases are made.

## What it shows

- **Spacetime**: Kerr–Newman geodesics in Kerr–Schild coordinates (RK4 on the GPU), checked against the exact critical curve;
  light-travel delays, aberration and the Doppler and gravitational shifts of every colour.
- **The disc**: Novikov–Thorne temperatures with a torque at the inner edge, plunging gas, returning radiation and colour correction;
  a turbulent, magnetised gas flow simulated on the GPU (2-D MHD), with an optional 3-D MHD simulation of the inner disc.
- **What the gas supply makes of it**: thin disc, hot flow or both, its luminosity, thickness and winds; jets from the spin and the
  magnetic flux (Blandford–Znajek); the corona's spectrum and its flicker.
- **The radio view**: the hot flow at 230 GHz with polarisation and Faraday rotation, its gas from formulas or simulated live (3-D GRMHD), for
  comparison with the Event Horizon Telescope.
- **The sky**: 112,787 stars from the HYG catalogue and a Milky Way panorama, lensed and shifted.
- **The viewer**: free flight near light speed, free fall through the horizon, a slingshot round the hole; time dilation and tides.
- **Presets**: M87*, Sgr A*, Cyg X-1, GRS 1915+105, Gaia BH3, 3C 273 and J0529−4351 as measured; a template quasar; Interstellar's Gargantua.

## Using the app

| Key | Does |
|---|---|
| W A S D, arrows, drag | fly, look around (Shift: faster) |
| Space | pause the disc |
| F | fall in |
| G | slingshot round the hole |
| Q | drop an apple from where you are |
| R | reset the view |
| I, H, ? | show the inspector, the readout, the list of shortcuts |
| ⌘O, ⌘E (Windows: Ctrl) | open or export a black hole (`.blackhole` file) |

Every setting is in the inspector beside the picture. Views can be saved as wallpapers and shown behind the desktop icons by
TABHS Wallpaper, which pauses on battery and while the app is in use.

## Build from source

Needs macOS 15 and Xcode (or its command line tools). From `swift/`:

    ./build.sh          # builds "Totally Accurate Black Hole Simulator.app" and "TABHS Wallpaper.app" in swift/
    swift test          # the physics tests
    open "Totally Accurate Black Hole Simulator.app"

On Windows, `.\build.ps1` makes the app: see [`swift/docs/windows.md`](swift/docs/windows.md) for what it needs.

## Stills and measurements from the command line

    .build/release/BlackHole --render out.png --size 1200x700 --gargantua
    .build/release/BlackHole --render out.png --preset "M87*" --flux --polstats
    .build/release/BlackHole --render out.png --look '{"spin": -0.9, "charge": 0.3}' --dist 40 --tilt 0.1

`--look` takes JSON with the names in `Settings.swift`. The options, and the measurements a still can print (flux, polarisation,
spectra, the gas's statistics), are listed in [`swift/docs/command-line.md`](swift/docs/command-line.md).

## The code

    swift/
      Sources/KerrPhysics/      the physics, as a library: no Metal, no AppKit. Tested by Tests/KerrPhysicsTests
      Sources/BlackHole/
        App/                    macOS: the window, inspector, toolbar, wallpaper app
        Windows/                Windows: the window and the panel beside the picture
        Interface/              what both show: actions, presets, readouts
        CommandLine/            stills, reports and research measurements
        Rendering/              the GPU renderer, ray cache, gas flow grid, live viewport
        Platform/               what drawing needs of the system, for Metal and for Vulkan
        Resources/Shaders/      the Metal shaders, joined in name order when compiled
        Resources/Vulkan/       the same for Windows, compiled from them
        Settings/               settings, presets, saved state, .blackhole files
        Simulation/             spacetime, the camera's flight, the disc, the apple, the 3-D gas
      Sources/MetalOnVulkan, GPU, simd    Windows: Metal's names over Vulkan, the window, vectors
      docs/                     architecture, Windows, command line, file format, physics sources, research logs
      scripts/regression.sh     renders a reference set with two builds and compares them byte for byte
      scripts/icons.swift       draws the two apps' icons (Icons/)

[`swift/docs/architecture.md`](swift/docs/architecture.md) explains how a frame is made and where each part lives.
Contributors (people and coding agents) should read [`AGENTS.md`](AGENTS.md) first.

## Credits

The picture's renderer (path caching, turbulence, film look, wallpaper) comes from this project's first version; the physics library is
a Swift port of an earlier Rust simulator by the same author, with charge added throughout. Published sources for each model are cited
in the code next to where they are used, and collected in [`swift/docs/physics.md`](swift/docs/physics.md).

## License

[MIT](LICENSE). The star catalogue and the Milky Way image have their own terms: see [`THIRD-PARTY.md`](THIRD-PARTY.md).
