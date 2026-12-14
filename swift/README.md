# Black Hole (Swift)

Your simulator's physics merged with the picture of
[totally-accurate-black-hole-simulator](https://github.com/Niranjan-Nair/totally-accurate-black-hole-simulator).
That project has **no licence**: keep this build private unless its author gives permission.

    ./build.sh        # → Black Hole.app, Black Hole Wallpaper.app
    swift test        # 102 physics tests
    .build/release/BlackHole --render out.png --size 1200x700 [--dist M --tilt rad --evolve M --look '{"spin": 0.9}']

## Where things come from

| Part | Source |
|---|---|
| Ray tracer (Kerr–Newman, RK4), path pieces re-lit every frame, footprint blurring, bisected cuts, turbulence below the grid, cloud shadows, grey atmosphere, film look, slingshot, wallpaper | upstream app |
| Far-field sky correction (escape at 240 M), light-travel delay, negative spin | yours (`farField`, `T` along rays) |
| Fluid simulation (log-polar Euler, MUSCL/Rusanov) under the clouds | yours (`stepFlow`, `FlowGrid`) |
| Disc temperature: torque at the edge, plunge, returning radiation, colour correction, observing band | yours (`Disc`, KerrPhysics) |
| Real sky: 112,787 HYG stars as points, Milky Way panorama, Doppler shift by colour temperature | yours (`sky`, `Stars`) |
| Magnetic field in the fluid (vector potential, induction, Lorentz force, a dynamo source), field lines, field-driven polarisation | new (`stepFlow`, `fieldAt`) |
| Hot flow at 230 GHz, jet sheath, hotspot, polarisation (Walker–Penrose), afmhot colours | yours (`traceHot`, `hot`) |
| EHT presets, tides, Hawking temperature | yours (`Sources`, `Observer`, HUD) |

`Sources/KerrPhysics` is the Rust crate's physics in Swift, with charge added throughout. `Tests/KerrPhysicsTests` holds
the Rust tests (same tolerances) and new charged-hole checks. `ShaderPortTests` mirrors the GPU integrator in Float and
checks the shadow edges against the exact critical curve (within 0.02 M) and the sky against rays followed 1000× further
(worst 1.0 × 10⁻⁴ rad).

## The magnetic field
2-D ideal MHD with resistivity in the disc's plane: A_z in the flow grid's fourth channel (no divergence by construction), carried
with the gas, with the Lorentz force J × B on the momentum. A planar field can't sustain itself (Cowling), so small loops are injected
where the stirring is, standing in for the 3-D dynamo. Checks:
- `--windtest --flowstats --evolve 50`: a weak radial field wound by the shear, against the exact |r dΩ/dr| t: within 1–2% over most
  of the disc, up to 8% low at the inner edge by 150 M (wound finer than the grid resolves).
- `--flowstats --evolve 300`: β 10–60, B_φ/B_r 2.5–4.6 (3-D MRI simulations: about 3–4), Maxwell stress positive (carries spin out).

## The window
- `Chrome.swift`: the toolbar, menus, readout (H) and shortcut list (?). Actions are listed once, in `Action`, for the toolbar, the menu and the keys.
- `Panel.swift`: the inspector (I), beside the picture. One subject a part: Hole, Disc, Gas, Camera (with movement), Render, Wallpaper. What follows
  from the settings (horizon, luminosity, frame rate, …) is shown under them, not over the picture. A value can be clicked and typed;
  double-clicking a name brings back its default.
- With the readout hidden nothing is drawn over the picture, but for how to return at the end of a fall.

## .blackhole files
File → Open and Export (`HoleFile.swift`). One black hole, its disc, and how and from where it is seen, in about 700 bytes of CBOR (RFC 8949, the
binary counterpart of JSON; `CBOR.swift`), so any CBOR library reads them. Numbers are kept exactly, each in the fewest bytes that hold it.
- The file: the CBOR tag 55799 (bytes D9 D9 F7), then a map: `format` "blackhole", `version` 1, `name`, `parameters` and, if there is one, `view`.
- `parameters`: by their names in `Settings.swift`, where their units are (`mass` in Suns, `spin` a/M, `charge` Q/M, `light` in Eddington
  luminosities, `supply` in Suns a year, `edge` in M, …). Those left out are at their defaults; unknown ones are ignored.
- `view`: `position` [x, y, z] in M, z along the spin; `yaw` and `pitch` in radians.
- Files are checked as they are read, and values beyond what the app can take are brought within it.
- From the command line: `--open FILE` (with `--render`), `--export FILE` (what `--look`, `--gargantua`, `--wall NAME`, … set up).

## The apple
Q (or the panel's button) lets go of an apple from where the viewer is (`Apple.swift`; "the apple" in `Shaders.metal`).
- Exact: its fall (a timelike geodesic, double precision), the axes it carries (parallel transport), and how it is seen: each ray meets it
  where it was when the light left, in its own rest frame. Its lensed images, slowing, reddening and fading at the horizon follow.
- Not real: its size (0.4 M at most; taken as small next to the curvature, which is roughest right at the hole), a lamp that goes with it so that
  its dark side shows, and that nothing heats, tears or slows it. It casts no shadow on the disc and doesn't disturb it.
- Only the pixels it may be seen in are traced again, found by following each 8 × 8 tile's beam of light. No cost with no apple.
- Checks: `--apple M[,M…]` (a still, M after letting go), `--applefrom dist,tilt,φ`, `--alltiles` (every pixel searched: the same picture, 8 views).
  With no spin, it takes 98.66 M of its own time from 20.1 M to the horizon (98.67 exactly, for a fall from rest).

## Not done yet
- The flow's velocities don't yet move the clouds' Doppler shift; only its density is used.
- Telescope beam blur for the EHT view, and the ring-fit readout (`Sources.fitRing` is ported but not shown).
- Polarisation tick orientation is checked against the Rust maths, not against a published image.
- `reference/upstream-app` is an untouched copy of upstream. `work/` holds the porting agents' scratch packages (1.4 GB of build files) and can be deleted.
