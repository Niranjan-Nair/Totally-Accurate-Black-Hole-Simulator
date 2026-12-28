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
| The same flow simulated (GRMHD), optional: its solver, the torus it starts from, how its states are packed, the light's full Stokes transfer | `Simulation/GRMHD.swift`, `Simulation/RadioGas.swift`, `GasGR/grmhd.metal`, `08-trace-gas.metal`, `Torus.swift`, `Packing.swift`, `StokesTransfer.swift` |
| The real sky: 112,787 HYG stars, the Milky Way, Doppler shift by colour temperature | `Stars.swift`, `Spectrum.swift`, `09-sky.metal` |
| The EHT presets, tides, Hawking temperature | `Sources.swift`, `Observer.swift` |
| The gas's flow: log-polar MHD (HLLC or Rusanov), orbital advection, a stand-in for the MRI dynamo | `Rendering/FlowGrid.swift`, `01-flow.metal` |
| The 3-D gas of the inner disc (optional) | `Simulation/MHDDisc.swift`, `Simulation/MHD3D.swift` |
| Turbulence below the grid, cloud shadows, grey atmosphere, film look | `02-disc.metal`, `07-ray-paths.metal`, `12-film.metal` (from the upstream renderer) |
| The disc's surface up close: clumps, and eddies finer than the gas map (Blaes, Hirose & Krolik 2007; Hirose, Krolik & Stone 2006) | `07-ray-paths.metal` |

## The magnetic field

2-D ideal MHD with resistivity in the disc's plane: the vector potential A_z in the flow grid's fourth channel (no divergence by
construction), carried with the gas, with the Lorentz force J × B on the momentum. A planar field can't sustain itself (Cowling's
theorem), so small loops are injected where the stirring is, standing in for the 3-D dynamo. Checks:

- `--windtest --flowstats --evolve 50`: a weak radial field wound by the shear, against the exact |r dΩ/dr| t: within 1–2% over most
  of the disc, up to 8% low at the inner edge by 150 M (wound finer than the grid resolves).
- `--flowstats --evolve 300`: β 10–60, B_φ/B_r 2.5–4.6 (3-D MRI simulations: about 3–4), Maxwell stress positive (carries spin out).

## The gas's own motions

The flow's gas doesn't only bunch up: it runs faster or slower than its ring's mean orbit, and in or out. Both change the light's
shift g = 1/(−p·u) (`bakeSwell` in `02-disc.metal`, `node` in `07-ray-paths.metal`), by fractions of the orbit's speed of 0.2–3%, held down to the
disc's own sound speed where the grid's is higher.

- `testFlowShiftMatchesExactDoppler`: the shader's formulas against the exact p·u in Boyer–Lindquist coordinates, for spins of both
  signs and a charged hole, with motions up to 10% of the orbit's: within 5 × 10⁻⁷ where the shift changes by up to 39%. Its sign with them: light leaving
  outwards is bluer from gas that moves outwards.

## The radio view, as a telescope sees it

Camera → Observe In → Radio: "Telescope beam" spreads Stokes I, Q and U, each by a round Gaussian beam (`11-beam.metal`), and the ticks are drawn from the
spread Q and U, so that directions that differ within a beam cancel as they do in the EHT's pictures. Off (0) unless asked for.

- The beam: `--beamcheck` compares it with the same Gaussian summed over every pixel, at 200 places: within 0.12% of the peak, from
  beams of a few pixels to hundreds. The finished picture against a separate program's blur of the sharp one: 0.2–0.3% (rms), about what its 8 bits can show.
- The ring, in the readout too: a crescent fitted to the blurred picture as the EHT fits its data ([below](#against-the-ehts-pictures)), which gives the diameter
  with the blur undone, the width, how bright the middle is, lopsidedness and the brightest side. Through 20 µas, the middle of 21 moments with the gas simulated:
  M87* 38.2 µas (EHT: 42 ± 3), Sgr A* 53.1 (51.8 ± 2.3); of 12 by the formulas, 50.4 and 54.4. None is fitted through a beam wider than the hole's shadow.
- Left out: the real telescope sees only some of the picture's spatial frequencies, adds noise, and its pictures are reconstructions;
  Sgr A*'s are also blurred by the gas between it and us.

The ticks' directions are checked against a published picture: the ring of gas of
[Narayan et al. 2021](https://arxiv.org/abs/2105.01804), figures 4 and 5 (6 M from a hole with no spin, seen 20° from its axis, at 0.3 c), read off the paper's
vector files: 400 ticks, eight arrangements of velocity and field.

- `testTicksMatchNarayanEtAl2021`: each tick followed back to the gas, and its direction worked out as the renderer does: within 0.09°,
  and the gas within 0.005 M of the ring.
- `--ringcheck` ([command-line.md](command-line.md)): the GPU's own ticks, from the finished radio view of a thin ring on circular orbits (0.5 c),
  against that paper's equations: 0.1–0.2° off on average and 0.9° at most at 20°, for three fields. At 60° it is 0.3–0.8° on average but up to 6° at the
  ring's sides. There the light runs lengthwise through the test's gas, which is some 0.3 M thick either way where the paper's has no thickness, and the
  exact direction turns by as much along the way; the paper's approximate bending adds 1.4° at most. One pixel of the 72, with one of the fields, is 23° off:
  there the ring's second image shows through the first.

## The radio view's gas, simulated

Hot Flow → Simulated replaces the formulas' smooth flow with general-relativistic magnetohydrodynamics, worked out while it is shown.

- The equations: ideal GRMHD in ingoing Kerr–Schild coordinates, finite volumes (Gammie, McKinney & Tóth 2003), HLLE fluxes, parabolic
  reconstruction, constrained transport upwinded by the gas (Gardiner & Stone 2005's E^c), primitives recovered as in Kastaun et al. 2021. Inner shells take shorter steps than outer ones.
  128 × 64 × 64 cells out to 1000 M, in single precision: coarse next to published runs (Chael 2025: 288 × 192 × 144).
- The start: a torus (Fishbone & Moncrief 1976) with one large loop of field, run until the hole holds all the field it can (a magnetically
  arrested disc), 9,700–17,500 M. The app ships one such moment for each of seven spins. Any other spin or charge starts from the nearest and
  is marked as settling for 1000 M.
- `--grtest`: shocks of Komissarov 1999 keep their speed within 1%; waves converge at second order; infall onto a hole converges to the exact
  solution; a torus at rest stays; a field that alternates from cell to cell fades to nothing. With the field's edges a plain average (E°, which the same
  paper finds oscillates) all of it stayed, and the gas filled with a chessboard that showed as rows of dots: its heat alternated by up to 14% of its own spread, in step
  four cells on (0.5 of it); now not in step at all (`--grgrain`).
- The field on the hole, φ, over 4000 M, against the fit of [Narayan et al. 2022](https://arxiv.org/abs/2108.12380):

| Spin | −0.94 | −0.5 | 0 | 0.5 | 0.75 | 0.9 | 0.94 |
|---|---|---|---|---|---|---|---|
| here | 30.4 | 50.7 | 53.7 | 61.8 | 62.2 | 55.9 | 53.7 |
| published fit | 24.3 | 34.4 | 52.6 | 63.4 | 61.2 | 56.4 | 54.6 |

  Within 3% for spins from 0 up; 25–47% too much field for gas that orbits against the spin.
- The light: thermal synchrotron emission, absorption and Faraday rotation and conversion (Dexter 2016), followed back along each ray, where the gas isn't
  dominated by its field (σ < 1). That edge is sharp, so a stretch of ray that comes near it is gone over in up to 12 finer looks at the gas, the more the
  steeper it is there: 0.9 of 255 (rms) off steps many times finer, on a close M87* with the gas pressed into thin sheets; 2.4 with four looks, which jumped over some sheets' far faces and
  drew hatching. Electron temperatures follow the gas's β (Mościbrodzka et al. 2016). They aren't simulated themselves.

The formulas' flow is seen as it was when its light passed 6 M on its way out, the rest of the way left out: there is one moment of its field to wind back, and the orbits
would wind it into noise over the 1000 M to the camera. Its clumps are two sets in turn, neither wound up for more than 100 M. The wallpaper simulates the gas too
where the saved view does.

### Against the EHT's pictures

What is well measured is held to its measurement: Sgr A*'s mass and distance, M87*'s distance and the tilt of its jet. Sgr A*'s spin is
[Daly et al. 2024](https://arxiv.org/abs/2310.12108)'s 0.90 ± 0.06, though other methods disagree. What isn't measured was chosen by how well the polarisation fits: M87*'s spin,
and both flows' electron temperatures (R_high, R_low), out of six spins and four pairs of temperatures. The density gives the measured flux, as the EHT sets it.
The choice, and the two comparisons with other temperatures and masses below, were made on the gas as it was before its chessboard was mended. Middle of 21 moments
over 4000 M since (`--radiogas FILE --fitflux JY --polstats`):

| | M87* simulated | EHT | Sgr A* simulated | EHT |
|---|---|---|---|---|
| Spin; R_high, R_low | 0.5; 160, 10 | | 0.9; 40, 10 | |
| Ring's brightest radius, twice, µas | 37.5 | 42 ± 3 | 47.5 | 51.8 ± 2.3 |
| Crescent fitted as the EHT does: diameter, µas | 38.3 | 42 ± 3 | 53.4 | |
| … its middle over its mean, f_c | 0 | under 0.1 | 0 | |
| … its width over its diameter | 0.27 | under 0.5 | 0.38 | |
| Polarised at 20 µas | 8.4% | 5.7–10.7% | 25.5% | 24–28% |
| Polarised overall | 2.8% | 1–3.7% | 5.2% | 2–7.3% |
| \|β₂\| | 0.06 | 0.04–0.07 | 0.17 | 0.14–0.24 |
| arg β₂ (average) | 115° | 129–163° | 77° | 85–168° |

Single moments range widely: M87* at 20 µas from 3 to 20%. The angles are 14° and 8° short; with the field the other way round, 58° and 54°.

- This is a fit, not a prediction: electrons this cold aren't what simulations of their heating give (T_i/T_e 3 to 5: [Chael 2025](https://arxiv.org/abs/2501.12448),
  [Salas et al. 2025](https://arxiv.org/abs/2411.09556)). With those, and both spins at 0.9, the light here comes out 29% polarised at 20 µas for M87* and 41% for Sgr A*;
  Chael's own pictures of M87* have about 30%.
- M87*'s mass. The EHT's ring gives 6.5 × 10⁹ Suns (2019) and 6.16 (+0.71 −0.57) over two years (2025), used here; its stars 6.1 (+1.1 −0.6; Gebhardt et al. 2011)
  or 5.38 ± 0.26 ([Liepold et al. 2026](https://arxiv.org/abs/2611.05486)). At 5.38 none of the flows tried makes a ring wider than 33.5 µas.
- The crescent (`KerrPhysics/Crescent.swift`, after EHT 2019 Paper VI §5.1) is fitted to the picture through a 20 µas beam; the EHT fitted the telescope's
  data. The middle stays black with none to three extra blobs of light (at most 0.12 in any moment), and is black in the sharp picture (within 8 µas of the centre, under 0.05 of the
  ring). Nothing in front of the hole lights it, partly because gas its field dominates (σ > 1), the funnel over the poles, is left out, as the EHT's own simulations do.
  `testDarkMiddleIsFoundThroughTheBeam`, `testFloorIsRecovered`: a black middle found under 0.06; light in it a fifth over, as the EHT's definition has it.
- The middle of the *blurred* picture, 0.61 of M87*'s ring, isn't to be compared with the EHT's 0.1: the beam alone fills a black hole in a thin ring of 37.5 µas to
  0.47, of 42 to 0.29.
- M87*'s ring varies from 34 to 43 µas between moments, where the EHT's later pictures give a steady 43.9 ± 0.6 ([2025](https://arxiv.org/abs/2509.24593)).

Not simulated: the electrons' own heating and cooling, electrons out of thermal equilibrium, radiation's push, a disc tilted to the spin.

## The disc's surface up close

What an opaque disc looks like from near by is set at its photosphere, which no simulation of a whole disc resolves. `surface`, `rough`
and `eddy` (`07-ray-paths.metal`) take its statistics from simulations of small pieces of discs, with radiation:

- Clumps. ln ρ varies by 0.9 (rms) at the photosphere and 0.55 where the light is made, several optical depths in, against a few per
  cent in the disc's body: [Blaes, Hirose & Krolik 2007](https://arxiv.org/abs/0705.0314), figs. 16 and 17, the same in discs held up by
  gas and by light; [Hirose, Krolik & Stone 2006](https://arxiv.org/abs/astro-ph/0510741), fig. 12. Used from about 30 deep upwards.
- Even temperature. Light spreads through the clumps faster than they change: the radiation's energy varies by 0.2 where ln ρ varies
  by 0.8 (Hirose et al., fig. 12 and § 3.3.3; [Davis et al. 2009](https://arxiv.org/abs/0908.0505), § 4.1). So a clump shows mostly by
  hiding the hotter gas below it.
- The same light in all. It escapes more easily through gaps, so the surface settles a little cooler. How much (`LEAK`) isn't from a
  paper: it is fitted so that the disc gives off what heats it. Ten discs, thin to thick, face-on to edge-on,
  come within −2 to +5% of the light they give without any clumps (before the surface was modelled, six of them: 0 to +8%).
- Finer eddies. The cascade goes on far below the gas map's cells ([Kawazura & Kimura 2024](https://arxiv.org/abs/2404.09252)), so where
  a pixel is finer than the eddies' field (1.6% of the scale height H), the field is laid over itself 12 times smaller, at the
  strength Kolmogorov's spectrum gives, and again closer still. By itself: from far away nothing is added.

Approximated: the sizes, shapes and spectrum are those of the turbulence below the grid, not measured at a photosphere; denser gas is
taken as the warmer (the papers give the amounts, not which goes with which); light still passes through each clump as through flat
layers, not sideways. "Fine turbulence" at 0 leaves out the eddies, and "Contrast" above 0.82 makes the body as rough as the surface.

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

- M87*'s ring as steady, and its polarisation's pattern turned as far, as the EHT saw them ([above](#against-the-ehts-pictures)).
- The simulated gas's electron temperatures, worked out with the gas rather than from its β (as Ressler et al. 2015 and Chael 2025 do).
- The radio view's hot flow moves on mean orbits (and plunges inside the innermost one): the 2-D flow's and the 3-D gas's own
  motions shift the thin disc's light, not the hot flow's.
