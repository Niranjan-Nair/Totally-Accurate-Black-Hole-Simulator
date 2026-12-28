# Architecture

The package has two modules and one test target (and, on Windows, three more modules that stand in for what macOS has:
[windows.md](windows.md)):

- **KerrPhysics** (`Sources/KerrPhysics`): the physics, as plain Swift in double precision. No Metal, no AppKit, no global state.
  Everything here is a pure function of its arguments and is unit tested (`Tests/KerrPhysicsTests`). Compiled with `-Ounchecked`
  in release builds, so array bounds must be checked explicitly.
- **BlackHole** (`Sources/BlackHole`): the app, the wallpaper and the command line. It decides what to show, keeps the GPU busy, and
  calls KerrPhysics for anything physical that isn't per pixel.

## BlackHole, folder by folder

| Folder | What it holds | Depends on |
|---|---|---|
| `Settings/` | `Settings` (the hole, disc and picture), presets, `Preferences` and what is saved on disk, `.blackhole` files, fixed `Tuning` | KerrPhysics |
| `Simulation/` | spacetime on the CPU (`Spacetime.swift`), the camera's `Flight`, the `Disc`'s temperature tables, the apple and how tides tear it, the 3-D gas | Settings |
| `Rendering/` | `Renderer` (GPU stages), `RayCache`, `FlowGrid` (the 2-D gas), `Viewport` (the live picture), noise fields | Simulation, Settings |
| `Resources/Shaders/` | the Metal code, in fifteen files joined in name order | |
| `Resources/Gas3D/` | the 3-D gas models' Metal code, each compiled on its own | |
| `Resources/GasGR/` | the radio view's simulated gas (GRMHD): its Metal code, and a flow already running for each of seven spins (`states/SPIN.bhgas`, some 2 MB each) | |
| `Platform/` | what drawing needs of the system, for Metal and for Vulkan side by side: the GPU, shader libraries, picture files, the `Canvas` the live picture is drawn on | |
| `Interface/` | what both apps show: the actions, the presets' menu, the readouts | everything above |
| `App/` | macOS: the window, toolbar, inspector, desktop still and the wallpaper app | everything above |
| `Windows/` | Windows: the window, the panel and their state | all but `App/` |
| `Resources/Vulkan/` | the shaders for Windows, compiled from the Metal files by `scripts/vulkan-shaders.py` | |
| `CommandLine/` | stills, reports and measurements | everything above |
| `main.swift` | reads the command line, then runs a report, a still, the app or the wallpaper | |

`settings` and `preferences` (in `Settings/Saved.swift`) are the values in effect while the program runs; only the main thread
touches them. Changing them goes through `Renderer.apply`, which compiles new shader constants if it has to.

## How a frame is made

The renderer splits the work by how often it has to be done:

1. **Settings change** (`Renderer.apply`): the disc's tables and the shader constants (spin, charge, radii, …) are worked out on the
   CPU and compiled into the kernels as Metal function constants, so the GPU code is specialised to the hole being shown.
2. **Every frame, the gas**: the 2-D flow is stepped (`FlowGrid.step`, `01-flow.metal`); then `Renderer.bake` makes the gas map from
   it and from the turbulence noise (`02-disc.metal`: `bakeRings`, `bakeSwell`, `bakeGas`), and the corona's light reaching the gas (`05-corona.metal`: `bakeLight`).
3. **When the camera moves, the rays** (`Renderer.trace`, `08-trace.metal`): each pixel's ray is followed back from the camera along
   its geodesic (`03-rays.metal`). Where it crosses the gas, its path is kept as cubic pieces in the `RayCache` (`07-ray-paths.metal`); the light from
   beyond the gas is kept with it. While the camera moves, `Viewport` traces at whatever resolution fits the GPU budget; when it
   stops, a full-resolution set is traced a strip at a time.
4. **Every frame, the light** (`Renderer.shade`): the kept paths are marched through the gas as it is now (radiative transfer in a
   grey atmosphere), the sky is put behind them (`09-sky.metal`), and the picture is finished: exposure, glare and the film look
   (`10-picture.metal`, `12-film.metal`), then scaled to the window.

In the radio view, rays are traced by `traceHot` instead, which integrates the hot flow's synchrotron emission and polarisation
along each ray (`04-hot-flow.metal`). With `hotSim` the flow is simulated: `RadioGas` steps `GRMHD` a little each frame and shows the moment between its last two
whole steps, and `traceGas` (`08-trace-gas.metal`) follows the light's full Stokes parameters through it; the thin disc's gas then stands still. A telescope's beam can then blur it (`11-beam.metal`). Apples (`11-apple.metal`) are drawn into the pixels whose beams they may cross.

## Where to change what

- A setting: add it to `Settings` with a default and a comment giving its units; `sane` keeps it within range; the inspector's row
  is in `App/Inspector.swift`. Saved files and `.blackhole` files pick it up by name.
- Physics that isn't per pixel: KerrPhysics, with a test against a published value or an exact solution.
- Physics per pixel: the shader file for that stage; if a formula also exists in KerrPhysics, the two must agree (see
  `ShaderPortTests` and `ComptonizationTests.testHotFlowIsTheShaders`).
- `Uniforms` (Swift) and `struct Uniforms` (`00-common.metal`) must keep the same layout.
- A measurement or check: a `--flag` in `CommandLine/Still.swift` or `Reports.swift`, listed in [command-line.md](command-line.md).

## Conventions

- Lengths and times are in units of the hole's mass M (G = c = 1) unless a name or comment says otherwise.
- Physics names follow the papers they come from: `r`, `a` (spin), `q` (charge), `RH` (horizon), `RIN` (inner edge), `Σ`, `β`.
  Upper-case names in `Disc` and in the shaders' constants are the same quantities on both sides of the CPU/GPU boundary.
- Every model cites its source next to the code.
- Settings files are JSON keyed by property name: renaming a stored property of `Settings`, `Preferences` or `Saved` breaks
  everyone's saved settings and `.blackhole` files.
