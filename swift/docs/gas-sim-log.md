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
