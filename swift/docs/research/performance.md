# Loop: under 500 MB and 30 fps with the user's settings, nothing given up

Goal (user, 2026-12-07): with the current look and quality settings, the app uses < 500 MB and runs at 30 fps on this Mac (M1 Pro,
14-core GPU, 16 GB; window 1280 × 800 pt = 2560 × 1600 px), or as close as possible. No loss of physical accuracy or visual quality;
fewer artifacts, less jitter. Each upgrade is pushed to main.

The settings measured (from the user's settings.json): disc to 499 M, H/R 0.15, optical depth 1, contrast 0.45, a = 0.6, 10⁸ M☉;
quality: 2 MP, gas map detail 1, 4 samples, 11 ms budget, 60 fps asked. The camera starts at 22 M, 0.2 rad above the plane: inside a
thick disc that is thin to its own light, so each ray crosses hundreds of M of gas (~9 pieces a pixel, 8 of them reached by the light).

How: `BH_STATS=1` prints the frame statistics and now the GPU memory (all of it, and each ray cache's records + directions + pieces);
`BH_HOME=folder` runs with the settings in another folder, so test runs can't touch the real ones; `BH_PSO=1` prints each
pipeline's thread limits (register pressure). The process footprint is from `footprint PID`.

## Baseline (main at beda756, with the two type-checker fixes it needs to build in release)
- Camera still: 6–8 fps, GPU ~170 ms a frame; footprint 1569–1587 MB, GPU 1462 MB: live rays 60 + 40 + 274 MB (records, directions,
  pieces), full-resolution rays 46 + 732 MB, both kept at once.
- Bench (1788 × 1118, 4 samples): trace 177 ms, shade 150 ms, gas 5 ms. 17.9 M pieces for 2.0 M pixels.
- Shading: the turbulence below the gas map (`eddy`, 2–4 field reads a sample) is ~73 ms of it, nodes beyond the first ten a piece
  ~35 ms, the gas map's density ~15 ms, the corona's light ~5 ms. `shade` and `traceRays` are limited to 384 threads a group by their
  registers (light kernels: 1024). Keeping `eddy` or `node` out of line makes it slower.
- Stopping the trace at a smaller optical depth saves little (τ > 6: −10% pieces): along most rays this disc stays thin.

## Iteration 1 (memory): one set of rays at a time
- The full-resolution rays are let go as soon as the view changes (they no longer match it), and the live rays once the full picture
  is up (as the wallpaper already did). Each new cache starts with room for as many pieces a pixel as the live rays last needed (×1.1),
  so it seldom has to be traced twice; the live cache's records are sized to the live picture, not to the largest it could be.
- The picture's textures are sized to the largest picture (as the wallpaper's were), not the window: 3 × 31 → 3 × 20 MB.
- Camera still: footprint 1036 MB (GPU 922: full rays 46 + 599 MB); turning: 499 MB (GPU 381: live rays 11 + 7 + 86 MB), 28 fps at the
  live 640 × 400. Pictures unchanged (stills don't use the app's caches).

## Iteration 2 (memory): pieces kept as the points between them
- A piece was 32 bytes: both ends' position, momentum, time and beam width, and its length. Along a ray, one piece's end is the next
  one's start, the very same numbers, so the pool now holds 18-byte points (position, momentum, time, beam, and the length of the
  piece that starts there, if one does); a piece is two neighbouring points. A point is shared only if it is bit for bit the one the
  next piece would start with, so shading reads exactly the numbers it did: the picture is identical (max difference 0/255).
- Runs of up to 15 points (was 9 pieces); each starts with the previous run's last point. A ray can now keep 42 pieces (was 27), so
  fewer are lit as they are traced, the coarse fallback (pixels that did: ≤ 1/255 different, now as the rest).
- Lighting pieces as they are traced (only when there is no room) is now one out-of-line function: inlined at each place a piece is
  kept, it made the trace 60% slower. Trace 177 → 167 ms; shade ~155 ms (unchanged within noise).
- Bench: 20.8 M points (374 MB) where there were 17.9 M pieces (571 MB). App, camera still: footprint 830 MB (GPU 715: full rays
  46 + 392 MB); turning: 474 MB.

## Loop 2 (speed, experimental; user 2026-12-10: as fast as possible, ≤ 5% more memory, no less accurate)
Measured with interleaved A/B runs (old and new shader in turn, best of 3, 2560 × 1600, 4 samples), four looks: the user's custom
disc (app), the wallpaper's look (wall), the default look (def) and a strongly swollen disc from close in (swl).

### Iteration 1: main's register savings, kept out of the trace's own lighting
- From main (60e4527, 0ce817f): shading works out each piece's middle and end nodes again when reached rather than keeping them
  alive, chooses how many nodes from the shift and temperature alone (`shiftAt`), and asks for 576 threads a group.
- Lighting done while tracing (`lightNow`, when a ray's record is full) runs the same `march`; there, recomputing made the trace 10%
  slower. `march<KEEP>`: the trace's lighting keeps them, shading recomputes.
- Shade app 65 → 50, wall 68 → 54, def 37 → 31, swl 198 → 152 ms; trace unchanged. Pictures ≤ 6/255 (rounding; mean ≤ 0.04).
- 576 threads alone (nodes kept) is slower (app 65 → 74): it only pays once the nodes no longer hold the registers.

### Iteration 2: stills start the 3-D gas from the warmed-up ring
- A still with the 3-D gas (`deep`) worked out its ring's first 4 orbits every time: 14.5 s before the picture (and each wallpaper
  still the app now makes). It now starts from the warmed-up ring the app keeps (the same ring from the same seed: only the moment
  of its turbulence differs) and goes on to the orbits asked for; saved once past its warm-up if there is none. 14.5 → 2.2 s.
- Tried for the trace, not kept: the beam's derivative reused from the step before (half its geodesic evaluations, trace −20%):
  a little further from an RK4 reference than now (mean 0.096 against 0.068/255). Steps twice as long: trace −30%, but Gargantua
  40% of pixels > 6/255 off (current steps: 0.13 mean from half-length ones). The beam is 40–45% of the trace.

### Iteration 3: where the shading goes (2560×1600, 4 samples; your disc / wallpaper / swollen close-up)
- Fine eddies 26–28%; the corona's light 1–8%; the gas map's density 1–7%; the flow's own motions in the shift 7–14%; the light
  worked out at each node's end ~0%.
- The swellings' extra nodes: 40–55% (shade 50 → 29, 54 → 34, 153 → 70 ms without them). But not for their own work: nodes that work
  out only the shape, the shift in a straight line between whole ones, were as accurate against 192 nodes and 10–20% *slower*
  (the registers both kinds hold). The cost is the samples and the light they bring in, which the swellings need; not kept.

## The disc's surface up close (accuracy; user 2026-12-15): what it costs
- The clumps and finer eddies of `docs/physics.md` ("The disc's surface up close"). `--shadebench`, 2164 × 1400, 8 samples a pixel,
  before → after: opening view (50 M) 13–16 → 16 ms, default look 30 → 38, close 51 → 66, zoomed in 23 → 28, skimming the disc at 13 M 67 → 87.
  No new textures or buffers.
- Of the 23 ms more at 13 M, the finer layers' reads were 15, the even temperature's density read 5. Layers that would change the
  density by under 2% rms aren't read (−3%; the picture changes by a tenth of its own sampling noise).

## The radio view, traced by halves (2026-12-18)
- With the view and the look held, the hot flow's rays are traced for half the pixels a frame, a checkerboard, the other half the
  next (`pixelOf`, `Uniforms.size.w`); any change traces them all. None is older than a frame (~0.03 M of the gas's time).
- Two halves against one whole trace: the same picture to the byte, odd sizes too, simulated and formulas' gas; one half leaves the other
  half's pixels as they were. Stills trace whole: regression 27 of 27 the same.
- Live, the user's window, M87* simulated: 565 → 784 px wide at 30 fps (650 before the chessboard and sheet fixes).

## The radio view's polarisation constant and θ lookup (2026-12-18)
- `kappaWP` takes both vectors to Boyer–Lindquist components through one linear map worked out once from x (it took each across
  separately, with an acos, then the sine and cosine of that). The simulated gas's θ lookup does its first Newton round from cos θ
  and sin θ, without a sincos: the same three rounds.
- Radio wallpaper (M87*, simulated, 1800 × 1170): trace 109.6 → 94.7 ms (−14%). Pictures the same to rounding (≤ 0.003% of values).
- Tried and dropped: the jets' light out of line (Quasar 155 → 170 ms); thread caps on traceRays, 448 to 640 (all slower).

## A node's light carried to the next bit of path (2026-12-18)
- `lightBit` keeps the light at its far end when that is a node, and the next bit starts from it unless a sample has come between
  (which changes the heating). The same light but for rounding.
- Shading the same speed (±1%): the bb calls saved are paid back in registers. Tracing 8–10% faster on Above and Below (51.4 → 47.1,
  62.3 → 56.4 ms, three runs each), 2.5% on Quasar: the overflow's lighting (lightNow, out of line) is smaller, and the trace kernel
  around it is compiled better. A layout effect, measured, not designed: recheck it after changes to march.
- Looked at and left: the eddies' field is already 8-bit and read once a sample (stochastic filtering): half of shading, at its floor
  without changing the method. Shading is deterministic, so there is no noise for adaptive sampling to aim at.
