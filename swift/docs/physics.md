# Physics: where each part comes from, and how it is checked

`Sources/KerrPhysics` holds the physics as a library with no Metal or AppKit in it: a Swift port of an earlier Rust simulator, with
the hole's charge added throughout. `Tests/KerrPhysicsTests` carries over the Rust tests with the same tolerances, and adds checks
for charged holes. The GPU's versions of the same formulas are in `Resources/Shaders`; `ShaderPortTests` mirrors the GPU integrator
in Float and checks the shadow's edge against the exact critical curve (within 0.02 M) and the sky against rays followed 1000×
further (worst 1.0 × 10⁻⁴ rad).

Each model cites its sources where it is implemented. An overview:

| Part | Where |
|---|---|
| Geodesics (Kerr–Newman, Kerr–Schild coordinates, RK4), the far-field sky correction past 240 M, light-travel delays, negative spin | `Kerr.swift`, `Simulation/Spacetime.swift`, `03-rays.metal`, `08-trace.metal` |
| Disc temperature: Page–Thorne with a torque at the inner edge (Agol & Krolik 2000), the plunge, returning radiation, colour correction (Done et al. 2012), observing band | `Accretion.swift`, `Returning.swift`, `Simulation/Disc.swift` |
| What the gas supply makes of the flow: thin disc or hot flow (Narayan & Yi), thickness, winds, the corona and its spectrum | `Accretion.swift`, `Wind.swift`, `Corona.swift`, `Comptonization.swift` |
| Jets from spin and magnetic flux (Blandford–Znajek), their light and polarisation | `Jet.swift`, `06-jets.metal` |
| Hot flow at 230 GHz, the jet sheath, the hotspot, polarisation (Walker–Penrose), Faraday rotation | `Synchrotron.swift`, `Polarisation.swift`, `04-hot-flow.metal` |
| The real sky: 112,787 HYG stars, the Milky Way, Doppler shift by colour temperature | `Stars.swift`, `Spectrum.swift`, `09-sky.metal` |
| The EHT presets, tides, Hawking temperature | `Sources.swift`, `Observer.swift` |
| The gas's flow: log-polar MHD (HLLC or Rusanov), orbital advection, a stand-in for the MRI dynamo | `Rendering/FlowGrid.swift`, `01-flow.metal` |
| The 3-D gas of the inner disc (optional) | `Simulation/MHDDisc.swift`, `Simulation/MHD3D.swift` |
| Turbulence below the grid, cloud shadows, grey atmosphere, film look | `02-disc.metal`, `07-ray-paths.metal`, `12-film.metal` (from the upstream renderer) |

## The magnetic field

2-D ideal MHD with resistivity in the disc's plane: the vector potential A_z in the flow grid's fourth channel (no divergence by
construction), carried with the gas, with the Lorentz force J × B on the momentum. A planar field can't sustain itself (Cowling's
theorem), so small loops are injected where the stirring is, standing in for the 3-D dynamo. Checks:

- `--windtest --flowstats --evolve 50`: a weak radial field wound by the shear, against the exact |r dΩ/dr| t: within 1–2% over most
  of the disc, up to 8% low at the inner edge by 150 M (wound finer than the grid resolves).
- `--flowstats --evolve 300`: β 10–60, B_φ/B_r 2.5–4.6 (3-D MRI simulations: about 3–4), Maxwell stress positive (carries spin out).

## The apple

Q lets go of an apple from where the viewer is (`Simulation/Apple.swift`, `11-apple.metal`).

- Exact: its fall (a timelike geodesic, double precision), the axes it carries (parallel transport), and how it is seen: each ray
  meets it where it was when the light left, in its own rest frame. Its lensed images, slowing, reddening and fading at the horizon
  follow.
- Not real: its size (0.4 M at most, taken as small next to the curvature), a lamp that goes with it so that its dark side shows, and
  that nothing heats or slows it. It casts no shadow on the disc and doesn't disturb it.
- Tides tear it apart (`KerrPhysics/Breakup.swift`, `Simulation/AppleStrain.swift`) where they outdo the flesh of a real apple: 8 cm
  across, 850 kg/m³, 0.13 MPa (fresh Braeburns: Tu & De Baerdemaeker 1996). That is ½ρλL² = strength, λ the tidal tensor's strongest
  pull: some 240 km from a hole of ten Suns; beyond some 230 Suns, not before the horizon. The pieces break in turn, each half as big
  at four times the tide, five times over (32,768 pieces). Their drift is geodesic deviation from rest, tested against the exact
  radial fall.
- The torn apple is the real, tiny one magnified. Left out: at the size drawn, the stream would bend along its orbit; pieces don't
  push on each other or turn; small ones are no stronger than large. It is never drawn longer than r/2 each way: past that the
  magnification falls. One that breaks doesn't tumble (its whole fall takes under a second).
- Only the pixels it may be seen in are traced again, found by following each 8 × 8 tile's beam of light.
- Checks: `--apple M[,M…]`, `--applefrom dist,tilt,φ`, `--alltiles` (every pixel searched: the same picture). With no spin, it takes
  98.66 M of its own time from 20.1 M to the horizon (98.67 exactly, for a fall from rest).

## Not done yet

- The flow's velocities don't yet move the clouds' Doppler shift; only its density is used.
- Telescope beam blur for the EHT view, and a ring-fit readout (`Sources.fitRing` is ported but not shown).
- The polarisation ticks' orientation is checked against the Rust maths, not against a published image.
