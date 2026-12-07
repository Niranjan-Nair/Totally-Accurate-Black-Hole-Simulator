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
