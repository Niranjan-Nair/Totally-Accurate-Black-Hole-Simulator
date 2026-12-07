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

## Baseline (main at ccc46ea, with the two type-checker fixes it needs to build in release)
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

## Iteration 3 (speed): fewer registers in shading
- `march` kept each piece's middle and end nodes (22 floats) alive through the whole piece, to reuse them; worked out again when
  reached instead, they free registers, more rays run at once, and the waits on the field's texture reads overlap better:
  shade 155 → 129 ms. (Not bit-identical: the compiler evaluates node(c, 1.0) slightly differently when t is a constant; ≤ 2/255,
  no pixel off by more than 2.)
- `shade` asks for 576 threads a group: the compiler then holds fewer registers a thread. 129 → 122 ms (5%); default look 82 → 66 ms.
  512: 1–2%; 640 and above spill and are slower. The same on `traceRays` is slower.
- Not kept: reusing a piece's last node as the next one's first (no faster; the nodes differ, as each uses its piece's start velocity
  for its sample rate); keeping `eddy` or `node` out of line (slower).
- App, camera still: GPU 147 ms a frame (was 165–180), 7 fps.

## Iteration 4 (speed, small): choosing how many nodes a piece gets
- That needs only the light's shift and the gas's temperature at the piece's middle and end; it worked out whole nodes there (the
  depth, the beam, the sample rate, the turn since the light left…). `shiftAt` works out just those two: shade 122 → 120 ms; the
  picture is the same (≤ 1/255).
- Where the rest goes (bench, your look): the eddies ~59 ms of 120 (their texture reads ~36 ms, and it is the 3-D filtering's own
  cost, not cache misses: reading a level that fits in the cache is barely faster), the nodes and the loop ~60 ms.
- Tried, not kept:
  - Taking every ray's samples together (each ray goes on alone only to its next sample): neighbouring rays sample at different
    depths on purpose (the 3 × 3 strata), so in a group of 32 a sample is run wherever any of them needs one; giving them all the
    same depth is 21% faster, which shows the cost. Run apart from the nodes, though, the nodes became the divergent part: 286 ms.
    The same picture either way; the nodes and samples come at unrelated rates, so no order aligns both.
  - Half-precision reads of the eddy field; skipping the level choice's hash for samples that return early: no faster.
  - `malloc_zone_pressure_relief` in the app: the ~75 MB of freed heap (empty large and small regions) stays; next, avoid making
    those big temporaries (the 25 MB star grid at start-up, the noise caches' copies, a 3.9 MB copy of the flow every second).

## Where it stopped
- Last tried, not kept: the eddies' along-the-ray factor costs ~2 ms (shade 120 → 118 without it); reading all four generations of
  the field without skipping the weightless ones is slower (125 ms).
- Your settings, camera still: ~7 fps (GPU ~145 ms a frame: shading ~120, the gas maps and the flow the rest), footprint ~835 MB.
  Turning: 28 fps, ~475 MB.
- What stands in the way, without giving anything up: the full-resolution rays are ~10 points a pixel through this thick disc,
  392 MB at 18 bytes each; shading reads every one of them each frame with 4 samples and ~10+ nodes a piece. 30 fps needs ~4× less
  work a frame, which only fewer pixels, samples or nodes (all of them visible changes) would give.
