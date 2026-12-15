# Gas simulation: towards emergent eddies (loop log)

## Goal and finish line
Eddies must come out of the fluid's own instabilities, not be put in: no stirring, no injected loops, no seeded vortices, only
1e-3 random noise at the start. Done when coherent anticyclonic vortices form on their own and last ≥ 10 local orbits, measured by:
- Okubo–Weiss on the velocity relative to the azimuthal mean flow, Q' = s'² − ω'² (Okubo 1970; Weiss 1991): vortex cores are
  connected regions with Q' < 0 and ω' < −0.1 Ω (anticyclones: the only kind Keplerian shear lets live; Marcus 1990; Godon & Livio 1999)
- counted over time by `--vortices` (a diagnostic in main.swift), and seen in a vorticity map (`--vortmap path.png`) and the render.

## Physics roadmap (each with its source)
1. Diagnostics: vorticity, vortensity, Okubo–Weiss, vortex census.
2. Less numerical dissipation: HLLC-type isothermal Riemann solver (Toro 2009 ch. 10) in place of Rusanov; a less clipping limiter.
3. FARGO orbital advection (Masset 2000, A&AS 141, 165): azimuthal transport by the mean orbit done as an exact shift, so the
   solver only sees the residual flow. Far less diffusion of vortices, and longer time steps.
4. Physical sources of vortices in a black-hole disc:
   - Rossby wave instability at the vortensity extremum near the ISCO (Lovelace et al. 1999, ApJ 513, 805; Li et al. 2000, 2001;
     Tagger & Varnière 2006 for the magnetised inner edge; Lovelace et al. 2009 for RWI as a source of HFQPOs)
   - thermodynamics with cooling (energy equation, β-cooling): subcritical baroclinic instability (Klahr & Bodenheimer 2003;
     Lesur & Papaloizou 2010) and convective overstability (Klahr & Hubbard 2014; Lyra 2014)
5. Viscosity low enough for vortices to live (α ≲ 10⁻³ in the explicit term; Godon & Livio 1999), angular momentum carried by
   the resolved flow and field instead.
6. Resolution: enough cells per scale height for vortices (≥ 8; de Val-Borro et al. 2007 code comparison).

## Log
### Tick 1 (2026-12-07)
- Added `Diagnostics.swift`: Okubo–Weiss census (`--vortices M`), vorticity map (`--vortmap`), mean profile with κ² and vortensity
  (`--profile`); `--quiet` (no stirring, no field loops, 10⁻³ seed noise); `--bump amp,r0,w` (RWI test ring).
- Baselines, 300 M: stirred flow ~550 anticyclonic cores (forced, not emergent); quiet flow 0 cores, rms ω'/Ω 0.001–0.002, at
  α = 0.1 and α = 0.001. The quiet disc has no instability of its own.
- Solver: isothermal HLLC (tangential velocity upwind of the contact) + MC limiter replace Rusanov + minmod (setting `solver`).
  Winding test still 1–2% at r ≥ 9 M.
- FARGO implemented (`shiftFlow`) but off: the time step is set by the plunge (v_r up to ~0.5), so the shift is ~0.3 cell a step
  and smears as much as the advection it replaces (winding error at 5.6 M grew to 14%). Revisit only with a larger inner radius
  or local time steps.
- Seeding now balances the orbit against the pressure gradient (equilibrium start).
- Profile (quiet, α = 0.001, 300 M): κ² → 0 near 3.1–3.3 M (the pseudo-Kerr ISCO region), vortensity minimum there, broad maximum
  near 6 M; still no growth: the plunge advects inner-edge waves away.
- Running: RWI verification (bump ×1.5 at 12 M, width 0.6 M ≈ H, α = 0), new vs old solver.

### Tick 2
- RWI test (Li et al. 2000 bump, amp 1.5 at r = 12, α = 0, --quiet): the m = 2 mode at r = 12 grows from 3e-4 (t = 1000 M) to 1e-2 (t = 1800 M), ≈ 0.19 Ω — in the range Li et al. report. Still linear at 2000 M (≈ 8 orbits); needs ~3000–4000 M to saturate into vortices.
- First "vortices" in the RWI run were at the outer damping zone (reservoir orbited at v_K, not the pressure-supported equilibrium): fixed; census excludes the outer 10% of rings.
- HUD eddy count and in-gas ring markers (dark cuts) added.
- Disc size limit raised to 1000 M, thickness to 0.005–0.15. In visible light a 0.1 L_Edd, 10^8 M☉ disc is Rayleigh–Jeans out to ~200 M (brightness ∝ T ∝ r^−3/4), so the visible fade happens at a few hundred M.
- Bug found: the app's gas went NaN and then sat at the density floor (HUD "Eddies: 0"). Cause: the census read the flow texture from the CPU while the GPU was writing it. It now reads a blit copy made in the frame's command buffer, once that buffer completes. After the fix: 850–990 cores held over 200 M in the app.
- Markers are now a second gas-map channel (rg16Float), drawn bright green at a fixed screen brightness: eddy rings at full strength, field lines at 0.6, spaced 2.5× wider.

### Performance (gas)
GPU time for 200 M of gas (CLI `--flowbench`, same settings):

| | steps | GPU ms/step | GPU total |
|---|---|---|---|
| before: worst-case step bound, plunge simulated, untiled | 48,051 | 0.259 | 12.4 s |
| FARGO on, grid from 0.97 r_isco, measured CFL, tiled kernel | 15,363 | 0.273 | 4.2 s |

- Measured CFL (`flowRate`): dt = 0.4 / max over cells of [(|v_r|+c)/Δr + (|v_φ−v_o|+c)/(rΔφ)], c = c_s + v_A; it grows by ≤25% a call. The old bound ignored the 2-D sum and the azimuthal cell; it happened to be stable.
- Without the plunge the fastest ring went from 49/M (r 1.84) to 27/M (r 2.26); with FARGO the orbit drops out of the CFL. FARGO now passes the winding test as well as without it (±0.2%).
- The tiled kernel and per-ring table gave only 13%: the step is memory-bound (~15 MB/stage in rgba32Float). Half precision would halve that but is too coarse for the per-step increments.
- App: the gas runs in its own command buffer with a 4 ms/frame budget (catch-up 3×); short of it the gas runs slow, not the frame. In the app at 1788×1118 the gas went from 12.3 ms/frame (40 steps) to 3.9 ms (13 steps), the same simulated time per frame (≈0.17 M); frame GPU 44 → 28 ms.
- Markers baked once per (r, φ) (`bakeMarks`, 2-D) instead of per height: 3.3 → 0.3 ms/frame.
- Bug fixed on the way: the catch-up debt never ran out when the budget was short, which kept the app in catch-up mode.

### Tick 3
- Bump test to 4000 M (amp 1.5 at r = 12, α = 0, quiet, grid from 0.97 r_isco, FARGO): the bump itself saturates at a few % in m = 1–3 (no vortex there), but a coherent anticyclone forms at r ≈ 5 M by t ≈ 1500 M and survives to 4000 M, drifting out to 6.4 M: 0.5–0.7 M × 20–25°, aspect ≈ 4, ω' down to −1.3 Ω. ≈ 27 local orbits. First long-lived vortex in the sim.
- Quiet, plunge simulated, α = 0.02, no bump, 2000 M: nothing (rms ω'/Ω 0.001). Σ drains inside ~8 M (peak 0.64 at 8.2 M, 0.004 at 2.8 M); ζ falls monotonically outward → RWI-stable.
- Census now ignores one-ring slivers (fewer than 3 rings across): they were grid artefacts along shear layers (at r = 3.78, aspect up to 1300).
- Next: control runs without the bump (α = 0 and 0.02) to see whether the r ≈ 5 vortex is emergent (from the inner edge's own evolution) or seeded by the bump's waves.

### Tick 4: goal met (laminar disc)
- Control without the bump (quiet: no stirring, no field loops, 10⁻³ seed noise; α = 0; grid from 0.97 r_isco; FARGO): anticyclones form by t ≈ 1000 M at r ≈ 4.5–5 M, where the inner disc, draining through the ISCO, has made a steep edge with a vortensity extremum: the Rossby wave instability at a disc's inner edge (Lovelace et al. 1999; Li et al. 2000). They merge into a few large ones (aspect 3–6, ω' to −1.6 Ω) that drift out to ≈ 6.5 M.
- Tracked (`--track 10`: each census matched to the last, advected by the ring's mean Ω): #139 lived ≥ 11.4 orbits (t 1240 → ≥ 2000 M); #365 and #367 had 10.8 and 11.3 orbits at t = 3000 M and were still alive. Ages are lower bounds: a merger restarts a track.
- With α = 0.02 (no bump, quiet) nothing forms in 3000 M: viscosity this strong damps the RWI, as found in the literature.
- So the goal (coherent anticyclones from nothing put in, ≥ 10 orbits) holds for a laminar disc only. Caveats: 2-D; pressure follows a fixed temperature profile; pseudo-Kerr gravity, whose radial epicyclic frequency is ~2× Kerr's at 4–6 M (real Kerr is less stable there); ~5 cells per scale height.
- Possible next upgrades: Kerr-matched shear (κ²/Ω² from Kerr, via ℓ² = r⁴Ω² = exp ∫ K/r), an energy equation with cooling (baroclinic), higher resolution.
